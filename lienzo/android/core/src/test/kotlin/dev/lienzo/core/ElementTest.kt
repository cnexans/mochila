package dev.lienzo.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

/** Twin of the Swift `ElementTests` (the numbers are pinned by `conformance/pure/elements.json`). */
class ElementTest {
    @Test
    fun catalogueIsConsistent() {
        assertEquals("note", ElementPreset.all.first().id)
        for (e in ElementPreset.all) {
            e.icon?.let { assertNotNull(it, ElementIcon.path(it)) }
            assertTrue(e.group in ElementPreset.groups.map { it.first })
            // A card finds its entry back from what it stores.
            assertEquals(e.id, Item(boardId = "b", kind = ItemKind.NOTE, content = e.content("")).element?.id)
        }
        assertEquals("every look can be created", ElementLook.entries.toSet(), ElementPreset.all.mapNotNull { it.look }.toSet())
    }

    /** A look from a later version is drawn as a plain note and survives a JSON round trip. */
    @Test
    fun unknownLookIsKept() {
        val content = ItemContent(text = "a", look = "octopus")
        val item = Item(boardId = "b", kind = ItemKind.NOTE, content = content)
        assertNull(item.look)
        assertEquals(Item(boardId = "b", kind = ItemKind.NOTE, content = ItemContent.note("a")).estimatedHeight, item.estimatedHeight, 0.0)
        assertEquals("octopus", ItemContent.fromJson(item.content.toJson()).look)
    }

    /** Twin of the Swift testTextScaleRules. */
    @Test
    fun textScaleRules() {
        assertNull(TextScale.validated(18.0))
        assertEquals(48.0, TextScale.validated(48.04)!!, 0.0)
        assertThrows(LienzoException::class.java) { TextScale.validated(7.9) }
        assertEquals(400.0, TextScale.sanitized(9000.0, "text")!!, 0.0)
        assertNull(TextScale.sanitized(48.0, "sticky"))
        val r = TextScale.scaled(260.0, 36.0, null, 520.0, 40.0)
        assertEquals(520.0, r.width, 0.0)
        assertEquals(36.0, r.fontSize!!, 0.0)
        assertEquals(8.0, TextScale.scaled(260.0, 36.0, null, 1.0, 1.0).fontSize!!, 0.0)
        assertEquals(TextScale.MAX_WIDTH, TextScale.scaled(260.0, 36.0, null, 1e6, 1.0).width, 0.0)
        val text = ElementPreset.required("text").content("Una línea")
        val small = Item(boardId = "b", kind = ItemKind.NOTE, w = 260.0, content = text).estimatedHeight
        val big = Item(boardId = "b", kind = ItemKind.NOTE, w = 520.0, content = text.copy(fontSize = 36.0))
        assertEquals(2.0, big.fontScale, 0.0)
        assertEquals(small * 2, big.estimatedHeight, 1.0)
        assertEquals(1.0, big.copy(content = big.content.copy(look = "sticky")).fontScale, 0.0)
    }

    /** Twin of the Swift testWriterKeepsTheSizeOnlyOnTextElements. */
    @Test
    fun writerKeepsTheSizeOnlyOnTextElements() {
        val home = java.nio.file.Files.createTempDirectory("lienzo-text-size").toFile()
        try {
            LienzoStore(home).use { store ->
                val (board, heading) = store.write(Actor.USER) { w ->
                    val b = w.createBoard("T").board
                    b.id to w.addItem(b.id, NewItem(ItemKind.NOTE, ElementPreset.required("text").content("# Título").copy(fontSize = 36.0), w = 520.0))
                }.value
                assertEquals(36.0, heading.content.fontSize!!, 0.0)
                val bigger = store.write(Actor.USER) { it.editItem(heading.id, ItemPatch(h = Some(100.0), fontSize = Some(72.0))) }.value
                assertEquals(1040.0, bigger.w, 0.0)
                assertEquals(100.0, bigger.h!!, 0.0)
                val reset = store.write(Actor.USER) { it.editItem(heading.id, ItemPatch(w = 300.0, fontSize = Some(null))) }.value
                assertNull(reset.content.fontSize)
                assertEquals(300.0, reset.w, 0.0)
                store.write(Actor.USER) { it.editItem(heading.id, ItemPatch(fontSize = Some(40.0))) }
                val sticky = store.write(Actor.USER) { it.editItem(heading.id, ItemPatch(element = ElementPreset.required("sticky"))) }.value
                assertNull(sticky.content.fontSize)
                assertThrows(LienzoException::class.java) { store.write(Actor.USER) { it.editItem(heading.id, ItemPatch(fontSize = Some(40.0))) } }
                assertThrows(LienzoException::class.java) {
                    store.write(Actor.USER) { it.addItem(board, NewItem(ItemKind.NOTE, ItemContent(text = "x", fontSize = 30.0))) }
                }
            }
        } finally {
            home.deleteRecursively()
        }
    }
}

