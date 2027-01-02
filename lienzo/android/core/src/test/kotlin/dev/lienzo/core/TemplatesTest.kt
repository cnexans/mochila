package dev.lienzo.core

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files

/** The template bank (docs/SPEC.md «Templates»). Twin of TemplatesTests.swift and web/tests/core/templates.test.ts. */
class TemplatesTest {
    private lateinit var home: File
    private lateinit var store: LienzoStore
    private val user = Actor.USER

    @Before
    fun open() {
        home = Files.createTempDirectory("lienzo-templates-").toFile()
        store = LienzoStore(home)
        store.postsNotifications = false
    }

    @After
    fun close() {
        store.close()
        home.deleteRecursively()
    }

    private fun board(title: String): Board = store.write(user) { it.createBoard(title) }.value.board
    private fun overlaps(a: Rect, b: Rect) = a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h
    private fun code(body: () -> Unit): String = try {
        body()
        "none"
    } catch (e: LienzoException) {
        e.code.raw
    }

    @Test
    fun everyTemplateHasBothLanguagesOfTheSameShape() {
        val categories = Templates.categories.map { it.id }.toSet()
        assertTrue(Templates.all.size >= 27)
        assertEquals(Templates.all.size, Templates.all.map { it.id }.toSet().size)
        for (t in Templates.all) {
            assertTrue(t.id, t.category in categories)
            val es = Templates.archive(t.id, TemplateLanguage.ES)
            val en = Templates.archive(t.id, TemplateLanguage.EN)
            assertEquals(t.id, t.title.es, es.boards.first { it.id == es.root }.title)
            assertEquals(t.id, t.title.en, en.boards.first { it.id == en.root }.title)
            // The two languages differ in words only.
            assertEquals(t.id, es.items.map { listOf(it.id, it.kind, it.x, it.y, it.w, it.color, it.parentItemId) },
                en.items.map { listOf(it.id, it.kind, it.x, it.y, it.w, it.color, it.parentItemId) })
            assertEquals(t.id, es.connections.map { it.fromId to it.toId }, en.connections.map { it.fromId to it.toId })
            assertTrue(t.id, es.items.isNotEmpty())
            assertTrue(t.id, es.assets.isEmpty())
        }
    }

    @Test
    fun noTemplateDrawsOneCardOverAnother() {
        for (t in Templates.all) {
            val archive = Templates.archive(t.id, TemplateLanguage.ES)
            for (b in archive.boards) {
                val frames = Geometry.frames(archive.items.filter { it.boardId == b.id }).entries.toList()
                for (i in frames.indices) for (j in i + 1 until frames.size) {
                    assertFalse("${t.id}: ${frames[i].key} over ${frames[j].key}", overlaps(frames[i].value, frames[j].value))
                }
            }
        }
    }

    @Test
    fun searchIgnoresCaseAndAccentsAndReadsBothLanguages() {
        assertEquals(Templates.all.size, Templates.search("").size)
        assertTrue("retros" in Templates.search("RETRO").map { it.category })
        assertEquals(listOf("sprint-planning"), Templates.search("planificacion sprint").map { it.id })
        assertEquals(listOf("mind-map"), Templates.search("mind map").map { it.id })
        assertEquals(listOf("problem-tree"), Templates.search("arbol").map { it.id })
        assertTrue(Templates.search("no existe tal cosa").isEmpty())
        assertTrue(Templates.featured.size >= 5)
        assertEquals(TemplateLanguage.EN, TemplateLanguage.from("en"))
        assertNull(TemplateLanguage.from("fr"))
    }

    @Test
    fun aPreviewPlacesEveryCardInsideTheUnitSquare() {
        for (t in Templates.all) {
            val p = Templates.preview(t.id)
            assertTrue(t.id, p.aspect > 0)
            assertTrue(t.id, p.shapes.isNotEmpty())
            for (s in p.shapes) {
                assertTrue(t.id, s.x >= -1e-9 && s.y >= -1e-9 && s.x + s.w <= 1 + 1e-9 && s.y + s.h <= 1 + 1e-9)
            }
        }
        assertEquals(4, Templates.preview("retro-4ls").shapes.count { it.kind == ItemKind.COLUMN })
    }

    @Test
    fun aTemplateOnANewBoardIsOneUndo() {
        val write = store.write(user) { it.useTemplate("retro-4ls", TemplateLanguage.EN, TemplateTarget.NewBoard()) }
        val use = write.value
        assertTrue(use.createdBoard)
        assertEquals("4 Ls", store.board(use.boardId)?.title)
        val items = store.items(use.boardId)
        assertEquals(listOf("Liked", "Learned", "Lacked", "Longed for"), items.filter { it.kind == ItemKind.COLUMN }.map { it.content.title })
        assertEquals(7, items.count { it.parentItemId != null })
        assertTrue(items.all { it.updatedBy == user })
        store.write(user) { it.undoBatch(write.batch!!.id) }
        assertNull(store.board(use.boardId))
        assertEquals("ok", store.integrityCheck())
    }

