package dev.lecturas.app

import android.graphics.PointF
import android.os.SystemClock
import android.view.InputDevice
import android.view.MotionEvent
import androidx.test.platform.app.InstrumentationRegistry

/**
 * An S Pen (and fingers) for instrumented tests: real `MotionEvent`s injected through the system with `UiAutomation`
 * (InputDispatcher → window → view), with tool type `TOOL_TYPE_STYLUS` / `TOOL_TYPE_ERASER`, source touchscreen +
 * stylus, pressure, tilt (`AXIS_TILT`, radians), orientation and the side button (`BUTTON_STYLUS_PRIMARY`).
 * Coordinates are screen pixels.
 */
object Stylus {
    private val automation get() = InstrumentationRegistry.getInstrumentation().uiAutomation

    data class Sample(val p: PointF, val pressure: Float = 0.6f, val tiltDeg: Float = 30f, val orientationDeg: Float = 0f)

    private fun event(
        action: Int, downTime: Long, pointers: List<Pair<Int, Sample>>, tool: Int, button: Boolean, source: Int,
        eventTime: Long = SystemClock.uptimeMillis(),
    ): MotionEvent {
        val props = pointers.map { (id, _) -> MotionEvent.PointerProperties().apply { this.id = id; toolType = tool } }.toTypedArray()
        val coords = pointers.map { (_, s) ->
            MotionEvent.PointerCoords().apply {
                x = s.p.x; y = s.p.y; pressure = s.pressure; size = 0.01f
                orientation = Math.toRadians(s.orientationDeg.toDouble()).toFloat()
                setAxisValue(MotionEvent.AXIS_TILT, Math.toRadians(s.tiltDeg.toDouble()).toFloat())
            }
        }.toTypedArray()
        return MotionEvent.obtain(
            downTime, eventTime, action, pointers.size, props, coords, 0,
            if (button) MotionEvent.BUTTON_STYLUS_PRIMARY else 0, 1f, 1f, 0, 0, source, 0,
        )
    }

    private fun inject(e: MotionEvent) {
        try {
            check(automation.injectInputEvent(e, true)) { "event not injected: $e" }
        } finally {
            e.recycle()
        }
    }

    private const val STYLUS_SOURCE = InputDevice.SOURCE_TOUCHSCREEN or InputDevice.SOURCE_STYLUS

    /** One pen stroke through `samples` (down, moves, up), `stepMs` apart; `holdMs` still before lifting. */
    fun stroke(
        samples: List<Sample>, tool: Int = MotionEvent.TOOL_TYPE_STYLUS, button: Boolean = false, stepMs: Long = 12, holdMs: Long = 0,
    ) {
        val down = SystemClock.uptimeMillis()
        inject(event(MotionEvent.ACTION_DOWN, down, listOf(0 to samples.first()), tool, button, STYLUS_SOURCE))
        for (s in samples.drop(1)) {
            Thread.sleep(stepMs)
            inject(event(MotionEvent.ACTION_MOVE, down, listOf(0 to s), tool, button, STYLUS_SOURCE))
        }
        if (holdMs > 0) {
            val end = SystemClock.uptimeMillis() + holdMs
            while (SystemClock.uptimeMillis() < end) {
                Thread.sleep(40)
                inject(event(MotionEvent.ACTION_MOVE, down, listOf(0 to samples.last()), tool, button, STYLUS_SOURCE))
            }
        }
        Thread.sleep(stepMs)
        inject(event(MotionEvent.ACTION_UP, down, listOf(0 to samples.last().copy(pressure = 0f)), tool, button, STYLUS_SOURCE))
        InstrumentationRegistry.getInstrumentation().waitForIdleSync()
    }

    fun line(
        from: PointF, to: PointF, steps: Int = 16, pressure: (Float) -> Float = { 0.3f + 0.6f * it }, tiltDeg: Float = 30f,
        orientationDeg: Float = 45f,
    ): List<Sample> =
        (0..steps).map { k ->
            val f = k.toFloat() / steps
            Sample(PointF(from.x + (to.x - from.x) * f, from.y + (to.y - from.y) * f), pressure(f), tiltDeg, orientationDeg)
        }

    fun tap(p: PointF, tool: Int = MotionEvent.TOOL_TYPE_STYLUS) = stroke(listOf(Sample(p), Sample(p)), tool, stepMs = 30)

