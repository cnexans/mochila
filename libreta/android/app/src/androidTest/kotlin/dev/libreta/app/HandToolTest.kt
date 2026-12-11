package dev.libreta.app

import android.graphics.PointF
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import kotlin.math.abs

/**
 * «Mano» (docs/SPEC.md "UI", **Mano**; the user: «no puedes navegar un PDF con el lápiz»): with the hand tool the
 * S Pen, a finger and a mouse only scroll the pages, pinch zooms, and nothing is ever created or selected; choosing a
 * pen again draws. Everything goes through the real tool bar and injected input.
 */
@RunWith(AndroidJUnit4::class)
class HandToolTest : EditorTestBase() {
    private fun bounds(tag: String) = eventually(what = tag) { compose.onAllNodes(hasTestTag(tag)).fetchSemanticsNodes().firstOrNull() }.boundsInWindow

    /** A screen pixel at a fraction of the canvas. */
    private fun canvas(v: NotebookView, fx: Float, fy: Float): PointF {
        var p = PointF()
        ui {
            val loc = IntArray(2)
            v.getLocationOnScreen(loc)
            p = PointF(loc[0] + v.width * fx, loc[1] + v.height * fy)
        }
        return p
    }

    /** Where a page point is on screen once the scroll (and its fling) has come to rest. */
    private fun restingY(page: String): Float = eventually(what = "the scroll at rest") {
        val a = screen(page, 300.0, 400.0).y
        Thread.sleep(120)
        compose.waitForIdle()
        val b = screen(page, 300.0, 400.0).y
        b.takeIf { abs(a - b) < 0.5f }
    }

    private fun chooseHand() {
        compose.onNodeWithTag("tool.hand").performClick()
        eventually(what = "«Mano» chosen") { Tools.state.value.tool.takeIf { it == EditorTool.HAND } }
    }

    @Test
    fun handScrollsWithPenFingerAndMouse_andNeverCreatesOrSelects() {
        val v = openEditor()
        val page = pageIds[0]
        penLine(page, 100.0, 100.0, 400.0, 120.0)
        waitElements(page, 1)

        // The tool bar: «Mano» first, read as «Mano: desplazar y ampliar», with no contextual row.
        chooseHand()
        assertTrue(compose.onAllNodes(hasContentDescription("Mano: desplazar y ampliar")).fetchSemanticsNodes().isNotEmpty())
        val hand = bounds("tool.hand")
        val ballpoint = bounds("tool:ballpoint")
        assertTrue("«Mano» before «Bolígrafo»: $hand / $ballpoint", hand.right <= ballpoint.left + 1)
        assertTrue("no contextual row", compose.onAllNodes(hasTestTag("contextRow")).fetchSemanticsNodes().isEmpty())

        // Pen taps: on the stroke nothing is selected, on the blank paper nothing is drawn (no dot, no text box).
        Stylus.tap(screen(page, 250.0, 110.0))
        Stylus.tap(screen(page, 300.0, 300.0))
        Stylus.fingerTap(screen(page, 250.0, 110.0))
        settle()
        assertNull("a tap selects nothing", model.state.value.selection)
        assertNull("a tap starts no text box", model.state.value.text)
        assertEquals(1, elements(page).size)

        // The S Pen dragged up: the pages scroll down, no ink.
        val y0 = restingY(page)
        Stylus.stroke(Stylus.line(canvas(v, 0.5f, 0.75f), canvas(v, 0.5f, 0.35f)))
        val y1 = restingY(page)
        assertTrue("the pen scrolls: $y0 -> $y1", y1 < y0 - 100)
        // A finger dragged down: back up.
        Stylus.fingerDrag(canvas(v, 0.5f, 0.3f), canvas(v, 0.5f, 0.7f))
        val y2 = restingY(page)
        assertTrue("a finger scrolls: $y1 -> $y2", y2 > y1 + 100)
        // A mouse drag (primary button) up: down again.
        Stylus.mouseDrag(canvas(v, 0.5f, 0.75f), canvas(v, 0.5f, 0.35f))
        val y3 = restingY(page)
        assertTrue("a mouse drag scrolls: $y2 -> $y3", y3 < y2 - 100)
        settle()
        assertEquals("navigating never inks", 1, elements(page).size)
        assertEquals(0, elements(pageIds[1]).size)
        assertNull(model.state.value.selection)

        // Even with «Dibujar con el dedo» on, a finger in «Mano» only scrolls.
        ui { Tools.update { it.copy(fingerDrawing = true) } }
        Stylus.fingerDrag(canvas(v, 0.5f, 0.3f), canvas(v, 0.5f, 0.7f))
        val y4 = restingY(page)
        assertTrue("a drawing finger scrolls in «Mano»: $y3 -> $y4", y4 > y3 + 100)
        settle()
        assertEquals(1, elements(page).size + elements(pageIds[1]).size)
    }

    @Test
    fun handPinchZooms_andAPenDrawsAgain() {
        val v = openEditor()
        val page = pageIds[0]
        penLine(page, 100.0, 100.0, 400.0, 120.0)
        waitElements(page, 1)
        chooseHand()

        val zoom0 = v.zoom
        Stylus.pinch(canvas(v, 0.5f, 0.5f), 200f, 520f)
        settle()
        assertTrue("pinch zooms in «Mano»: $zoom0 -> ${v.zoom}", v.zoom > zoom0 * 1.6)
        val zoom1 = v.zoom
        Stylus.pinch(canvas(v, 0.5f, 0.5f), 520f, 260f)
        settle()
        assertTrue("and out: $zoom1 -> ${v.zoom}", v.zoom < zoom1 * 0.7)
        assertEquals("zooming never inks", 1, elements(page).size + elements(pageIds[1]).size)

        // Back to the ballpoint in the tool bar: the pen writes again (and «Mano» is the previous tool).
        compose.onNodeWithTag("tool:ballpoint").performClick()
        eventually(what = "«Bolígrafo» chosen") { Tools.state.value.tool.takeIf { it == EditorTool.BALLPOINT } }
        assertEquals(EditorTool.HAND, Tools.state.value.previousTool)
        var center: Pair<String, dev.libreta.core.Point>? = null
        ui { center = v.visibleCenter() }
        val (pid, c) = center!!
        val before = elements(pid).size
        penLine(pid, c.x - 60, c.y, c.x + 60, c.y + 10)
        waitElements(pid, before + 1, "a stroke after leaving «Mano»")
    }

    /** The S Pen's side button and eraser end still erase in «Mano», as with every tool (a deliberate eraser). */
    @Test
    fun handKeepsThePenButtonEraser() {
        openEditor()
        val page = pageIds[0]
        penLine(page, 100.0, 150.0, 400.0, 150.0)
        penLine(page, 100.0, 250.0, 400.0, 250.0)
        waitElements(page, 2)
        chooseHand()
        penLine(page, 250.0, 120.0, 250.0, 180.0, button = true)
        waitElements(page, 1, "erased with the side button in «Mano»")
        penLine(page, 250.0, 220.0, 250.0, 280.0, tool = android.view.MotionEvent.TOOL_TYPE_ERASER)
        waitElements(page, 0, "erased with the eraser end in «Mano»")
        assertEquals(EditorTool.HAND, Tools.state.value.tool)
    }
}
