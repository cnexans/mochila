package dev.libreta.app

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.util.LruCache
import dev.libreta.core.GrainTexture
import dev.libreta.core.InkGeometry
import dev.libreta.core.InkTool
import dev.libreta.core.StrokePoint
import dev.libreta.core.StrokeStyle
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * The ink being drawn, built incrementally (docs/ANDROID_NOTES.md "Input"): the settled start of the stroke is
 * outlined once in pieces of [CHUNK] samples; only the live tail (the samples the stabilizer may still move, the
 * prediction, the end taper) is outlined again per sample — the work per sample stays constant however long the
 * stroke is. The front buffer clears and redraws only the area that changed ([Frame.clip]).
 *
 * Looks like the committed ink: the pieces' union is filled opaque in a layer composited at the stroke's opacity (so
 * overlaps never darken), a pencil's opacity is the running mean the stored stroke will have, with its grain; a
 * highlighter is multiplied (drawn by the view, see [NotebookView]).
 */
internal class WetInk(val tool: InkTool, color: String, width: Double) {
    private val style = StrokeStyle.of(tool, color, width)
    private val profile = InkGeometry.profile(tool)

    /** A piece of outline; `level` is a pencil piece's local opacity (its pressure, as the committed grain's). */
    class Piece(val path: Path, val bounds: RectF, val level: Int = 255)

    /** What one front-buffer frame draws (immutable: it is drawn on the render thread). */
    class Frame(
        val pieces: List<Piece>, val clip: RectF?, val argb: Int, val alpha: Int, val grain: GrainTexture?, val pixelsPerPoint: Float,
        val pencil: Boolean = false,
    ) {
        val bounds: RectF? get() = clip ?: pieces.fold(null as RectF?) { acc, p -> (acc ?: RectF(p.bounds)).apply { union(p.bounds) } }
    }

    private val frozen = ArrayList<Piece>()
    /** Points `0..frozenTo` are covered by [frozen]. */
    private var frozenTo = 0
    private var tail: Piece? = null
    private var full = true
    private var lastAlpha = -1

    var argb = 0
        private set
    var alpha = 255
        private set
    var grain: GrainTexture? = null
        private set

    val isEmpty: Boolean get() = frozen.isEmpty() && tail == null

    /** Samples outlined by the last [update] (tests: bounded however long the stroke is). */
    var lastOutlined = 0
        private set

    /** Starts over (a stroke snapped to a shape, a straight highlighter…): everything is redrawn next frame. */
    fun reset() {
        frozen.clear()
        frozenTo = 0
        tail = null
        full = true
    }

    /**
     * New points (the whole stroke so far; `stable` of them will not move any more). Returns the page area to redraw,
     * or null when everything must be redrawn.
     */
    fun update(points: List<StrokePoint>, stable: Int): RectF? {
        val dirty = tail?.bounds?.let(::RectF)
        pressured = points.isNotEmpty() && points.all { it.pressure != null }
        val pts = tapered(points)
        val added = ArrayList<Piece>()
        lastOutlined = 0
        if (!full) {
            while (stable - 1 - frozenTo >= CHUNK + 2 && canFreeze(pts, frozenTo + CHUNK)) {
                val to = frozenTo + CHUNK
                piece(pts.subList(max(0, frozenTo - 1), to + 2))?.let { frozen += it; added += it }
                frozenTo = to
            }
        }
        tail = piece(pts.subList(max(0, frozenTo - 1), pts.size))
        updatePaint(points)
        if (alpha != lastAlpha) full = true
        lastAlpha = alpha
        if (full) {
            full = false
            return null
        }
        var r = dirty
        for (p in added + listOfNotNull(tail)) r = r?.apply { union(p.bounds) } ?: RectF(p.bounds)
        return r?.apply { inset(-1f, -1f) }
    }