    /** Pen hovering (in range, not touching). */
    fun hover(p: PointF) {
        val t = SystemClock.uptimeMillis()
        inject(event(MotionEvent.ACTION_HOVER_ENTER, t, listOf(0 to Sample(p, 0f)), MotionEvent.TOOL_TYPE_STYLUS, false, STYLUS_SOURCE))
        Thread.sleep(16)
        inject(event(MotionEvent.ACTION_HOVER_MOVE, t, listOf(0 to Sample(PointF(p.x + 3, p.y + 2), 0f)), MotionEvent.TOOL_TYPE_STYLUS, false, STYLUS_SOURCE))
        InstrumentationRegistry.getInstrumentation().waitForIdleSync()
    }

    fun hoverExit(p: PointF) {
        val t = SystemClock.uptimeMillis()
        inject(event(MotionEvent.ACTION_HOVER_EXIT, t, listOf(0 to Sample(p, 0f)), MotionEvent.TOOL_TYPE_STYLUS, false, STYLUS_SOURCE))
        InstrumentationRegistry.getInstrumentation().waitForIdleSync()
    }

    /**
     * A palm resting on the screen (finger pointer 0, down first) while the pen (pointer 1) draws `samples` and lifts
     * before the palm: one event stream with two tool types, as a hand writing on a tablet produces.
     */
    fun penWithPalm(palm: PointF, samples: List<Sample>, stepMs: Long = 12) {
        val down = SystemClock.uptimeMillis()
        val src = InputDevice.SOURCE_TOUCHSCREEN or InputDevice.SOURCE_STYLUS
        fun ev(action: Int, pen: Sample?): MotionEvent {
            val ids = if (pen == null) listOf(0) else listOf(0, 1)
            val props = ids.map { id -> MotionEvent.PointerProperties().apply { this.id = id; toolType = if (id == 0) MotionEvent.TOOL_TYPE_FINGER else MotionEvent.TOOL_TYPE_STYLUS } }.toTypedArray()
            val coords = ids.map { id ->
                val s = if (id == 0) Sample(palm, 1f, 0f) else pen!!
                MotionEvent.PointerCoords().apply {
                    x = s.p.x; y = s.p.y; pressure = s.pressure; size = if (id == 0) 0.3f else 0.01f
                    setAxisValue(MotionEvent.AXIS_TILT, Math.toRadians(s.tiltDeg.toDouble()).toFloat())
                }
            }.toTypedArray()
            return MotionEvent.obtain(down, SystemClock.uptimeMillis(), action, ids.size, props, coords, 0, 0, 1f, 1f, 0, 0, src, 0)
        }
        inject(ev(MotionEvent.ACTION_DOWN, null))
        Thread.sleep(30)
        inject(ev(MotionEvent.ACTION_POINTER_DOWN or (1 shl MotionEvent.ACTION_POINTER_INDEX_SHIFT), samples.first()))
        for (s in samples.drop(1)) {
            Thread.sleep(stepMs)
            inject(ev(MotionEvent.ACTION_MOVE, s))
        }
        Thread.sleep(stepMs)
        inject(ev(MotionEvent.ACTION_POINTER_UP or (1 shl MotionEvent.ACTION_POINTER_INDEX_SHIFT), samples.last().copy(pressure = 0f)))
        Thread.sleep(30)
        inject(ev(MotionEvent.ACTION_UP, null))
        InstrumentationRegistry.getInstrumentation().waitForIdleSync()
    }

    /** A finger put down at `p` and kept there (the drag goes on with [fingerMove], ends with [fingerUp]); its down time. */
    fun fingerDown(p: PointF): Long {
        val down = SystemClock.uptimeMillis()
        inject(event(MotionEvent.ACTION_DOWN, down, listOf(0 to Sample(p, 1f, 0f)), MotionEvent.TOOL_TYPE_FINGER, false, InputDevice.SOURCE_TOUCHSCREEN))
        return down
    }

    fun fingerMove(down: Long, p: PointF) =
        inject(event(MotionEvent.ACTION_MOVE, down, listOf(0 to Sample(p, 1f, 0f)), MotionEvent.TOOL_TYPE_FINGER, false, InputDevice.SOURCE_TOUCHSCREEN))

    fun fingerUp(down: Long, p: PointF) {
        inject(event(MotionEvent.ACTION_UP, down, listOf(0 to Sample(p, 1f, 0f)), MotionEvent.TOOL_TYPE_FINGER, false, InputDevice.SOURCE_TOUCHSCREEN))
        InstrumentationRegistry.getInstrumentation().waitForIdleSync()
    }

