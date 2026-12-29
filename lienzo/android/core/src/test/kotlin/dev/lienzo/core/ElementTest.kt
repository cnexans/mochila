package dev.lienzo.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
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
}