    /** The pieces to draw for a frame (only those meeting `clip`). */
    fun frame(clip: RectF?, pixelsPerPoint: Float): Frame {
        val all = frozen + listOfNotNull(tail)
        val pieces = if (clip == null) all else all.filter { RectF.intersects(it.bounds, clip) }
        return Frame(pieces, clip, argb, alpha, grain, pixelsPerPoint, tool == InkTool.PENCIL)
    }

    /** A pressure-less stroke's start taper is final once drawn; its end taper is in the tail (as `taperedPressures`). */
    private fun tapered(points: List<StrokePoint>): List<StrokePoint> {
        if (tool == InkTool.HIGHLIGHTER || !(profile.taperStart > 0 || profile.taperEnd > 0) || points.size <= 1 ||
            !points.all { it.pressure == null }
        ) return points
        // Exactly InkGeometry.taperedPressures over the whole stroke: settled samples are not affected by the end
        // taper (canFreeze), so their pressures do not change as the stroke grows.
        return InkGeometry.taperedPressures(points, style)
    }

    /** Whether points up to `to` (+1 neighbor) are past the end taper and the stroke is longer than both tapers. */
    private fun canFreeze(pts: List<StrokePoint>, to: Int): Boolean {
        if (to + 1 >= pts.size) return false
        if (pressured) return true
        var total = 0.0
        var toEnd = 0.0
        for (i in 1 until pts.size) {
            val d = hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y)
            if (d.isFinite()) total += d
            if (i > to + 1 && d.isFinite()) toEnd += d
        }
        val ts = profile.taperStart * style.width
        val te = profile.taperEnd * style.width
        return total > ts + te && toEnd > te
    }

    /** Stylus samples carry pressure: their outline does not depend on the stroke's length. */
    private var pressured = false

    private fun piece(pts: List<StrokePoint>): Piece? {
        if (pts.isEmpty()) return null
        lastOutlined += pts.size
        val o = InkGeometry.outline(pts, style, 0)
        if (o.paths.isEmpty()) return null
        val path = Path()
        for (p in o.paths) path.addPath(DisplayListPainter.path(p))
        val b = o.bounds
        var level = 255
        if (tool == InkTool.PENCIL) {
            // InkGeometry: opacity (0.35 + 0.65 mean p)(1 - 0.4 mean shade) × grain factor (0.35 + 0.65 p) / (0.35 + 0.65 mean p).
            var sumP = 0.0
            var sumS = 0.0
            for (q in pts) {
                sumP += q.pressure?.takeIf { it.isFinite() }?.coerceIn(0.0, 1.0) ?: 0.5
                sumS += InkGeometry.pencilShade(q.tilt)
            }
            val local = (0.35 + 0.65 * sumP / pts.size) * (1 - 0.4 * sumS / pts.size)
            level = (style.rgba.a * local).roundToInt().coerceIn(0, 255)
        }
        return Piece(path, RectF(b.x.toFloat(), b.y.toFloat(), (b.x + b.w).toFloat(), (b.y + b.h).toFloat()), level)
    }

    private fun updatePaint(points: List<StrokePoint>) {
        // The committed stroke's paint (a pencil's opacity and grain strength are means over its samples).
        val paint = InkGeometry.paint(style, points, 0)
        val c = paint.color
        argb = Color.argb(255, c.r, c.g, c.b)
        // Quantized so that the slowly moving pencil mean redraws the stroke only now and then.
        val a = (c.a * paint.opacity).roundToInt().coerceIn(0, 255)
        alpha = if (tool == InkTool.PENCIL) 255 else a
        grain = paint.grain?.let { it.copy(strength = (it.strength * 20).roundToInt() / 20.0) }
    }

    companion object {
        const val CHUNK = 24

        private val opaque = Paint(Paint.ANTI_ALIAS_FLAG)

        /** Draws a frame in page coordinates (the canvas is already in page points). Any thread. */
        fun draw(canvas: Canvas, f: Frame) {
            val bounds = f.bounds ?: return
            if (!f.pencil) {
                canvas.saveLayerAlpha(bounds, f.alpha)
                val fill = Paint(opaque).apply { color = f.argb }
                for (p in f.pieces) canvas.drawPath(p.path, fill)
                canvas.restore()
                return
            }
            // A pencil: each piece's opacity (as the red channel on black, the highest where pieces overlap) becomes the
            // alpha of the pencil color, then the grain masks it.
            canvas.saveLayer(bounds, null)
            val r = Color.red(f.argb).toFloat()
            val g = Color.green(f.argb).toFloat()
            val b = Color.blue(f.argb).toFloat()
            val toAlpha = Paint().apply {
                colorFilter = android.graphics.ColorMatrixColorFilter(floatArrayOf(
                    0f, 0f, 0f, 0f, r,
                    0f, 0f, 0f, 0f, g,
                    0f, 0f, 0f, 0f, b,
                    1f, 0f, 0f, 0f, 0f,
                ))
            }
            canvas.saveLayer(bounds, toAlpha)
            canvas.drawColor(Color.BLACK)
            val fill = Paint(opaque).apply { blendMode = android.graphics.BlendMode.LIGHTEN }
            for (p in f.pieces) {
                fill.color = Color.argb(255, p.level, 0, 0)
                canvas.drawPath(p.path, fill)
            }
            canvas.restore()
            f.grain?.let { drawGrain(canvas, bounds, it, f.pixelsPerPoint) }
            canvas.restore()
        }

        // The pencil grain, anchored to the page (cells of CELL points), as an alpha mask (InkGeometry.grainAlpha).
        private const val CELL = 32.0
        private val cells = object : LruCache<String, Bitmap>(8 * 1024 * 1024) {
            override fun sizeOf(key: String, value: Bitmap) = value.allocationByteCount
        }

        private fun drawGrain(canvas: Canvas, area: RectF, g: GrainTexture, pixelsPerPoint: Float) {
            val res = min(3, max(1, ceil(pixelsPerPoint.toDouble()).toInt()))
            val n = (CELL * res).toInt()
            for (iy in floor(area.top / CELL).toInt()..floor(area.bottom / CELL).toInt()) {
                for (ix in floor(area.left / CELL).toInt()..floor(area.right / CELL).toInt()) {
                    val key = "${g.seed}|${g.scale}|${g.strength}|$res|$ix|$iy"
                    val bmp = synchronized(cells) { cells.get(key) } ?: run {
                        val bytes = ByteArray(n * n)
                        for (j in 0 until n) for (i in 0 until n) {
                            val x = ix * CELL + (i + 0.5) / res
                            val y = iy * CELL + (j + 0.5) / res
                            bytes[j * n + i] = (InkGeometry.grainAlpha(x, y, g) * 255).roundToInt().coerceIn(0, 255).toByte()
                        }
                        Bitmap.createBitmap(n, n, Bitmap.Config.ALPHA_8).also {
                            it.copyPixelsFromBuffer(java.nio.ByteBuffer.wrap(bytes))
                            synchronized(cells) { cells.put(key, it) }
                        }
                    }
                    val x0 = (ix * CELL).toFloat()
                    val y0 = (iy * CELL).toFloat()
                    // A shader (drawBitmap ignores DST_IN with an ALPHA_8 bitmap).
                    val shader = android.graphics.BitmapShader(bmp, android.graphics.Shader.TileMode.CLAMP, android.graphics.Shader.TileMode.CLAMP)
                    shader.setLocalMatrix(android.graphics.Matrix().apply { setScale(1f / res, 1f / res); postTranslate(x0, y0) })
                    val mask = Paint().apply { this.shader = shader; blendMode = android.graphics.BlendMode.DST_IN; isFilterBitmap = true }
                    canvas.drawRect(x0, y0, x0 + CELL.toFloat(), y0 + CELL.toFloat(), mask)
                }
            }
        }
    }
}