    /**
     * A finger drag `from` → `to` in `steps` moves `stepMs` apart (slow drags, quick flicks). The events carry those
     * times (an emulator can take longer than `stepMs` to deliver each one, which would turn a flick into a slow drag).
     */
    fun fingerSwipe(from: PointF, to: PointF, steps: Int, stepMs: Long) {
        val src = InputDevice.SOURCE_TOUCHSCREEN
        val f = MotionEvent.TOOL_TYPE_FINGER
        val down = SystemClock.uptimeMillis()
        inject(event(MotionEvent.ACTION_DOWN, down, listOf(0 to Sample(from, 1f, 0f)), f, false, src, down))
        for (k in 1..steps) {
            val p = PointF(from.x + (to.x - from.x) * k / steps, from.y + (to.y - from.y) * k / steps)
            inject(event(MotionEvent.ACTION_MOVE, down, listOf(0 to Sample(p, 1f, 0f)), f, false, src, down + k * stepMs))
        }
        inject(event(MotionEvent.ACTION_UP, down, listOf(0 to Sample(to, 1f, 0f)), f, false, src, down + steps * stepMs + 2))
        InstrumentationRegistry.getInstrumentation().waitForIdleSync()
        // Later events must not be older than these.
        val end = down + steps * stepMs + 4
        while (SystemClock.uptimeMillis() < end) Thread.sleep(2)
    }

    /** A finger drag (one pointer). */
    fun fingerDrag(from: PointF, to: PointF, steps: Int = 12) {
        val down = SystemClock.uptimeMillis()
        val src = InputDevice.SOURCE_TOUCHSCREEN
        val f = MotionEvent.TOOL_TYPE_FINGER
        inject(event(MotionEvent.ACTION_DOWN, down, listOf(0 to Sample(from, 1f, 0f)), f, false, src))
        for (k in 1..steps) {
            Thread.sleep(12)
            val p = PointF(from.x + (to.x - from.x) * k / steps, from.y + (to.y - from.y) * k / steps)
            inject(event(MotionEvent.ACTION_MOVE, down, listOf(0 to Sample(p, 1f, 0f)), f, false, src))
        }
        Thread.sleep(12)
        inject(event(MotionEvent.ACTION_UP, down, listOf(0 to Sample(to, 1f, 0f)), f, false, src))
        InstrumentationRegistry.getInstrumentation().waitForIdleSync()
    }

    /** A finger resting still on `p` for `holdMs` (a palm or pinky between words), then lifting. */
    fun fingerHold(p: PointF, holdMs: Long, touchMajor: Float = 0f) {
        val down = SystemClock.uptimeMillis()
        val src = InputDevice.SOURCE_TOUCHSCREEN
        fun ev(action: Int): MotionEvent {
            val props = arrayOf(MotionEvent.PointerProperties().apply { id = 0; toolType = MotionEvent.TOOL_TYPE_FINGER })
            val coords = arrayOf(MotionEvent.PointerCoords().apply { x = p.x; y = p.y; pressure = 1f; size = 0.1f; this.touchMajor = touchMajor; touchMinor = touchMajor })
            return MotionEvent.obtain(down, SystemClock.uptimeMillis(), action, 1, props, coords, 0, 0, 1f, 1f, 0, 0, src, 0)
        }
        inject(ev(MotionEvent.ACTION_DOWN))
        val end = down + holdMs
        while (SystemClock.uptimeMillis() < end) {
            Thread.sleep(50)
            inject(ev(MotionEvent.ACTION_MOVE))
        }
        inject(ev(MotionEvent.ACTION_UP))
        InstrumentationRegistry.getInstrumentation().waitForIdleSync()
    }

    /**
     * A palm dragged across the screen (one pointer): tool type `toolType` (5 = `TOOL_TYPE_PALM`, as some touch
     * controllers report it) and a contact `touchMajor` pixels across.
     */
    fun palmDrag(from: PointF, to: PointF, toolType: Int, touchMajor: Float, steps: Int = 16) {
        val down = SystemClock.uptimeMillis()
        val src = InputDevice.SOURCE_TOUCHSCREEN
        fun ev(action: Int, p: PointF): MotionEvent {
            val props = arrayOf(MotionEvent.PointerProperties().apply { id = 0; this.toolType = toolType })
            val coords = arrayOf(MotionEvent.PointerCoords().apply {
                x = p.x; y = p.y; pressure = 1f; size = 0.5f; this.touchMajor = touchMajor; touchMinor = touchMajor * 0.7f
            })
            return MotionEvent.obtain(down, SystemClock.uptimeMillis(), action, 1, props, coords, 0, 0, 1f, 1f, 0, 0, src, 0)
        }
        inject(ev(MotionEvent.ACTION_DOWN, from))
        for (k in 1..steps) {
            Thread.sleep(12)
            inject(ev(MotionEvent.ACTION_MOVE, PointF(from.x + (to.x - from.x) * k / steps, from.y + (to.y - from.y) * k / steps)))
        }
        Thread.sleep(12)
        inject(ev(MotionEvent.ACTION_UP, to))
        InstrumentationRegistry.getInstrumentation().waitForIdleSync()
    }

