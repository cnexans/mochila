package dev.lecturas.app

import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.PixelFormat
import android.graphics.PorterDuff
import android.view.MotionEvent
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import androidx.graphics.lowlatency.CanvasFrontBufferedRenderer
import androidx.input.motionprediction.MotionEventPredictor
import dev.libreta.core.InkSmoothing
import dev.libreta.core.InkStabilizer
import dev.libreta.core.InkTool
import dev.libreta.core.StrokeBlob
import dev.libreta.core.StrokePoint
import kotlin.math.hypot

/**
 * Low-latency ink, as Libreta draws it (docs/ANDROID_NOTES.md «Input»): the stroke being drawn goes to a
 * front-buffered layer (`CanvasFrontBufferedRenderer` on a translucent `SurfaceView` over the host) with
 * `MotionEventPredictor` predictions; [WetInk] outlines it incrementally with LibretaCore's geometry. The host draws
 * the committed stroke from its next frame and then [cancel]s the front buffer. Used by the PDF page (Marcador libre)
 * and the notes sheet (Bolígrafo, Lápiz, Resaltador).
 */
class InkCapture(private val host: ViewGroup) {
    private class WetFrame(val frame: WetInk.Frame, val matrix: Matrix)

    private val surface = SurfaceView(host.context).apply {
        setZOrderOnTop(true)
        holder.setFormat(PixelFormat.TRANSLUCENT)
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
    }
    private var renderer: CanvasFrontBufferedRenderer<WetFrame>? = null
    private var predictor: MotionEventPredictor? = null

    private val callback = object : CanvasFrontBufferedRenderer.Callback<WetFrame> {
        override fun onDrawFrontBufferedLayer(canvas: Canvas, bufferWidth: Int, bufferHeight: Int, param: WetFrame) {
            val clip = param.frame.clip
            if (clip == null) canvas.drawColor(Color.TRANSPARENT, PorterDuff.Mode.CLEAR)
            canvas.save()
            canvas.concat(param.matrix)
            if (clip != null) {
                canvas.clipRect(clip)
                canvas.drawColor(Color.TRANSPARENT, PorterDuff.Mode.CLEAR)
            }
            WetInk.draw(canvas, param.frame)
            canvas.restore()
        }

        override fun onDrawMultiBufferedLayer(canvas: Canvas, bufferWidth: Int, bufferHeight: Int, params: Collection<WetFrame>) {
            canvas.drawColor(Color.TRANSPARENT, PorterDuff.Mode.CLEAR)
        }
    }

    init {
        host.addView(surface, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
    }

    /** Whether strokes are drawn on the front buffer (else the host draws [Stroke.wet] itself). */
    val frontBuffered: Boolean get() = renderer != null

    fun attached() {
        renderer = runCatching { CanvasFrontBufferedRenderer(surface, callback) }.getOrNull()
        predictor = runCatching { MotionEventPredictor.newInstance(host) }.getOrNull()
    }

    fun detached() {
        runCatching { renderer?.release(true) }
        renderer = null
        predictor = null
    }

    fun record(e: MotionEvent) {
        predictor?.record(e)
    }

    fun cancel() {
        runCatching { renderer?.cancel() }
    }

    /** Clears the front buffer once the host has drawn the committed stroke (two frames later). */
    fun cancelAfterCommit() {
        host.postOnAnimation { host.postOnAnimation { cancel() } }
    }

    /**
     * One stroke being drawn on a page: samples in page points (`toPage` maps view pixels), `matrix` maps page points
     * to view pixels, `pixelsPerPoint` its scale.
     */
    inner class Stroke(
        val tool: InkTool, color: String, width: Double, val pointerId: Int, private val downTime: Long, val hasPressure: Boolean,
        private val toPage: (Float, Float) -> Pair<Double, Double>, private val matrix: Matrix, private val pixelsPerPoint: Float,
    ) {
        val wet = WetInk(tool, color, width)
        private val stabilizer = InkStabilizer(tool, 0.5)
        val raw = ArrayList<StrokePoint>()
        private var predicted: StrokePoint? = null
        var travel = 0f
            private set
        private var downX = Float.NaN
        private var downY = Float.NaN

        private fun sample(e: MotionEvent, k: Int, h: Int): StrokePoint {
            val x = if (h < 0) e.getX(k) else e.getHistoricalX(k, h)
            val y = if (h < 0) e.getY(k) else e.getHistoricalY(k, h)
            if (downX.isNaN()) { downX = x; downY = y }
            travel = maxOf(travel, hypot(x - downX, y - downY))
            val t = ((if (h < 0) e.eventTime else e.getHistoricalEventTime(h)) - downTime).toDouble()
            val (px, py) = toPage(x, y)
            if (!hasPressure) return StrokePoint(px, py, null, 0.0, 0.0, t)
            val pressure = (if (h < 0) e.getPressure(k) else e.getHistoricalPressure(k, h)).toDouble().coerceIn(0.0, 1.0)
            val tilt = Math.toDegrees((if (h < 0) e.getAxisValue(MotionEvent.AXIS_TILT, k) else e.getHistoricalAxisValue(MotionEvent.AXIS_TILT, k, h)).toDouble())
            val orientation = Math.toDegrees((if (h < 0) e.getAxisValue(MotionEvent.AXIS_ORIENTATION, k) else e.getHistoricalAxisValue(MotionEvent.AXIS_ORIENTATION, k, h)).toDouble())
            val azimuth = if (tool == InkTool.HIGHLIGHTER) 0.0 else ((270 + orientation) % 360 + 360) % 360
            return StrokePoint(px, py, pressure, tilt.coerceIn(0.0, 90.0), azimuth, t)
        }

        /** Adds the samples of `e` (history included) and draws the wet ink. */
        fun add(e: MotionEvent) {
            val k = e.findPointerIndex(pointerId)
            if (k < 0) return
            for (h in 0 until e.historySize) sample(e, k, h).also { raw += it; stabilizer.add(it) }
            sample(e, k, -1).also { raw += it; stabilizer.add(it) }
            predicted = predictor?.predict()?.let { pe ->
                val idx = pe.findPointerIndex(pointerId).takeIf { it >= 0 } ?: 0
                val (px, py) = toPage(pe.getX(idx), pe.getY(idx))
                pe.recycle()
                stabilizer.points.lastOrNull()?.copy(x = px, y = py)
            }
            render()
        }

        private fun render() {
            val pts = stabilizer.points
            val pr = predicted
            val shown = if (renderer != null && pr != null) pts + pr else pts
            val stable = pts.size - InkSmoothing.passes(tool) - 2
            val dirty = wet.update(shown, stable)
            val r = renderer
            if (r == null) {
                host.invalidate()
                return
            }
            runCatching { r.renderFrontBufferedLayer(WetFrame(wet.frame(dirty, pixelsPerPoint), Matrix(matrix))) }
        }

        /** The final points (stabilized, quantized as stored). */
        fun finish(e: MotionEvent?): List<StrokePoint> {
            if (e != null) {
                val k = e.findPointerIndex(pointerId)
                if (k >= 0) {
                    for (h in 0 until e.historySize) sample(e, k, h).also { raw += it; stabilizer.add(it) }
                    sample(e, k, -1).also { raw += it; stabilizer.add(it) }
                }
            }
            predicted = null
            return StrokeBlob.quantized(stabilizer.finish())
        }
    }
}
