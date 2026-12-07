package dev.lienzo.app

import android.os.SystemClock
import android.view.InputDevice
import android.view.MotionEvent
import androidx.activity.ComponentActivity
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.SemanticsNodeInteraction
import androidx.compose.ui.test.junit4.AndroidComposeTestRule
import androidx.test.platform.app.InstrumentationRegistry

/**
 * An S Pen for instrumented tests: real stylus `MotionEvent`s (tool type `TOOL_TYPE_STYLUS`, source
 * touchscreen + stylus, as a Galaxy's pen reports them) injected through the system with `UiAutomation`, so
 * they travel the same path as the pen's (InputDispatcher → window → Compose, which sees `PointerType.Stylus`).
 * Compose's gesture timeouts run on the test clock: the pauses between events stay short in real time and the
 * callers wait through compose (`waitUntil`) for long presses and double-tap resolution.
 */
class Stylus(private val compose: AndroidComposeTestRule<*, out ComponentActivity>) {
    private val automation = InstrumentationRegistry.getInstrumentation().uiAutomation

    /** Screen point at `fraction` of the node's bounds. */
    private fun point(node: SemanticsNodeInteraction, fraction: Offset = Offset(0.5f, 0.5f)): Offset {
        val b = node.fetchSemanticsNode().boundsInWindow
        val origin = IntArray(2)
        compose.runOnUiThread { compose.activity.window.decorView.getLocationOnScreen(origin) }
        return Offset(origin[0] + b.left + b.width * fraction.x, origin[1] + b.top + b.height * fraction.y)
    }

    private fun inject(action: Int, p: Offset, downTime: Long, pressure: Float = 1f) {
        val properties = MotionEvent.PointerProperties().apply {
            id = 0
            toolType = MotionEvent.TOOL_TYPE_STYLUS
        }
        val coords = MotionEvent.PointerCoords().apply {
            x = p.x
            y = p.y
            this.pressure = pressure
            size = 0.01f
        }
        val event = MotionEvent.obtain(
            downTime, SystemClock.uptimeMillis(), action, 1, arrayOf(properties), arrayOf(coords),
            0, 0, 1f, 1f, 0, 0, InputDevice.SOURCE_TOUCHSCREEN or InputDevice.SOURCE_STYLUS, 0,
        )
        try {
            check(automation.injectInputEvent(event, true)) { "stylus event not injected: $event" }
        } finally {
            event.recycle()
        }
    }

    private fun press(p: Offset): Long {
        val down = SystemClock.uptimeMillis()
        inject(MotionEvent.ACTION_DOWN, p, down)
        return down
    }

    fun tap(node: SemanticsNodeInteraction, fraction: Offset = Offset(0.5f, 0.5f)) {
        val p = point(node, fraction)
        val down = press(p)
        Thread.sleep(40)
        inject(MotionEvent.ACTION_UP, p, down, pressure = 0f)
        compose.waitForIdle()
    }

    fun doubleTap(node: SemanticsNodeInteraction, fraction: Offset = Offset(0.5f, 0.5f)) {
        val p = point(node, fraction)
        var down = press(p)
        Thread.sleep(40)
        inject(MotionEvent.ACTION_UP, p, down, pressure = 0f)
        // Past the minimum gap between taps (40 ms), well within the double-tap timeout.
        Thread.sleep(90)
        down = press(p)
        Thread.sleep(40)
        inject(MotionEvent.ACTION_UP, p, down, pressure = 0f)
        compose.waitForIdle()
    }

    /** Presses until `held` (e.g. a menu showing) is true, then lifts the pen. */
    fun longPress(node: SemanticsNodeInteraction, held: () -> Boolean = {
        compose.onAllNodes(androidx.compose.ui.test.hasTestTag("cardMenu")).fetchSemanticsNodes().isNotEmpty()
    }) {
        val p = point(node)
        val down = press(p)
        try {
            compose.waitUntil(5_000) { held() }
        } finally {
            inject(MotionEvent.ACTION_UP, p, down, pressure = 0f)
        }
        compose.waitForIdle()
    }

    /** Drags the node's centre by `by` pixels in small steps. */
    fun drag(node: SemanticsNodeInteraction, by: Offset, steps: Int = 12) {
        val start = point(node)
        val down = press(start)
        for (k in 1..steps) {
            Thread.sleep(16)
            inject(MotionEvent.ACTION_MOVE, start + by * (k.toFloat() / steps), down)
        }
        Thread.sleep(16)
        inject(MotionEvent.ACTION_UP, start + by, down, pressure = 0f)
        compose.waitForIdle()
    }

    /** The pen hovering over the node (in range, not touching). */
    fun hover(node: SemanticsNodeInteraction) {
        val p = point(node)
        val t = SystemClock.uptimeMillis()
        inject(MotionEvent.ACTION_HOVER_ENTER, p, t, pressure = 0f)
        Thread.sleep(16)
        inject(MotionEvent.ACTION_HOVER_MOVE, p + Offset(4f, 2f), t, pressure = 0f)
        compose.waitForIdle()
    }

    /** The pen moves away from the node and out of range. */
    fun hoverExit(node: SemanticsNodeInteraction) {
        val away = point(node, Offset(0.5f, -0.6f))
        val t = SystemClock.uptimeMillis()
        inject(MotionEvent.ACTION_HOVER_MOVE, away, t, pressure = 0f)
        Thread.sleep(16)
        inject(MotionEvent.ACTION_HOVER_EXIT, away, t, pressure = 0f)
        compose.waitForIdle()
    }
}
