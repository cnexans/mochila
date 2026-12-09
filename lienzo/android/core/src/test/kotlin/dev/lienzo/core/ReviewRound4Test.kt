package dev.lienzo.core

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.File
import java.nio.file.Files

/**
 * Review round 4 on the Kotlin port: `.lienzo` imports check the card structure of crafted files, decoding is as
 * strict as Swift's JSONDecoder (both the in-memory and the streaming reader), and paste detection does not take
 * file names for links. The conformance corpus (s14, pure url cases) pins the same cases against Swift.
 */
class ReviewRound4Test {
    private lateinit var home: File
    private lateinit var store: LienzoStore
    private val corpus = File(System.getProperty("lienzo.conformance.dir") ?: error("lienzo.conformance.dir is not set"))

    @Before
    fun open() {
        home = Files.createTempDirectory("lienzo-round4-test-").toFile()
        store = LienzoStore(File(home, "library"))
    }

    @After
    fun close() {
        store.close()
        home.deleteRecursively()
    }

    private fun outcome(block: () -> LienzoArchive): String = try {
        val a = block()
        "ok ${a.root} ${a.boards.size}/${a.items.size}/${a.assets.size}"
    } catch (e: LienzoException) {
        "error ${e.code}"
    }

    @Test
    fun streamingReaderDecodesLikeDecodeOnEveryCorpusCase() {
        val files = File(corpus, "archives/decode").listFiles()!!.filter { it.name.endsWith(".lienzo") }.sortedBy { it.name }
        assertTrue(files.size > 40)
        for (f in files) {
            val bytes = f.readBytes()
            val inMemory = outcome { LienzoArchive.decode(bytes) }
            val streamed = outcome { store.readArchive(ByteArrayInputStream(bytes)).use { it.archive } }
            if (f.name.startsWith("b64_")) {
                // Base64 is checked while streaming and when importing a decoded archive: same verdict.
                val imported = try {
                    store.write(Actor.USER) { it.importArchive(LienzoArchive.decode(bytes), null) }
                    "ok"
                } catch (e: LienzoException) {
                    "error ${e.code}"
                }
                assertEquals(f.name, imported, if (streamed.startsWith("ok")) "ok" else streamed)
            } else {
                assertEquals(f.name, inMemory, streamed)
            }
        }
    }

    @Test
    fun strictTextAndNumbers() {
        fun rejects(json: String) = try { Json.parse(json.toByteArray()); false } catch (e: LienzoException) { true }
        assertTrue(rejects("""{"a": "\ud800"}"""))
        assertTrue(rejects("""{"a": "\udc00"}"""))
        assertTrue(rejects("""[01]"""))
        assertTrue(rejects("""[1.]"""))
        assertTrue(rejects("""[1e400]"""))
        assertTrue(rejects("""[1e-400]"""))
        assertFalse(rejects("""[-0, 1E2, 0.5, 5e-324]"""))
        assertEquals("😀", (Json.parse("\"\\ud83d\\ude00\"".toByteArray()) as JsonValue.Str).value)
        val latin1 = byteArrayOf(0x22, 0xE9.toByte(), 0x22)
        assertTrue(try { Json.parse(latin1); false } catch (e: LienzoException) { true })
        assertEquals(JsonValue.Str("first"), (Json.parse("""{"k": "first", "k": "second"}""".toByteArray()))["k"])
        val utf16 = byteArrayOf(0xFF.toByte(), 0xFE.toByte()) + "{\"a\": 1}".toByteArray(Charsets.UTF_16LE)
        assertEquals(1.0, Json.parse(utf16)["a"]?.doubleValue)
    }

    @Test
    fun canonicalBase64() {
        assertTrue(Base64Text.isCanonical("YQ=="))
        assertTrue(Base64Text.isCanonical("YWJj"))
        assertTrue(Base64Text.isCanonical(""))
        assertFalse(Base64Text.isCanonical("YQ"))
        assertFalse(Base64Text.isCanonical("YWJj===="))
        assertFalse(Base64Text.isCanonical("YQ=a"))
        assertFalse(Base64Text.isCanonical("YW\nJj"))
    }

    @Test
    fun craftedStructureIsRepairedOnImport() {
        val archive = LienzoArchive.decode(File(corpus, "archives/structure.lienzo").readBytes())
        val r = store.write(Actor.USER) { it.importArchive(archive, null) }.value
        val items = store.items(r.rootBoardId)
        // No card is left inside a non-column, itself, or a column of another board.
        val byId = items.associateBy { it.id }
        for (i in items) {
            val p = i.parentItemId ?: continue
            assertEquals(ItemKind.COLUMN, byId[p]?.kind)
            assertTrue(i.kind != ItemKind.COLUMN)
        }
        // Only connections between two cards of their own board survive.
        assertEquals(1, r.connectionCount)
        // The board card pointing back at the root became a reference: deleting it with its board keeps the root.
        val sub = store.children(r.rootBoardId).first { it.title == "Hija" }
        val upward = store.items(sub.id).first { it.content.linkedBoardId == r.rootBoardId }
        assertEquals(ItemKind.REF, upward.kind)
        store.write(Actor.USER) { it.delete(listOf(upward.id), withBoards = true) }
        assertFalse(store.board(r.rootBoardId)!!.deleted)
        assertNull(store.items(r.rootBoardId).firstOrNull { it.kind == ItemKind.BOARD && it.content.linkedBoardId == r.rootBoardId })
    }

    @Test
    fun fileNamesAreNotLinks() {
        for (s in listOf("README.md", "package.json", "node.js", "Info.plist", "notes.txt", "Mr.Smith", "Lienzo.app")) {
            assertFalse(s, URLTools.looksLikeURL(s))
        }
        for (s in listOf("example.com", "claude.ai", "www.lienzo.app", "example.museum/x", "https://README.md")) {
            assertTrue(s, URLTools.looksLikeURL(s))
        }
    }
}
