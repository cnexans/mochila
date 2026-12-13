package dev.lecturas.app

import android.view.MotionEvent

/**
 * The S Pen's side button (docs/SPEC.md «Tools» Previous tool, CA20): a press and release **without touching the
 * screen** switches to the previous tool; held while touching it erases (Marcador libre, the sheet) and its release
 * then does nothing. Buttons arrive as `ACTION_BUTTON_PRESS` / `RELEASE` generic events, and on some devices only as
 * `buttonState` changes on hover or touch events; both feed the same state, so one click is one switch.
 *
 * Pure (raw actions and button states), so the JVM tests drive it with recorded sequences.
 */
class PenButton(private val onClick: () -> Unit) {
    private var down = false
    private var usedWhileTouching = false

    /** A pen (or its eraser end) is on the screen. */
    var touching = false
        private set

    /** Whether the button is held now. */
    val pressed: Boolean get() = down

    /** Generic events: hover and button actions. */
    fun generic(action: Int, actionButton: Int, buttonState: Int) {
        when (action) {
            MotionEvent.ACTION_BUTTON_PRESS -> if (isStylusButton(actionButton)) press()
            MotionEvent.ACTION_BUTTON_RELEASE -> if (isStylusButton(actionButton)) release()
            MotionEvent.ACTION_HOVER_ENTER, MotionEvent.ACTION_HOVER_MOVE, MotionEvent.ACTION_HOVER_EXIT -> {
                touching = false
                sync(buttonState)
            }
        }
    }

    /** Touch events of the pen pointer. */
    fun touch(action: Int, buttonState: Int) {
        when (action) {
            MotionEvent.ACTION_DOWN, MotionEvent.ACTION_POINTER_DOWN -> {
                touching = true
                if (down) usedWhileTouching = true
                sync(buttonState)
            }
            MotionEvent.ACTION_MOVE -> sync(buttonState)
            MotionEvent.ACTION_UP, MotionEvent.ACTION_POINTER_UP, MotionEvent.ACTION_CANCEL -> {
                sync(buttonState)
                touching = false
            }
        }
    }

    private fun sync(buttonState: Int) {
        val p = (buttonState and STYLUS_BUTTONS) != 0
        if (p && !down) press() else if (!p && down) release()
    }

    private fun press() {
        if (down) return
        down = true
        usedWhileTouching = touching
    }

    private fun release() {
        if (!down) return
        down = false
        val used = usedWhileTouching || touching
        usedWhileTouching = false
        if (!used) onClick()
    }

    companion object {
        const val STYLUS_BUTTONS = MotionEvent.BUTTON_STYLUS_PRIMARY or MotionEvent.BUTTON_STYLUS_SECONDARY

        private fun isStylusButton(b: Int) = (b and STYLUS_BUTTONS) != 0
    }
}

/**
 * Palm rejection on the page and the sheets (D28, as in Libreta): palms (`TOOL_TYPE_PALM`, canceled pointers, contacts
 * over 20 mm) never pan, zoom, turn or tap, and fingers are ignored while the pen touches or hovers and for 300 ms
 * after it lifts. Pure: the views feed it times and contact facts.
 */
class PalmPolicy(private val pxPerMm: Float) {
    private var penLiftedAt = Long.MIN_VALUE / 2
    private var penActive = false

    fun penDown() { penActive = true }

    fun penUp(time: Long) {
        penActive = false
        penLiftedAt = time
    }

    /** The pen hovers in range (counts like touching for the finger rule). */
    var penHovering = false

    fun isPalm(toolType: Int, touchMajorPx: Float, canceled: Boolean): Boolean =
        toolType == TOOL_TYPE_PALM || canceled || touchMajorPx / pxPerMm > PALM_MM

    /** Whether a finger contact starting at `time` must be ignored. */
    fun ignoreFinger(time: Long, toolType: Int, touchMajorPx: Float, canceled: Boolean): Boolean =
        isPalm(toolType, touchMajorPx, canceled) || penActive || penHovering || time - penLiftedAt < PEN_GRACE_MS

    companion object {
        const val PALM_MM = 20f
        const val PEN_GRACE_MS = 300L
        /** `MotionEvent.TOOL_TYPE_PALM`. */
        const val TOOL_TYPE_PALM = 5

        fun isPen(toolType: Int) = toolType == MotionEvent.TOOL_TYPE_STYLUS || toolType == MotionEvent.TOOL_TYPE_ERASER ||
            toolType == MotionEvent.TOOL_TYPE_MOUSE

        /**
         * A hover that counts as the pen in range (D28): the stylus or its eraser only. A mouse always hovers while it
         * rests over a view, so it never makes fingers be ignored (review round 3: a Bluetooth mouse on a tablet or DeX
         * left the EPUB page and the notes sheet deaf to fingers).
         */
        fun hoverIsPen(toolType: Int) = toolType == MotionEvent.TOOL_TYPE_STYLUS || toolType == MotionEvent.TOOL_TYPE_ERASER

        fun of(e: MotionEvent, i: Int): Triple<Int, Float, Boolean> =
            Triple(e.getToolType(i), e.getTouchMajor(i), (e.flags and MotionEvent.FLAG_CANCELED) != 0)

        /** A one-pointer copy of pointer `i` of `e` (navigation by the pen alone while a palm rests). */
        fun single(e: MotionEvent, i: Int, action: Int): MotionEvent {
            val props = arrayOf(MotionEvent.PointerProperties().also { e.getPointerProperties(i, it) })
            val coords = arrayOf(MotionEvent.PointerCoords().also { e.getPointerCoords(i, it) })
            return MotionEvent.obtain(e.downTime, e.eventTime, action, 1, props, coords, e.metaState, e.buttonState, 1f, 1f, e.deviceId, 0, e.source, e.flags)
        }
    }
}

/**
 * Keeps the system Back gesture off strokes that start near a screen edge (Libreta's NotebookView): while `active`, a
 * 48 dp band on both edges of `view`, 200 dp tall (the system honours up to 200 dp per edge) around the pen's height —
 * where it hovers or last touched, the view's middle before that — is excluded from system gestures. The pen hovers
 * before it lands, so the band is in place for its first sample (review round 3: a highlight or a stroke starting in
 * the left margin closed the reader).
 */
class EdgeGuard(private val view: android.view.View) {
    private val density: Float get() = view.resources.displayMetrics.density
    private var y = Float.NaN
    private var on = false

    /** The excluded band (view pixels; tests), null when off. */
    val band: Pair<Int, Int>? get() = view.systemGestureExclusionRects.firstOrNull()?.let { it.top to it.bottom }

    /** On or off (`active`), around height `at` (view pixels; null keeps the last one). */
    fun update(active: Boolean, at: Float? = null) {
        val w = view.width
        val h = view.height
        if (!active || w == 0 || h == 0) {
            if (on) { view.systemGestureExclusionRects = emptyList(); on = false }
            return
        }
        val cy = at ?: y.takeIf { !it.isNaN() } ?: (h / 2f)
        if (on && at != null && !y.isNaN() && kotlin.math.abs(at - y) < 24 * density) return
        y = cy
        on = true
        val bandH = minOf(h.toFloat(), 200 * density)
        val top = (cy - bandH / 2).coerceIn(0f, maxOf(0f, h - bandH)).toInt()
        val bottom = (top + bandH).toInt()
        val edge = (48 * density).toInt()
        view.systemGestureExclusionRects = listOf(android.graphics.Rect(0, top, edge, bottom), android.graphics.Rect(w - edge, top, w, bottom))
    }
}