    /** The pen down and moving through `samples` without lifting (`up` lifts it). */
    fun penDownAndMove(samples: List<Sample>, stepMs: Long = 8): Long {
        val down = SystemClock.uptimeMillis()
        inject(event(MotionEvent.ACTION_DOWN, down, listOf(0 to samples.first()), MotionEvent.TOOL_TYPE_STYLUS, false, STYLUS_SOURCE))
        for (s in samples.drop(1)) {
            Thread.sleep(stepMs)
            inject(event(MotionEvent.ACTION_MOVE, down, listOf(0 to s), MotionEvent.TOOL_TYPE_STYLUS, false, STYLUS_SOURCE))
        }
        InstrumentationRegistry.getInstrumentation().waitForIdleSync()
        return down
    }

    fun penUp(down: Long, at: Sample) {
        inject(event(MotionEvent.ACTION_UP, down, listOf(0 to at.copy(pressure = 0f)), MotionEvent.TOOL_TYPE_STYLUS, false, STYLUS_SOURCE))
        InstrumentationRegistry.getInstrumentation().waitForIdleSync()
    }

    /**
     * A mouse drag with the primary button held (`TOOL_TYPE_MOUSE`, source mouse): what a mouse or a trackpad click-drag
     * on a tablet sends.
     */
    fun mouseDrag(from: PointF, to: PointF, steps: Int = 12) {
        val down = SystemClock.uptimeMillis()
        val src = InputDevice.SOURCE_MOUSE
        fun ev(action: Int, p: PointF, buttons: Int): MotionEvent {
            val props = arrayOf(MotionEvent.PointerProperties().apply { id = 0; toolType = MotionEvent.TOOL_TYPE_MOUSE })
            val coords = arrayOf(MotionEvent.PointerCoords().apply { x = p.x; y = p.y; pressure = if (buttons != 0) 1f else 0f })
            return MotionEvent.obtain(down, SystemClock.uptimeMillis(), action, 1, props, coords, 0, buttons, 1f, 1f, 0, 0, src, 0)
        }
        inject(ev(MotionEvent.ACTION_DOWN, from, MotionEvent.BUTTON_PRIMARY))
        for (k in 1..steps) {
            Thread.sleep(12)
            inject(ev(MotionEvent.ACTION_MOVE, PointF(from.x + (to.x - from.x) * k / steps, from.y + (to.y - from.y) * k / steps), MotionEvent.BUTTON_PRIMARY))
        }
        Thread.sleep(12)
        inject(ev(MotionEvent.ACTION_UP, to, 0))
        InstrumentationRegistry.getInstrumentation().waitForIdleSync()
    }

    /** A finger tap (no movement). */
    fun fingerTap(p: PointF) = fingerHold(p, 60)

    /** Two fingers around `center`: their distance goes from `startSpan` to `endSpan`, the pair moves by `pan`. */
    fun pinch(center: PointF, startSpan: Float, endSpan: Float, pan: PointF = PointF(0f, 0f), steps: Int = 14) {
        val down = SystemClock.uptimeMillis()
        val src = InputDevice.SOURCE_TOUCHSCREEN
        val f = MotionEvent.TOOL_TYPE_FINGER
        fun at(k: Int): List<Pair<Int, Sample>> {
            val t = k.toFloat() / steps
            val span = startSpan + (endSpan - startSpan) * t
            val cx = center.x + pan.x * t
            val cy = center.y + pan.y * t
            return listOf(0 to Sample(PointF(cx - span / 2, cy), 1f, 0f), 1 to Sample(PointF(cx + span / 2, cy), 1f, 0f))
        }
        inject(event(MotionEvent.ACTION_DOWN, down, at(0).take(1), f, false, src))
        Thread.sleep(10)
        inject(event(MotionEvent.ACTION_POINTER_DOWN or (1 shl MotionEvent.ACTION_POINTER_INDEX_SHIFT), down, at(0), f, false, src))
        for (k in 1..steps) {
            Thread.sleep(12)
            inject(event(MotionEvent.ACTION_MOVE, down, at(k), f, false, src))
        }
        Thread.sleep(12)
        inject(event(MotionEvent.ACTION_POINTER_UP or (1 shl MotionEvent.ACTION_POINTER_INDEX_SHIFT), down, at(steps), f, false, src))
        Thread.sleep(10)
        inject(event(MotionEvent.ACTION_UP, down, at(steps).take(1), f, false, src))
        InstrumentationRegistry.getInstrumentation().waitForIdleSync()
    }
}
