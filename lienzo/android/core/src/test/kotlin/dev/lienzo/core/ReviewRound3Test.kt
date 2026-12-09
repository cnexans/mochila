package dev.lienzo.core

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.File
import java.nio.file.Files
import java.text.Normalizer

/**
 * Review round 3 on the Kotlin port: Swift-compatible title comparison (canonical equivalence, no final sigma),
 * Indic conjunct grapheme clusters (GB9c), CRLF line endings, `.lienzo` decoding (BOM, field types) and agents
 * relaxing permissions through undo. The conformance corpus (s13, pure cases) pins the same cases against Swift.
 */
class ReviewRound3Test {
    private lateinit var home: File
    private lateinit var store: LienzoStore

    @Before
    fun open() {
        home = Files.createTempDirectory("lienzo-round3-test-").toFile()
        store = LienzoStore(File(home, "library"))
    }

    @After
    fun close() {
        store.close()
        home.deleteRecursively()
    }

    private fun nfd(s: String) = Normalizer.normalize(s, Normalizer.Form.NFD)

    @Test
    fun titlesCompareByCanonicalEquivalence() {
        val inv = store.write(Actor.USER) { it.createBoard("Investigación") }.value.board
        store.write(Actor.USER) { it.createBoard("Diseño", parentId = inv.id) }
        val cafe = store.write(Actor.USER) { it.addNote(inv.id, "Café") }.value
        assertEquals(inv.id, store.resolveBoard(nfd("Investigación")).id)
        assertEquals("Diseño", store.resolveBoard(nfd("/INVESTIGACIÓN/Diseño")).title)
        assertEquals(cafe.id, store.findCard(nfd("café"), inv.id).id)
        val notas = store.write(Actor.USER) { it.createBoard("Notas") }.value.board
        val note = store.write(Actor.USER) { it.addNote(notas.id, nfd("[[Investigación]] y [[Investigación#Café]]")) }.value
        assertTrue(store.wikiLinkIssues(note).isEmpty())
        assertEquals(1, store.backlinks(ResolvedRef.BoardRef(inv)).size)
    }

    @Test
    fun lowercasingHasNoFinalSigma() {
        assertEquals("οδοσ", swiftLowercase("ΟΔΟΣ"))
        assertEquals(titleKey("ΟΔΟΣ"), titleKey("οδοσ"))
        assertTrue(titleKey("ΟΔΟΣ") != titleKey("οδος"))
        assertEquals(titleKey("ó"), titleKey(nfd("Ó")))
        assertEquals("abc", titleKey("ABC"))
    }

    @Test
    fun indicConjunctsAreOneCharacter() {
        assertEquals(6, "क्षत्रिय क्षमा".graphemeCount())
        assertEquals("क्षत्रिय", "क्षत्रिय क्षमा".graphemePrefix(3))
        assertEquals(1, "क्ष".graphemeCount())
        assertEquals(1, "ক্ষ".graphemeCount())
        assertEquals(1, "क़्ष".graphemeCount())
        assertEquals(2, "कष".graphemeCount())
        assertEquals("क्षत्रि…", MarkdownText.firstLineTitle("क्षत्रिय क्षमा", 3))
        // Emoji sequences are untouched.
        assertEquals(1, "👩‍👩‍👧".graphemeCount())
    }

    @Test
    fun crlfLinesSplit() {
        assertEquals("Lista de compras", MarkdownText.firstLineTitle("Lista de compras\r\nleche\r\npan"))
        assertEquals("viejo", MarkdownText.firstLineTitle("viejo\rMac"))
        assertEquals("Plan", MarkdownOutline.title("# Plan\r\n\r\n## Fase 1\r\n"))
        assertEquals(listOf("ok"), MarkdownText.wikiLinks("[[a\r\nb]] [[c\rd]] [[ok]]").map { it.board })
        try {
            validateBoardTitle("a\rb")
            fail("a title with a carriage return must be invalid")
        } catch (e: LienzoException) {
            assertEquals(LienzoErrorCode.INVALID, e.code)
        }
    }

    private fun archiveText(itemExtra: String = ""): String =
        """{"format":"lienzo","version":1,"exportedAt":0,"root":"bbarch2222","boards":[{"id":"bbarch2222","title":"T",""" +
            """"permission":"free","createdAt":0,"updatedAt":0,"updatedBy":"user","version":1,"deleted":false}],"items":[{"id":"iiarch2222",""" +
            """"boardId":"bbarch2222","kind":"note","x":0,"y":0,"w":240,"z":1,"sortIndex":0,"content":{"text":"x"},"createdAt":0,""" +
            """"updatedAt":0,"updatedBy":"user","version":1,"deleted":false$itemExtra}],"connections":[],"assets":[]}"""

    @Test
    fun archivesWithAByteOrderMarkDecodeAndStream() {
        val bytes = ("﻿" + archiveText()).toByteArray(Charsets.UTF_8)
        assertEquals("bbarch2222", LienzoArchive.decode(bytes).root)
        store.readArchive(ByteArrayInputStream(bytes)).use { assertEquals(1, it.archive.items.size) }
    }

    @Test
    fun archiveFieldsOfTheWrongTypeAreInvalid() {
        // A repeated key keeps its first value (as on Swift), so the wrong-typed z replaces the original one.
        val texts = listOf(archiveText(""","h":"auto""""), archiveText().replace(""""z":1,""", """"z":1.5,"""),
            archiveText(""","parentItemId":5"""))
        for (text in texts) {
            val extra = text
            try {
                LienzoArchive.decode(text.toByteArray())
                fail("expected invalid for $extra")
            } catch (e: LienzoException) {
                assertEquals(LienzoErrorCode.INVALID, e.code)
            }
        }
    }

    @Test
    fun agentCannotUndoTheUsersConfirmPermission() {
        val board = store.write(Actor.USER) { it.createBoard("Conf") }.value.board
        val tighten = store.write(Actor.USER) { it.setPermission(board.id, BoardPermission.CONFIRM) }
        val batchId = tighten.batch!!.id
        try {
            store.write("agent:test") { it.undoBatch(batchId) }
            fail("an agent must not relax the permission")
        } catch (e: LienzoException) {
            assertEquals(LienzoErrorCode.READONLY, e.code)
        }
        assertEquals(BoardPermission.CONFIRM, store.requireBoard(board.id).permission)
        assertEquals(BatchStatus.PENDING, store.write("agent:test") { it.addNote(board.id, "libre") }.batch!!.status)
        store.write(Actor.USER) { it.undoBatch(batchId) }
        assertEquals(BoardPermission.FREE, store.requireBoard(board.id).permission)
    }

    @Test
    fun wikiLinksFollowMovedCards() {
        val a = store.write(Actor.USER) { it.createBoard("A") }.value.board
        val b = store.write(Actor.USER) { it.createBoard("B") }.value.board
        val card = store.write(Actor.USER) { it.addNote(a.id, "Card1") }.value
        val note = store.write(Actor.USER) { it.addNote(a.id, "ver [[A#Card1]]") }.value
        store.write("agent:test") { it.moveItems(listOf(card.id), MoveTarget.ToBoard(b.id, Placement.Auto)) }
        assertEquals("ver [[B#Card1]]", store.requireItem(note.id).content.text)
    }
}