    @Test
    fun aNewBoardCanTakeAnotherTitleAndABadTitleIsRefused() {
        val use = store.write(user) { it.useTemplate("kanban", TemplateLanguage.ES, TemplateTarget.NewBoard(title = "  Mudanza ")) }.value
        assertEquals("Mudanza", store.board(use.boardId)?.title)
        assertEquals("invalid", code { store.write(user) { it.useTemplate("kanban", TemplateLanguage.ES, TemplateTarget.NewBoard(title = "a/b")) } })
        assertEquals(1, store.boards().size)
    }

    @Test
    fun aTemplateOnABoardWithCardsLandsBelowThemAndMovesNothing() {
        val b = board("Equipo")
        val mine = listOf(
            store.write(user) { it.addNote(b.id, "Mía", placement = Placement.At(500.0, -40.0)) }.value,
            store.write(user) { it.addNote(b.id, "Otra", placement = Placement.At(120.0, 300.0)) }.value,
        ).map { it.id }
        val before = store.items(b.id).map { listOf(it.id, it.x, it.y, it.z, it.version) }
        val write = store.write(user) { it.useTemplate("retro-start-stop-continue", TemplateLanguage.ES, TemplateTarget.OnBoard(b.id)) }
        assertFalse(write.value.createdBoard)
        assertEquals(b.id, write.value.boardId)
        assertEquals(1, store.boards().size)
        val after = store.items(b.id)
        assertEquals(before, after.filter { it.id in mine }.map { listOf(it.id, it.x, it.y, it.z, it.version) })
        val frames = Geometry.frames(after)
        val old = Rect.boundingBox(mine.map { frames.getValue(it) })!!
        val added = Rect.boundingBox(after.filter { it.id !in mine && it.parentItemId == null }.map { frames.getValue(it.id) })!!
        assertEquals(old.x, added.x, 0.0)
        assertEquals(old.maxY + INSERT_GAP, added.y, 0.0)
        assertEquals(listOf("Empezar", "Parar", "Seguir"), after.filter { it.kind == ItemKind.COLUMN }.map { it.content.title })
        val topMine = after.filter { it.id in mine }.maxOf { it.z }
        assertTrue(after.filter { it.id !in mine }.all { it.z > topMine })
        store.write(user) { it.undoBatch(write.batch!!.id) }
        assertEquals(mine.sorted(), store.items(b.id).map { it.id }.sorted())
    }

    @Test
    fun onAnEmptyBoardItStartsAtTheOriginAndTwiceNeverOverlaps() {
        val b = board("Vacío")
        store.write(user) { it.useTemplate("mind-map", TemplateLanguage.ES, TemplateTarget.OnBoard(b.id)) }
        val first = Rect.boundingBox(Geometry.frames(store.items(b.id)).values.toList())!!
        assertEquals(0.0, first.x, 0.0)
        assertEquals(0.0, first.y, 0.0)
        assertEquals(12, store.connections(b.id).size)
        val ids = store.items(b.id).map { it.id }.toSet()
        store.write(user) { it.useTemplate("mind-map", TemplateLanguage.ES, TemplateTarget.OnBoard(b.id)) }
        val second = Rect.boundingBox(Geometry.frames(store.items(b.id)).filterKeys { it !in ids }.values.toList())!!
        assertFalse(overlaps(first, second))
        assertEquals(24, store.connections(b.id).size)
    }

    @Test
    fun subBoardsOfATemplateHangFromTheBoardItWasPutOn() {
        val b = board("2027")
        val use = store.write(user) { it.useTemplate("semester-hub", TemplateLanguage.ES, TemplateTarget.OnBoard(b.id)) }.value
        val children = store.boards().filter { it.parentId == b.id }
        assertEquals(listOf("Materia 1", "Materia 2", "Materia 3", "Materia 4"), children.map { it.title }.sorted())
        val cards = store.items(b.id).filter { it.kind == ItemKind.BOARD }
        assertEquals(children.map { it.id }.sorted(), cards.mapNotNull { it.content.linkedBoardId }.sorted())
        assertEquals(4, store.items(children[0].id).count { it.kind == ItemKind.COLUMN })
        assertEquals(4, use.result.boardCount)
    }

    @Test
    fun agentsRespectThePermissionAndUnknownIdsAreRefused() {
        val b = board("Cerrado")
        store.write(user) { it.setPermission(b.id, BoardPermission.READONLY) }
        assertEquals("readonly", code { store.write("agent:test") { it.useTemplate("kanban", TemplateLanguage.ES, TemplateTarget.OnBoard(b.id)) } })
        assertTrue(store.items(b.id).isEmpty())
        assertEquals("not_found", code { store.write(user) { it.useTemplate("nope", TemplateLanguage.ES, TemplateTarget.NewBoard()) } })
        assertEquals("not_found", code { store.write(user) { it.useTemplate("kanban", TemplateLanguage.ES, TemplateTarget.OnBoard("zzzzzzzzzz")) } })
    }
}
