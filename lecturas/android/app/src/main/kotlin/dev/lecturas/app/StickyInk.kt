package dev.lecturas.app

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.view.MotionEvent
import android.view.View
import dev.lecturas.core.Annotations
import dev.lecturas.core.StickyLayout
import dev.lecturas.core.StickyNote
import dev.libreta.core.InkGeometry
import dev.libreta.core.InkOutline
import dev.libreta.core.InkStabilizer
import dev.libreta.core.InkTool
import dev.libreta.core.StrokeBlob
import dev.libreta.core.StrokePoint
import dev.libreta.core.StrokeStyle
import kotlin.math.max

/**
 * The sticky card's ink canvas (docs/SPEC.md «Tools» Nota adhesiva, D31): 226 pt wide (1 dp = 1 pt), starting 170 pt
 * tall and growing by 120 pt when ink comes near the bottom (core `StickyLayout.canvasHeight`). The pen (or a mouse)
 * writes with the sticky ballpoint; the finger does nothing here (it scrolls the card). Android's stylus
 * handwriting-to-text is off on this view, so ink never turns into typed text. Each stroke is committed on lift
 * (one undo step) through [onStroke]; until the stored note comes back it is drawn as pending ink.
 */
@SuppressLint("ViewConstructor")
class StickyInkView(context: Context, private val onStroke: (List<StrokePoint>) -> Unit) : View(context) {
    private val density: Float get() = resources.displayMetrics.density
    private val style: StrokeStyle = Annotations.stickyInkStyle()
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private var stored: List<InkOutline> = emptyList()
    private val pending = ArrayList<InkOutline>()
    private var stabilizer: InkStabilizer? = null
    private var pointer = -1
    private var downTime = 0L
    private var wet: InkOutline? = null

    /** The canvas height in points for the current ink. */
    var heightPt: Double = StickyLayout.CANVAS_MIN_HEIGHT
        private set
    var erasing = false
    var onHeight: (Double) -> Unit = {}

    init {
        isFocusable = false
        contentDescription = "Tinta de la nota"
        setAutoHandwritingEnabled(false)
    }

    fun setNote(note: StickyNote) {
        stored = note.strokes.mapNotNull { s ->
            val st = runCatching { StrokeStyle.fromJson(s.style) }.getOrNull() ?: return@mapNotNull null
            val pts = runCatching { StrokeBlob.decode(s.stroke).points }.getOrNull() ?: return@mapNotNull null
            InkGeometry.outline(pts, st, 0)
        }
        pending.clear()
        updateHeight()
        invalidate()
    }

    private fun maxY(): Double? {
        var m: Double? = null
        for (o in stored + pending) if (o.paths.isNotEmpty()) m = max(m ?: 0.0, o.bounds.y + o.bounds.h)
        return m
    }

    private fun updateHeight() {
        val h = StickyLayout.canvasHeight(maxY())
        if (h != heightPt) { heightPt = h; onHeight(h) }
    }

    private val k: Float get() = width / StickyLayout.CANVAS_WIDTH.toFloat()

    override fun onDraw(canvas: Canvas) {
        canvas.save()
        canvas.clipRect(0, 0, width, height)
        canvas.scale(k, k)
        // Faint guide lines, as on a sticky pad.
        val guide = Paint().apply { color = 0x1A000000; strokeWidth = 0.5f }
        var y = 28f
        while (y < heightPt) { canvas.drawLine(10f, y, StickyLayout.CANVAS_WIDTH.toFloat() - 10f, y, guide); y += 28f }
        for (o in stored + pending) draw(canvas, o)
        wet?.let { draw(canvas, it) }
        canvas.restore()
    }

    private fun draw(canvas: Canvas, o: InkOutline) {
        val c = o.paint.color
        paint.color = ((c.a * o.paint.opacity).toInt().coerceIn(0, 255) shl 24) or (c.r shl 16) or (c.g shl 8) or c.b
        for (vp in o.paths) canvas.drawPath(path(vp), paint)
    }

    private fun path(vp: dev.libreta.core.VectorPath): Path = DisplayListPainter.path(vp)

    private fun sample(e: MotionEvent, i: Int, h: Int): StrokePoint {
        val x = (if (h < 0) e.getX(i) else e.getHistoricalX(i, h)) / k
        val y = (if (h < 0) e.getY(i) else e.getHistoricalY(i, h)) / k
        val t = ((if (h < 0) e.eventTime else e.getHistoricalEventTime(h)) - downTime).toDouble()
        val pressure = (if (h < 0) e.getPressure(i) else e.getHistoricalPressure(i, h)).toDouble().coerceIn(0.0, 1.0)
        val stylus = e.getToolType(i) == MotionEvent.TOOL_TYPE_STYLUS
        return StrokePoint(x.toDouble().coerceIn(0.0, StickyLayout.CANVAS_WIDTH), y.toDouble().coerceIn(0.0, StickyLayout.CANVAS_MAX_HEIGHT),
            if (stylus) pressure else null, 0.0, 0.0, t)
    }

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(e: MotionEvent): Boolean {
        val i = if (pointer >= 0) e.findPointerIndex(pointer) else 0
        when (e.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                if (!PalmPolicy.isPen(e.getToolType(0)) || e.getToolType(0) == MotionEvent.TOOL_TYPE_ERASER) return false
                parent?.requestDisallowInterceptTouchEvent(true)
                pointer = e.getPointerId(0)
                downTime = e.downTime
                stabilizer = InkStabilizer(InkTool.BALLPOINT, 0.5).also { it.add(sample(e, 0, -1)) }
            }
            MotionEvent.ACTION_MOVE -> {
                val s = stabilizer ?: return true
                if (i < 0) return true
                for (h in 0 until e.historySize) s.add(sample(e, i, h))
                s.add(sample(e, i, -1))
                wet = InkGeometry.outline(s.points, style, 0)
                invalidate()
            }
            MotionEvent.ACTION_UP -> {
                val s = stabilizer ?: return true
                if (i >= 0) s.add(sample(e, i, -1))
                val pts = StrokeBlob.quantized(s.finish())
                stabilizer = null
                wet = null
                pointer = -1
                if (pts.isNotEmpty()) {
                    if (!erasing) pending += InkGeometry.outline(pts, style, 0)
                    updateHeight()
                    onStroke(pts)
                }
                invalidate()
            }
            MotionEvent.ACTION_CANCEL -> { stabilizer = null; wet = null; pointer = -1; invalidate() }
        }
        return true
    }
}

