package dev.lecturas.app

import android.view.MotionEvent
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The S Pen side button and palm rejection as pure rules (docs/SPEC.md «Tools» Previous tool, D28, CA20), driven with
 * the event sequences Android delivers: `ACTION_BUTTON_PRESS` / `RELEASE` generic events, or only `buttonState` on hover
 * and touch events (review round 1, F14).
 */
class InputPolicyTest {
    private val primary = MotionEvent.BUTTON_STYLUS_PRIMARY

    private fun button(): Pair<PenButton, IntArray> {
        val clicks = IntArray(1)
        return PenButton { clicks[0]++ } to clicks
    }

    @Test
    fun aClickWhileHoveringSwitchesOnce() {
        val (b, clicks) = button()
        b.generic(MotionEvent.ACTION_HOVER_ENTER, 0, 0)
        b.generic(MotionEvent.ACTION_BUTTON_PRESS, primary, primary)
        b.generic(MotionEvent.ACTION_HOVER_MOVE, 0, primary)
        b.generic(MotionEvent.ACTION_BUTTON_RELEASE, primary, 0)
        b.generic(MotionEvent.ACTION_HOVER_MOVE, 0, 0)
        assertEquals(1, clicks[0])
    }

    @Test
    fun aClickSeenOnlyAsButtonStateSwitchesOnce() {
        val (b, clicks) = button()
        b.generic(MotionEvent.ACTION_HOVER_MOVE, 0, primary)
        b.generic(MotionEvent.ACTION_HOVER_MOVE, 0, primary)
        b.generic(MotionEvent.ACTION_HOVER_MOVE, 0, 0)
        assertEquals(1, clicks[0])
    }

    /** Held to erase, the pen lifts, then the button is let go while hovering: no switch (F14.1). */
    @Test
    fun releasingAfterErasingDoesNotSwitch() {
        val (b, clicks) = button()
        b.generic(MotionEvent.ACTION_BUTTON_PRESS, primary, primary)
        b.touch(MotionEvent.ACTION_DOWN, primary)
        b.touch(MotionEvent.ACTION_MOVE, primary)
        b.touch(MotionEvent.ACTION_UP, primary)
        b.generic(MotionEvent.ACTION_HOVER_MOVE, 0, primary)
        b.generic(MotionEvent.ACTION_BUTTON_RELEASE, primary, 0)
        b.generic(MotionEvent.ACTION_HOVER_EXIT, 0, 0)
        assertEquals(0, clicks[0])
    }

    /** Pressed while already touching (the press arrives as a generic event, no later ACTION_DOWN): no switch. */
    @Test
    fun pressedWhileTouchingDoesNotSwitch() {
        val (b, clicks) = button()
        b.touch(MotionEvent.ACTION_DOWN, 0)
        b.generic(MotionEvent.ACTION_BUTTON_PRESS, primary, primary)
        b.touch(MotionEvent.ACTION_MOVE, primary)
        b.touch(MotionEvent.ACTION_UP, primary)
        b.generic(MotionEvent.ACTION_BUTTON_RELEASE, primary, 0)
        assertEquals(0, clicks[0])
        // The next clean click still works.
        b.generic(MotionEvent.ACTION_BUTTON_PRESS, primary, primary)
        b.generic(MotionEvent.ACTION_BUTTON_RELEASE, primary, 0)
        assertEquals(1, clicks[0])
    }

    @Test
    fun palmsAndFingersNearThePenAreIgnored() {
        val pxPerMm = 10f
        val p = PalmPolicy(pxPerMm)
        // A small finger with no pen around navigates.
        assertFalse(p.ignoreFinger(1_000, MotionEvent.TOOL_TYPE_FINGER, 8 * pxPerMm, false))
        // A palm (tool type, canceled flag, or a contact over 20 mm) never does.
        assertTrue(p.ignoreFinger(1_000, PalmPolicy.TOOL_TYPE_PALM, 8 * pxPerMm, false))
        assertTrue(p.ignoreFinger(1_000, MotionEvent.TOOL_TYPE_FINGER, 8 * pxPerMm, true))
        assertTrue(p.ignoreFinger(1_000, MotionEvent.TOOL_TYPE_FINGER, 25 * pxPerMm, false))
        // While the pen hovers or touches, and for 300 ms after it lifts, fingers are ignored.
        p.penHovering = true
        assertTrue(p.ignoreFinger(1_000, MotionEvent.TOOL_TYPE_FINGER, 8 * pxPerMm, false))
        p.penHovering = false
        p.penDown()
        assertTrue(p.ignoreFinger(1_100, MotionEvent.TOOL_TYPE_FINGER, 8 * pxPerMm, false))
        p.penUp(2_000)
        assertTrue(p.ignoreFinger(2_299, MotionEvent.TOOL_TYPE_FINGER, 8 * pxPerMm, false))
        assertFalse(p.ignoreFinger(2_301, MotionEvent.TOOL_TYPE_FINGER, 8 * pxPerMm, false))
        assertTrue(PalmPolicy.isPen(MotionEvent.TOOL_TYPE_STYLUS))
        assertTrue(PalmPolicy.isPen(MotionEvent.TOOL_TYPE_ERASER))
        assertFalse(PalmPolicy.isPen(MotionEvent.TOOL_TYPE_FINGER))
    }
}
