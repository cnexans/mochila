package dev.lienzo.app

import dev.lienzo.core.ElementLook
import dev.lienzo.core.ElementPreset
import dev.lienzo.core.Item
import dev.lienzo.core.ItemColor
import dev.lienzo.core.ItemKind
import dev.lienzo.core.Rect
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class ElementsUiTest {
    private fun preset(id: String) = ElementPreset.required(id)

    @Test
    fun onlySystemPiecesStartWithText() {
        assertEquals(preset("queue").title, preset("queue").initialText)
        for (id in listOf("note", "sticky", "text", "diamond")) assertEquals("", preset(id).initialText)
    }

    @Test
    fun blankStickyNotesAndShapesAreKept() {
        assertTrue(ElementLook.STICKY.keepsEmpty)
        assertTrue(ElementLook.DIAMOND.keepsEmpty)
        assertFalse(ElementLook.TEXT.keepsEmpty)
        assertFalse((null as ElementLook?).keepsEmpty)
    }

    @Test
    fun aCardIsCalledAfterItsElement() {
        fun note(look: String?) = Item(boardId = "b", kind = ItemKind.NOTE, content = dev.lienzo.core.ItemContent(text = "x", look = look))
        assertEquals(preset("diamond").title, typeName(note("diamond")))
        assertEquals("Nota", typeName(note(null)))
        assertEquals("Nota", typeName(note("octopus")))
    }

    @Test
    fun stickyNotesAreYellowUnlessColored() {
        for (c in listOf(LienzoColors.Light, LienzoColors.Dark)) {
            assertEquals(c.sticky(ItemColor.YELLOW), c.sticky(null))
            assertNotEquals(c.sticky(null), c.tint(ItemColor.YELLOW))
        }
    }

    /** The default curve touches the outline of a shape: on a parallelogram the side is half its slant inside the box. */
    @Test
    fun theDefaultCurveTouchesTheOutline() {
        val a = Rect(0.0, 0.0, 200.0, 100.0)
        val b = Rect(500.0, 0.0, 200.0, 100.0)
        val box = ConnectionCurve.between(a, b)
        val shape = ConnectionCurve.between(a, b, ElementLook.PARALLELOGRAM, ElementLook.ELLIPSE)
        assertEquals(200f, box.sx, 1e-3f)
        assertEquals(182f, shape.sx, 0.01f)
        assertEquals(500f, shape.ex, 0.01f)
    }
}
