package dev.libreta.core

import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.ceil
import kotlin.math.hypot
import kotlin.math.sin
import kotlin.math.sqrt

// Ink geometry (docs/SPEC.md "Ink"), port of LibretaCore's InkMath / InkGeometry / InkSmoothing. Same constants, same
// order of operations, so outlines agree with Swift within conformance/ink's tolerance.

/** Small deterministic geometry helpers (LibretaCore `InkMath`). */
object InkMath {
    /** √(dx² + dy²) from correctly rounded IEEE operations only (LibretaCore `InkMath.length`): same bits as Swift. */
    @Suppress("NOTHING_TO_INLINE")
    inline fun length(dx: Double, dy: Double): Double = sqrt(dx * dx + dy * dy)

    /** Rounds half away from zero to 0.01 (conformance output of geometry). */
    fun round2(v: Double): Double {
        if (!v.isFinite()) return v
        val r = floor(abs(v) * 100 + 0.5) / 100
        return if (v < 0) -r else r
    }

    fun clamp(v: Double, lo: Double, hi: Double): Double = if (v < lo) lo else if (v > hi) hi else v

    fun smoothstep(t: Double): Double {
        val c = clamp(t, 0.0, 1.0)
        return c * c * (3 - 2 * c)
    }

    fun segmentDistanceSquared(px: Double, py: Double, ax: Double, ay: Double, bx: Double, by: Double): Double {
        val dx = bx - ax
        val dy = by - ay
        val len2 = dx * dx + dy * dy
        var t = 0.0
        if (len2 > 0) {
            t = ((px - ax) * dx + (py - ay) * dy) / len2
            t = clamp(t, 0.0, 1.0)
        }
        val qx = ax + t * dx - px
        val qy = ay + t * dy - py
        return qx * qx + qy * qy
    }

    fun orient(ax: Double, ay: Double, bx: Double, by: Double, cx: Double, cy: Double): Double =
        (bx - ax) * (cy - ay) - (by - ay) * (cx - ax)

    fun segmentsIntersect(a1: Point, a2: Point, b1: Point, b2: Point): Boolean {
        val d1 = orient(b1.x, b1.y, b2.x, b2.y, a1.x, a1.y)
        val d2 = orient(b1.x, b1.y, b2.x, b2.y, a2.x, a2.y)
        val d3 = orient(a1.x, a1.y, a2.x, a2.y, b1.x, b1.y)
        val d4 = orient(a1.x, a1.y, a2.x, a2.y, b2.x, b2.y)
        if (((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0))) return true
        fun onSegment(p: Point, q: Point, r: Point): Boolean =
            swiftMin(p.x, q.x) <= r.x && r.x <= swiftMax(p.x, q.x) && swiftMin(p.y, q.y) <= r.y && r.y <= swiftMax(p.y, q.y)
        if (d1 == 0.0 && onSegment(b1, b2, a1)) return true
        if (d2 == 0.0 && onSegment(b1, b2, a2)) return true
        if (d3 == 0.0 && onSegment(a1, a2, b1)) return true
        if (d4 == 0.0 && onSegment(a1, a2, b2)) return true
        return false
    }

    fun segmentSegmentDistanceSquared(a1: Point, a2: Point, b1: Point, b2: Point): Double {
        if (segmentsIntersect(a1, a2, b1, b2)) return 0.0
        val d1 = segmentDistanceSquared(a1.x, a1.y, b1.x, b1.y, b2.x, b2.y)
        val d2 = segmentDistanceSquared(a2.x, a2.y, b1.x, b1.y, b2.x, b2.y)
        val d3 = segmentDistanceSquared(b1.x, b1.y, a1.x, a1.y, a2.x, a2.y)
        val d4 = segmentDistanceSquared(b2.x, b2.y, a1.x, a1.y, a2.x, a2.y)
        return swiftMin(swiftMin(d1, d2), swiftMin(d3, d4))
    }

    fun pointInPolygon(px: Double, py: Double, poly: List<Point>): Boolean {
        val n = poly.size
        if (n < 3) return false
        var inside = false
        var j = n - 1
        for (i in 0 until n) {
            val a = poly[i]
            val b = poly[j]
            if ((a.y > py) != (b.y > py)) {
                val xCross = (b.x - a.x) * (py - a.y) / (b.y - a.y) + a.x
                if (px < xCross) inside = !inside
            }
            j = i
        }
        return inside
    }

    fun signedArea(poly: List<Point>): Double {
        val n = poly.size
        if (n < 3) return 0.0
        var s = 0.0
        var j = n - 1
        for (i in 0 until n) {
            s += poly[j].x * poly[i].y - poly[i].x * poly[j].y
            j = i
        }
        return s / 2
    }

    fun clip(subject: List<Point>, toConvex: List<Point>): List<Point> {
        val clip = toConvex
        if (clip.size < 3 || subject.size < 3) return emptyList()
        val orientation = if (signedArea(clip) >= 0) 1.0 else -1.0
        var output: List<Point> = subject
        var j = clip.size - 1
        for (i in clip.indices) {
            val a = clip[j]
            val b = clip[i]
            j = i
            val input = output
            val out = ArrayList<Point>()
            output = out
            val last = input.lastOrNull() ?: break
            fun inside(p: Point) = orient(a.x, a.y, b.x, b.y, p.x, p.y) * orientation >= 0
            fun intersection(p: Point, q: Point): Point {
                val d1 = orient(a.x, a.y, b.x, b.y, p.x, p.y)
                val d2 = orient(a.x, a.y, b.x, b.y, q.x, q.y)
                val t = d1 / (d1 - d2)
                return Point(p.x + (q.x - p.x) * t, p.y + (q.y - p.y) * t)
            }
            var prev = last
            for (cur in input) {
                val curIn = inside(cur)
                val prevIn = inside(prev)
                if (curIn) {
                    if (!prevIn) out.add(intersection(prev, cur))
                    out.add(cur)
                } else if (prevIn) {
                    out.add(intersection(prev, cur))
                }
                prev = cur
            }
        }
        return output
    }

    /** Swift `truncatingRemainder` is C `fmod`, as Kotlin's `%` on doubles. */
    fun normalizeDegrees(a: Double): Double {
        if (!a.isFinite()) return 0.0
        var n = a % 360.0
        if (n < 0) n += 360.0
        if (n >= 360) n -= 360.0
        return n
    }

    fun interpolate(a: StrokePoint, b: StrokePoint, t: Double): StrokePoint {
        var pressure: Double? = null
        if (a.pressure != null && b.pressure != null) pressure = a.pressure + (b.pressure - a.pressure) * t
        var d = b.azimuth - a.azimuth
        if (d > 180) d -= 360 else if (d <= -180) d += 360
        return StrokePoint(
            a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, pressure,
            a.tilt + (b.tilt - a.tilt) * t, normalizeDegrees(a.azimuth + d * t), a.time + (b.time - a.time) * t,
        )
    }

    fun length(points: List<StrokePoint>): Double {
        var l = 0.0
        if (points.size < 2) return 0.0
        for (i in 1 until points.size) l += hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)
        return l
    }
}

/** Accumulates a bounding box. */
class BoundsAccumulator {
    var minX = Double.POSITIVE_INFINITY
    var minY = Double.POSITIVE_INFINITY
    var maxX = Double.NEGATIVE_INFINITY
    var maxY = Double.NEGATIVE_INFINITY

    fun add(x: Double, y: Double) {
        if (x < minX) minX = x
        if (x > maxX) maxX = x
        if (y < minY) minY = y
        if (y > maxY) maxY = y
    }

    val rect: Rect? get() = if (minX <= maxX) Rect(minX, minY, maxX - minX, maxY - minY) else null
}

enum class InkLayer(val raw: String) { HIGHLIGHTER("highlighter"), INK("ink") }

data class InkOutline(val paths: List<VectorPath>, val paint: Paint, val layer: InkLayer, val bounds: Rect) {
    companion object {
        val empty = InkOutline(emptyList(), Paint(RGBAColor.black), InkLayer.INK, Rect.zero)
    }
}

data class InkToolProfile(
    val thinning: Double, val smoothing: Double, val streamline: Double, val taperStart: Double, val taperEnd: Double,
    val roundCaps: Boolean, val minWidthFactor: Double, val maxWidthFactor: Double,
)

object InkGeometry {
    const val MIN_STEP = 0.025
    const val SPLIT_TURN_DEGREES = 30.0
    internal const val SPLIT_TURN_COS = 0.8660254037844387
    const val MIN_RADIUS = 0.02
    const val CHISEL_THICKNESS = 0.3
    const val HIGHLIGHTER_ALPHA = 0x59
    const val PENCIL_SHADE_START = 45.0
    const val PENCIL_SHADE_FULL = 75.0
    const val PENCIL_GRAIN_SCALE = 0.75
    internal const val KAPPA = 0.5522847498307936

    fun widthPresets(tool: InkTool): List<Double> = when (tool) {
        InkTool.BALLPOINT -> listOf(0.8, 1.4, 2.2)
        InkTool.FOUNTAIN -> listOf(1.0, 1.8, 2.8)
        InkTool.PENCIL -> listOf(1.0, 1.6, 2.6)
        InkTool.MARKER -> listOf(3.0, 5.0, 8.0)
        InkTool.HIGHLIGHTER -> listOf(8.0, 12.0, 18.0)
    }

    val widthSliderRange = 0.2..24.0

    fun profile(tool: InkTool): InkToolProfile = when (tool) {
        InkTool.BALLPOINT -> InkToolProfile(0.15, 0.5, 0.35, 0.0, 0.0, true, 0.85, 1.15)
        InkTool.FOUNTAIN -> InkToolProfile(0.6, 0.5, 0.45, 4.0, 6.0, true, 0.4, 1.6)
        InkTool.PENCIL -> InkToolProfile(0.0, 0.5, 0.3, 0.0, 0.0, true, 1.0, 1.0)
        InkTool.MARKER -> InkToolProfile(0.1, 0.5, 0.4, 0.0, 0.0, true, 0.9, 1.1)
        InkTool.HIGHLIGHTER -> InkToolProfile(0.0, 0.75, 0.5, 0.0, 0.0, false, 1.0, 1.0)
    }

    fun storedColor(color: RGBAColor, tool: InkTool): String =
        (if (tool == InkTool.HIGHLIGHTER) color.copy(a = HIGHLIGHTER_ALPHA) else color).hex

    fun pencilShade(tilt: Double): Double {
        if (!tilt.isFinite()) return 0.0
        return InkMath.smoothstep((tilt - PENCIL_SHADE_START) / (PENCIL_SHADE_FULL - PENCIL_SHADE_START))
    }

    internal fun roundRadius(p: StrokePoint, width: Double, tool: InkTool, profile: InkToolProfile): Double {
        val half = width / 2
        val r: Double
        if (tool == InkTool.PENCIL) {
            r = half * (1 + 2 * pencilShade(p.tilt))
        } else {
            var pressure = 0.5
            val pr = p.pressure
            if (pr != null && pr.isFinite()) pressure = InkMath.clamp(pr, 0.0, 1.0)
            r = half * (profile.minWidthFactor + (profile.maxWidthFactor - profile.minWidthFactor) * pressure)
        }
        return if (r < MIN_RADIUS) MIN_RADIUS else r
    }

    internal class Axes(val ax: Double, val ay: Double, val bx: Double, val by: Double)

    internal fun chiselAxes(p: StrokePoint, width: Double): Axes {
        val a = swiftMax(width / 2, MIN_RADIUS)
        val b = swiftMax(width * CHISEL_THICKNESS / 2, MIN_RADIUS)
        val azimuth = if (p.azimuth.isFinite()) p.azimuth else 0.0
        val rad = azimuth * Math.PI / 180
        val s = sin(rad)
        val c = cos(rad)
        return Axes(-s * a, c * a, c * b, s * b)
    }

    fun reach(p: StrokePoint, style: StrokeStyle): Double {
        if (style.tool == InkTool.HIGHLIGHTER) return swiftMax(style.width / 2, MIN_RADIUS)
        return roundRadius(p, style.width, style.tool, profile(style.tool))
    }

    internal class Sample(
        @JvmField var x: Double, @JvmField var y: Double, @JvmField var r: Double,
        @JvmField var ax: Double, @JvmField var ay: Double, @JvmField var bx: Double, @JvmField var by: Double,
    )

    fun outline(points: List<StrokePoint>, style: StrokeStyle, seed: Long = 0): InkOutline {
        val tool = style.tool
        if (!style.width.isFinite() || style.width <= 0) return InkOutline.empty
        val finite = points.filter { it.x.isFinite() && it.y.isFinite() }
        if (finite.isEmpty()) return InkOutline.empty
        val (dense, builder) = budgetedOutline(taperedPressures(finite, style), style)
        val path = VectorPath(builder.commands, FillRule.NON_ZERO)
        var paint = paint(style, finite, seed)
        val grain = paint.grain
        if (tool == InkTool.PENCIL && grain != null) {
            pencilPressure(dense, style)?.let { (field, opacity) ->
                paint = paint.copy(opacity = opacity, grain = grain.copy(pressure = field))
            }
        }
        return InkOutline(
            listOf(path), paint,
            if (tool == InkTool.HIGHLIGHTER) InkLayer.HIGHLIGHTER else InkLayer.INK, builder.bounds.rect ?: Rect.zero,
        )
    }

    // Render budget (LibretaCore `InkGeometry.outlineCostBudget` / `outlineCost` / `budgetedOutline`).

    /** max(Σ|Δx|, Σ|Δy|)² / area of an outline: over it, the stroke is drawn from every k-th sample. */
    const val OUTLINE_COST_BUDGET = 200_000.0

    fun outlineCost(commands: List<PathCommand>, bounds: Rect?): Double {
        if (bounds == null) return 0.0
        var ex = 0.0
        var ey = 0.0
        var cx = 0.0
        var cy = 0.0
        var sx = 0.0
        var sy = 0.0
        fun to(x: Double, y: Double) {
            ex += abs(x - cx)
            ey += abs(y - cy)
            cx = x
            cy = y
        }
        for (c in commands) {
            when (c) {
                is PathCommand.Move -> { cx = c.p.x; cy = c.p.y; sx = c.p.x; sy = c.p.y }
                is PathCommand.Line -> to(c.p.x, c.p.y)
                is PathCommand.Quad -> { to(c.control.x, c.control.y); to(c.to.x, c.to.y) }
                is PathCommand.Cubic -> { to(c.control1.x, c.control1.y); to(c.control2.x, c.control2.y); to(c.to.x, c.to.y) }
                PathCommand.Close -> to(sx, sy)
            }
        }
        val e = maxOf(ex, ey)
        return e * e / (maxOf(bounds.w, 1.0) * maxOf(bounds.h, 1.0))
    }

    /** The outline within [OUTLINE_COST_BUDGET] (LibretaCore `budgetedOutline`): dense samples, builder, step k. */
    fun budgetedOutline(tapered: List<StrokePoint>, style: StrokeStyle): Triple<List<StrokePoint>, OutlineBuilder, Int> {
        val roll = style.tool == InkTool.HIGHLIGHTER
        fun build(pts: List<StrokePoint>): Pair<List<StrokePoint>, OutlineBuilder> {
            val dense = densify(pts, roll)
            val builder = OutlineBuilder(outlineSamples(dense, style), roll)
            builder.build()
            return dense to builder
        }
        var (dense, builder) = build(tapered)
        val cost = outlineCost(builder.commands, builder.bounds.rect)
        if (cost <= OUTLINE_COST_BUDGET || tapered.size <= 2) return Triple(dense, builder, 1)
        var k = maxOf(2, ceil(sqrt(cost / OUTLINE_COST_BUDGET)).toInt())
        while (true) {
            val kept = ArrayList<StrokePoint>(tapered.size / k + 2)
            var i = 0
            while (i < tapered.size - 1) { kept.add(tapered[i]); i += k }
            kept.add(tapered[tapered.size - 1])
            val (d, b) = build(kept)
            dense = d
            builder = b
            if (kept.size <= 2 || outlineCost(b.commands, b.bounds.rect) <= OUTLINE_COST_BUDGET) return Triple(dense, builder, k)
            k *= 2
        }
    }

    /** The outline of the whole stroke, without the budget (conformance `ink.budget`). */
    fun fullOutlineForTests(tapered: List<StrokePoint>, style: StrokeStyle): OutlineBuilder {
        val roll = style.tool == InkTool.HIGHLIGHTER
        return OutlineBuilder(outlineSamples(densify(tapered, roll), style), roll).also { it.build() }
    }

    // Taper and sparse samples (LibretaCore `InkGeometry.taperedPressures` / `densify` / `pencilPressure`).

    /** A pressure-less stroke of a tool with taper as the synthetic pressures `0.5 × ease(f)` that draw its taper. */
    fun taperedPressures(points: List<StrokePoint>, style: StrokeStyle): List<StrokePoint> {
        val prof = profile(style.tool)
        if (style.tool == InkTool.HIGHLIGHTER || !(prof.taperStart > 0 || prof.taperEnd > 0) || points.size <= 1 ||
            !points.all { it.pressure == null }
        ) return points
        val width = style.width
        val dist = DoubleArray(points.size)
        for (i in 1 until points.size) {
            val dx = points[i].x - points[i - 1].x
            val dy = points[i].y - points[i - 1].y
            dist[i] = dist[i - 1] + (if (dx.isFinite() && dy.isFinite()) InkMath.length(dx, dy) else 0.0)
        }
        val total = dist[points.size - 1]
        var ts = prof.taperStart * width
        var te = prof.taperEnd * width
        if (ts + te > total && ts + te > 0) {
            val k = total / (ts + te)
            ts *= k; te *= k
        }
        return points.mapIndexed { i, p ->
            val fs = if (ts > 0) swiftMin(1.0, dist[i] / ts) else 1.0
            val fe = if (te > 0) swiftMin(1.0, (total - dist[i]) / te) else 1.0
            val f = swiftMin(fs, fe)
            p.copy(pressure = 0.5 * (f * (2 - f)))
        }
    }

    internal const val DENSIFY_TURN_COS = 0.9902680687415704
    internal const val DENSIFY_GENTLE_COS = 0.9993908270190958
    internal const val COS15 = 0.9659258262890683
    internal const val CORNER_COS = 0.5
    internal const val DENSIFY_MIN_LENGTH = 1.0
    const val DENSIFY_MAX_GAP = 2.0
    internal const val DENSIFY_MAX_STEPS = 32

    /** Sparse samples filled in with a centripetal Catmull–Rom curve (LibretaCore `densify`; same rules). */
    fun densify(pts: List<StrokePoint>, roll: Boolean = false): List<StrokePoint> {
        if (pts.size <= 1) return pts
        val out = ArrayList<StrokePoint>(pts.size)
        val minStep2 = MIN_STEP * MIN_STEP
        fun far(a: StrokePoint, b: StrokePoint): Boolean {
            val dx = b.x - a.x
            val dy = b.y - a.y
            return dx * dx + dy * dy >= minStep2
        }
        for (i in 0 until pts.size - 1) {
            val p1 = pts[i]
            val p2 = pts[i + 1]
            out.add(p1)
            val len = InkMath.length(p2.x - p1.x, p2.y - p1.y)
            var dAz = p2.azimuth - p1.azimuth
            if (dAz.isFinite()) dAz -= 360 * floor((dAz + 180) / 360)
            val rollSteps = if (roll && len >= 2 * MIN_STEP && abs(dAz) > 8) minOf(DENSIFY_MAX_STEPS, ceil(abs(dAz) / 8).toInt()) else 1
            if (!(len >= DENSIFY_MIN_LENGTH || rollSteps > 1)) continue
            val vx = (p2.x - p1.x) / len
            val vy = (p2.y - p1.y) / len
            var c1 = 1.0
            var c2 = 1.0
            var q0x = 2 * p1.x - p2.x
            var q0y = 2 * p1.y - p2.y
            var q3x = 2 * p2.x - p1.x
            var q3y = 2 * p2.y - p1.y
            if (i > 0 && far(pts[i - 1], p1)) {
                val p0 = pts[i - 1]
                val l = InkMath.length(p1.x - p0.x, p1.y - p0.y)
                val c = ((p1.x - p0.x) * vx + (p1.y - p0.y) * vy) / l
                if (c > CORNER_COS) { c1 = c; q0x = p0.x; q0y = p0.y }
            }
            if (i + 2 < pts.size && far(p2, pts[i + 2])) {
                val p3 = pts[i + 2]
                val l = InkMath.length(p3.x - p2.x, p3.y - p2.y)
                val c = (vx * (p3.x - p2.x) + vy * (p3.y - p2.y)) / l
                if (c > CORNER_COS) { c2 = c; q3x = p3.x; q3y = p3.y }
            }
            val turn = swiftMin(c1, c2)
            var n = 1
            if (len >= DENSIFY_MIN_LENGTH && (turn < DENSIFY_TURN_COS || (len > DENSIFY_MAX_GAP && turn < DENSIFY_GENTLE_COS))) {
                val turnSteps = if (turn >= COS15) 2 else if (turn >= SPLIT_TURN_COS) 4 else 8
                n = minOf(DENSIFY_MAX_STEPS, maxOf(2, maxOf(ceil(len / DENSIFY_MAX_GAP).toInt(), turnSteps)))
            }
            n = maxOf(n, rollSteps)
            if (n <= 1) continue
            val t0 = 0.0
            val t1 = t0 + sqrt(InkMath.length(p1.x - q0x, p1.y - q0y))
            val t2 = t1 + sqrt(len)
            val t3 = t2 + sqrt(InkMath.length(q3x - p2.x, q3y - p2.y))
            for (k in 1 until n) {
                val u = k.toDouble() / n.toDouble()
                val t = t1 + (t2 - t1) * u
                val a1x = (t1 - t) / (t1 - t0) * q0x + (t - t0) / (t1 - t0) * p1.x
                val a1y = (t1 - t) / (t1 - t0) * q0y + (t - t0) / (t1 - t0) * p1.y
                val a2x = (t2 - t) / (t2 - t1) * p1.x + (t - t1) / (t2 - t1) * p2.x
                val a2y = (t2 - t) / (t2 - t1) * p1.y + (t - t1) / (t2 - t1) * p2.y
                val a3x = (t3 - t) / (t3 - t2) * p2.x + (t - t2) / (t3 - t2) * q3x
                val a3y = (t3 - t) / (t3 - t2) * p2.y + (t - t2) / (t3 - t2) * q3y
                val b1x = (t2 - t) / (t2 - t0) * a1x + (t - t0) / (t2 - t0) * a2x
                val b1y = (t2 - t) / (t2 - t0) * a1y + (t - t0) / (t2 - t0) * a2y
                val b2x = (t3 - t) / (t3 - t1) * a2x + (t - t1) / (t3 - t1) * a3x
                val b2y = (t3 - t) / (t3 - t1) * a2y + (t - t1) / (t3 - t1) * a3y
                val x = (t2 - t) / (t2 - t1) * b1x + (t - t1) / (t2 - t1) * b2x
                val y = (t2 - t) / (t2 - t1) * b1y + (t - t1) / (t2 - t1) * b2y
                val pa = p1.pressure
                val pb = p2.pressure
                val pressure = if (pa != null && pb != null) pa + (pb - pa) * u else null
                out.add(
                    StrokePoint(
                        x, y, pressure, p1.tilt + (p2.tilt - p1.tilt) * u, p1.azimuth + dAz * u,
                        p1.time + (p2.time - p1.time) * u,
                    ),
                )
            }
        }
        out.add(pts[pts.size - 1])
        return out
    }

    /**
     * The pencil's local pressure and shade as a grain field, with the outline's opacity (LibretaCore
     * `pencilPressure`): each sample draws `o = (0.35 + 0.65 p)(1 − 0.4 s)`; the opacity is the highest o, the factor
     * o / that opacity and the shade gives the grain strength there. Null when no sample has a pressure and the shade
     * is uniform.
     */
    internal fun pencilPressure(dense: List<StrokePoint>, style: StrokeStyle): Pair<GrainPressure, Double>? {
        val hasPressure = dense.any { it.pressure != null }
        val shades = DoubleArray(dense.size) { pencilShade(dense[it].tilt) }
        val uniformShade = shades.all { it == shades.firstOrNull() }
        if (dense.isEmpty() || (!hasPressure && uniformShade)) return null
        val local = DoubleArray(dense.size)
        var reach = 0.0
        var top = 0.0
        val prof = profile(InkTool.PENCIL)
        for ((i, p) in dense.withIndex()) {
            var pr = 0.5
            val v = p.pressure
            if (v != null && v.isFinite()) pr = InkMath.clamp(v, 0.0, 1.0)
            val o = (0.35 + 0.65 * pr) * (1 - 0.4 * shades[i])
            local[i] = o
            top = swiftMax(top, o)
            reach = swiftMax(reach, roundRadius(p, style.width, InkTool.PENCIL, prof))
        }
        val field = GrainPressure(
            DoubleArray(dense.size) { dense[it].x }, DoubleArray(dense.size) { dense[it].y },
            DoubleArray(dense.size) { local[it] / top }, reach, if (uniformShade) null else shades,
        )
        return field to top
    }

    /** Mean pressure (0.5 without one) and mean shade of a pencil stroke's samples (LibretaCore `pencilMeans`). */
    internal fun pencilMeans(points: List<StrokePoint>): Pair<Double, Double> {
        var sumP = 0.0
        var sumS = 0.0
        for (p in points) {
            var pr = 0.5
            val v = p.pressure
            if (v != null && v.isFinite()) pr = InkMath.clamp(v, 0.0, 1.0)
            sumP += pr
            sumS += pencilShade(p.tilt)
        }
        val n = maxOf(points.size, 1).toDouble()
        return (if (points.isEmpty()) 0.5 else sumP / n) to sumS / n
    }

    /** Outline of a stored stroke element (null for text/images). Throws when the blob is damaged. */
    fun outline(element: Element): InkOutline? {
        val c = element.content as? ElementContent.Stroke ?: return null
        return outline(element.strokePoints(), c.style, grainSeed(element))
    }

    /** Pencil grain seed of a stored element: its style's `grain` (copies keep the original's), else its id's seed. */
    fun grainSeed(element: Element): Long =
        (element.content as? ElementContent.Stroke)?.style?.grain ?: seed(element.id)

    internal fun outlineSamples(points: List<StrokePoint>, style: StrokeStyle): List<Sample> {
        val tool = style.tool
        val width = style.width
        val prof = profile(tool)
        val chisel = tool == InkTool.HIGHLIGHTER
        val out = ArrayList<Sample>(points.size)
        val minStep2 = MIN_STEP * MIN_STEP
        for (p in points) {
            val s = Sample(p.x, p.y, 0.0, 0.0, 0.0, 0.0, 0.0)
            if (chisel) {
                val a = chiselAxes(p, width)
                s.ax = a.ax; s.ay = a.ay; s.bx = a.bx; s.by = a.by
                s.r = swiftMax(width / 2, MIN_RADIUS)
            } else {
                s.r = roundRadius(p, width, tool, prof)
            }
            val last = out.lastOrNull()
            if (last != null) {
                val dx = s.x - last.x
                val dy = s.y - last.y
                if (dx * dx + dy * dy < minStep2) {
                    if (s.r > last.r) last.r = s.r
                    continue
                }
            }
            out.add(s)
        }
        return out
    }

    fun paint(style: StrokeStyle, points: List<StrokePoint>, seed: Long): Paint = when (style.tool) {
        InkTool.BALLPOINT, InkTool.FOUNTAIN, InkTool.MARKER -> Paint(style.rgba, 1.0, BlendMode.NORMAL)
        InkTool.HIGHLIGHTER -> Paint(style.rgba, 1.0, BlendMode.MULTIPLY)
        InkTool.PENCIL -> {
            val (meanP, meanS) = pencilMeans(points)
            val opacity = (0.35 + 0.65 * meanP) * (1 - 0.4 * meanS)
            Paint(style.rgba, opacity, BlendMode.NORMAL, GrainTexture(seed, PENCIL_GRAIN_SCALE, 0.4 + 0.3 * meanS))
        }
    }

    /** FNV-1a 64 over the UTF-8 bytes of the id (an unsigned 64-bit value held in a Long). */
    fun seed(elementId: String): Long {
        var h = -0x340d631b7bdddcdbL // 0xcbf29ce484222325
        for (b in elementId.toByteArray(Charsets.UTF_8)) {
            h = h xor (b.toLong() and 0xFF)
            h *= 0x100000001b3L
        }
        return h
    }

    fun grainAlpha(x: Double, y: Double, texture: GrainTexture): Double {
        if (!x.isFinite() || !y.isFinite()) return 1.0
        val local = texture.pressure?.sample(x, y)
        val strength = local?.second?.let { 0.4 + 0.3 * it } ?: texture.strength
        var alpha = 1.0
        if (strength > 0 && texture.scale > 0 && texture.scale.isFinite()) {
            val n1 = valueNoise(x / texture.scale, y / texture.scale, texture.seed)
            val s2 = texture.scale * 0.5
            val n2 = valueNoise(x / s2, y / s2, texture.seed xor -0x61c8864680b583ebL)
            val n = 0.65 * n1 + 0.35 * n2
            alpha = InkMath.clamp(1 - InkMath.clamp(strength, 0.0, 1.0) * n, 0.0, 1.0)
        }
        if (local != null) alpha = InkMath.clamp(alpha * local.first, 0.0, 1.0)
        return alpha
    }

    internal fun valueNoise(u: Double, v: Double, seed: Long): Double {
        val cu = InkMath.clamp(u, -1e15, 1e15)
        val cv = InkMath.clamp(v, -1e15, 1e15)
        val fu = floor(cu)
        val fv = floor(cv)
        val ix = fu.toLong()
        val iy = fv.toLong()
        val tx = InkMath.smoothstep(cu - fu)
        val ty = InkMath.smoothstep(cv - fv)
        val h00 = latticeValue(ix, iy, seed)
        val h10 = latticeValue(ix + 1, iy, seed)
        val h01 = latticeValue(ix, iy + 1, seed)
        val h11 = latticeValue(ix + 1, iy + 1, seed)
        val a = h00 + (h10 - h00) * tx
        val b = h01 + (h11 - h01) * tx
        return a + (b - a) * ty
    }

    internal fun latticeValue(ix: Long, iy: Long, seed: Long): Double {
        var h = seed + ix * -0x61c8864680b583ebL
        h = h xor (iy * -0x3d4d51c2d82b14b1L)
        h = (h xor (h ushr 30)) * -0x40a7b892e31b1a47L
        h = (h xor (h ushr 27)) * -0x6b2fb644ecceee15L
        h = h xor (h ushr 31)
        return (h ushr 11).toDouble() * (1.0 / (1L shl 53).toDouble())
    }

    // MARK: Hit testing

    fun hitTest(element: Element, point: Point, tolerance: Double): Boolean {
        val tol = swiftMax(tolerance, 0.0)
        if (!element.bounds.outsetBy(tol).contains(point)) return false
        return when (val c = element.content) {
            is ElementContent.Stroke -> strokeHit(element.strokePoints(), c.style, point, tol)
            is ElementContent.Text -> c.data.frame.outsetBy(tol).contains(point)
            is ElementContent.Image -> imageContains(c.data, point, tol)
        }
    }

    internal fun strokeHit(pts: List<StrokePoint>, style: StrokeStyle, point: Point, tolerance: Double): Boolean {
        val first = pts.firstOrNull() ?: return false
        if (pts.size == 1) {
            val r = tolerance + reach(first, style)
            return InkMath.segmentDistanceSquared(point.x, point.y, first.x, first.y, first.x, first.y) <= r * r
        }
        var prevReach = reach(first, style)
        for (i in 1 until pts.size) {
            val a = pts[i - 1]
            val b = pts[i]
            val rb = reach(b, style)
            val r = tolerance + swiftMax(prevReach, rb)
            if (InkMath.segmentDistanceSquared(point.x, point.y, a.x, a.y, b.x, b.y) <= r * r) return true
            prevReach = rb
        }
        return false
    }

    internal fun imageContains(img: ImageData, point: Point, tolerance: Double): Boolean {
        val c = img.frame.center
        val rad = -img.rotation * Math.PI / 180
        val cs = cos(rad)
        val sn = sin(rad)
        val dx = point.x - c.x
        val dy = point.y - c.y
        val local = Point(c.x + cs * dx - sn * dy, c.y + sn * dx + cs * dy)
        return img.frame.outsetBy(tolerance).contains(local)
    }
}

/** Builds the outline subpaths of one stroke (LibretaCore `OutlineBuilder`). */
class OutlineBuilder internal constructor(private val s: List<InkGeometry.Sample>, private val chisel: Boolean) {
    val commands = ArrayList<PathCommand>()
    val bounds = BoundsAccumulator()
    private var ux = DoubleArray(0)
    private var uy = DoubleArray(0)

    class Vertex(val i: Int, var tx: Double, var ty: Double)

    private class Corner(val sa: Double, val sb: Double) {
        fun same(o: Corner) = sa == o.sa && sb == o.sb
    }

    fun build() {
        val n = s.size
        if (n == 0) return
        for (q in s) {
            if (chisel) {
                val ex = abs(q.ax) + abs(q.bx)
                val ey = abs(q.ay) + abs(q.by)
                bounds.add(q.x - ex, q.y - ey); bounds.add(q.x + ex, q.y + ey)
            } else {
                bounds.add(q.x - q.r, q.y - q.r); bounds.add(q.x + q.r, q.y + q.r)
            }
        }
        if (n == 1) {
            emit(listOf(Vertex(0, 1.0, 0.0)))
            return
        }
        ux = DoubleArray(n - 1)
        uy = DoubleArray(n - 1)
        for (k in 0 until n - 1) {
            val dx = s[k + 1].x - s[k].x
            val dy = s[k + 1].y - s[k].y
            val len = InkMath.length(dx, dy)
            ux[k] = dx / len; uy[k] = dy / len
        }
        var piece = arrayListOf(Vertex(0, ux[0], uy[0]))
        var i = 1
        while (i < n) {
            val isLast = i == n - 1
            val sharp = !isLast && (ux[i - 1] * ux[i] + uy[i - 1] * uy[i]) < InkGeometry.SPLIT_TURN_COS
            val v = Vertex(i, ux[i - 1], uy[i - 1])
            if (!isLast && !sharp) {
                val bx = ux[i - 1] + ux[i]
                val by = uy[i - 1] + uy[i]
                val bl = InkMath.length(bx, by)
                v.tx = bx / bl; v.ty = by / bl
            }
            if (piece.size >= 2 && folds(piece[piece.size - 1], v, i - 1)) {
                val last = piece[piece.size - 1]
                piece[piece.size - 1] = Vertex(last.i, ux[last.i - 1], uy[last.i - 1])
                emit(piece)
                piece = arrayListOf(Vertex(last.i, ux[last.i], uy[last.i]))
            }
            piece.add(v)
            if (sharp) {
                emit(piece)
                piece = arrayListOf(Vertex(i, ux[i], uy[i]))
            }
            i++
        }
        emit(piece)
    }

    private fun corner(i: Int, tx: Double, ty: Double): Corner {
        val nx = -ty
        val ny = tx
        val q = s[i]
        val sa = if (nx * q.ax + ny * q.ay >= 0) 1.0 else -1.0
        val sb = if (nx * q.bx + ny * q.by >= 0) 1.0 else -1.0
        return Corner(sa, sb)
    }

    private fun offsetX(v: Vertex): Double {
        val q = s[v.i]
        if (chisel) {
            val c = corner(v.i, v.tx, v.ty)
            return c.sa * q.ax + c.sb * q.bx
        }
        return -v.ty * q.r
    }

    private fun offsetY(v: Vertex): Double {
        val q = s[v.i]
        if (chisel) {
            val c = corner(v.i, v.tx, v.ty)
            return c.sa * q.ay + c.sb * q.by
        }
        return v.tx * q.r
    }

    private fun folds(a: Vertex, b: Vertex, k: Int): Boolean {
        if (chisel) {
            val ca = corner(a.i, a.tx, a.ty)
            val cb = corner(b.i, b.tx, b.ty)
            if (ca.sa != cb.sa || ca.sb != cb.sb) return false
        }
        val oax = offsetX(a)
        val oay = offsetY(a)
        val obx = offsetX(b)
        val oby = offsetY(b)
        val pa = s[a.i]
        val pb = s[b.i]
        val lx = (pb.x + obx) - (pa.x + oax)
        val ly = (pb.y + oby) - (pa.y + oay)
        val rx = (pb.x - obx) - (pa.x - oax)
        val ry = (pb.y - oby) - (pa.y - oay)
        return lx * ux[k] + ly * uy[k] <= 0 || rx * ux[k] + ry * uy[k] <= 0
    }

    private fun move(x: Double, y: Double) { commands.add(PathCommand.Move(Point(x, y))) }
    private fun line(x: Double, y: Double) { commands.add(PathCommand.Line(Point(x, y))) }
    private fun quad(cx: Double, cy: Double, x: Double, y: Double) { commands.add(PathCommand.Quad(Point(cx, cy), Point(x, y))) }
    private fun cubic(c1x: Double, c1y: Double, c2x: Double, c2y: Double, x: Double, y: Double) {
        commands.add(PathCommand.Cubic(Point(c1x, c1y), Point(c2x, c2y), Point(x, y)))
    }

    private fun emit(piece: List<Vertex>) {
        if (piece.isEmpty()) return
        if (chisel) emitChisel(piece) else emitRound(piece, piece.first(), piece.last())
        commands.add(PathCommand.Close)
    }

    private fun smoothSide(px: DoubleArray, py: DoubleArray, smooth: BooleanArray, reversed: Boolean) {
        val m = px.size - 1
        if (m < 1) return
        fun ax(j: Int) = if (reversed) px[m - j] else px[j]
        fun ay(j: Int) = if (reversed) py[m - j] else py[j]
        fun isSmooth(j: Int) = if (reversed) smooth[m - j] else smooth[j]
        var atMid = false
        for (j in 1 until m) {
            val cx = ax(j)
            val cy = ay(j)
            if (isSmooth(j)) {
                if (!atMid) line((ax(j - 1) + cx) * 0.5, (ay(j - 1) + cy) * 0.5)
                quad(cx, cy, (cx + ax(j + 1)) * 0.5, (cy + ay(j + 1)) * 0.5)
                atMid = true
            } else {
                line(cx, cy)
                atMid = false
            }
        }
        line(ax(m), ay(m))
    }

    private fun emitRound(piece: List<Vertex>, first: Vertex, last: Vertex) {
        val k = InkGeometry.KAPPA
        if (piece.size == 1) {
            val q = s[first.i]
            val nx = -first.ty * q.r
            val ny = first.tx * q.r
            val tx = first.tx * q.r
            val ty = first.ty * q.r
            move(q.x + nx, q.y + ny)
            endCap(q, nx, ny, tx, ty, k)
            startCap(q, nx, ny, tx, ty, k)
            return
        }
        val n = piece.size
        val lx = DoubleArray(n)
        val ly = DoubleArray(n)
        val rx = DoubleArray(n)
        val ry = DoubleArray(n)
        val leftSmooth = BooleanArray(n)
        val rightSmooth = BooleanArray(n)
        for ((j, v) in piece.withIndex()) {
            val q = s[v.i]
            val ox = -v.ty * q.r
            val oy = v.tx * q.r
            lx[j] = q.x + ox; ly[j] = q.y + oy
            rx[j] = q.x - ox; ry[j] = q.y - oy
            var cross = 0.0
            if (j > 0 && j < n - 1) cross = ux[v.i - 1] * uy[v.i] - uy[v.i - 1] * ux[v.i]
            leftSmooth[j] = cross <= 1e-9
            rightSmooth[j] = cross >= -1e-9
        }
        move(lx[0], ly[0])
        smoothSide(lx, ly, leftSmooth, false)
        val qe = s[last.i]
        endCap(qe, -last.ty * qe.r, last.tx * qe.r, last.tx * qe.r, last.ty * qe.r, k)
        smoothSide(rx, ry, rightSmooth, true)
        val qs = s[first.i]
        startCap(qs, -first.ty * qs.r, first.tx * qs.r, first.tx * qs.r, first.ty * qs.r, k)
    }

    private fun endCap(q: InkGeometry.Sample, nx: Double, ny: Double, tx: Double, ty: Double, k: Double) {
        val ax = q.x + nx
        val ay = q.y + ny
        val bx = q.x + tx
        val by = q.y + ty
        val cx = q.x - nx
        val cy = q.y - ny
        cubic(ax + tx * k, ay + ty * k, bx + nx * k, by + ny * k, bx, by)
        cubic(bx - nx * k, by - ny * k, cx + tx * k, cy + ty * k, cx, cy)
    }

    private fun startCap(q: InkGeometry.Sample, nx: Double, ny: Double, tx: Double, ty: Double, k: Double) {
        val ax = q.x - nx
        val ay = q.y - ny
        val bx = q.x - tx
        val by = q.y - ty
        val cx = q.x + nx
        val cy = q.y + ny
        cubic(ax - tx * k, ay - ty * k, bx - nx * k, by - ny * k, bx, by)
        cubic(bx + nx * k, by + ny * k, cx - tx * k, cy - ty * k, cx, cy)
    }

    private fun emitChisel(piece: List<Vertex>) {
        val lx = ArrayList<Double>(piece.size + 4)
        val ly = ArrayList<Double>(piece.size + 4)
        val rx = ArrayList<Double>(piece.size + 4)
        val ry = ArrayList<Double>(piece.size + 4)
        var prev: Corner? = null
        var prevIndex = 0
        for (v in piece) {
            val q = s[v.i]
            val c = corner(v.i, v.tx, v.ty)
            val pc = prev
            if (pc != null && !pc.same(c)) {
                val kx = ux[prevIndex]
                val ky = uy[prevIndex]
                val cs = corner(v.i, kx, ky)
                if (cs.same(pc)) {
                    val ox = pc.sa * q.ax + pc.sb * q.bx
                    val oy = pc.sa * q.ay + pc.sb * q.by
                    lx.add(q.x + ox); ly.add(q.y + oy)
                    rx.add(q.x - ox); ry.add(q.y - oy)
                } else if (cs.same(c)) {
                    val p = s[prevIndex]
                    val ox = c.sa * p.ax + c.sb * p.bx
                    val oy = c.sa * p.ay + c.sb * p.by
                    lx.add(p.x + ox); ly.add(p.y + oy)
                    rx.add(p.x - ox); ry.add(p.y - oy)
                }
            }
            val ox = c.sa * q.ax + c.sb * q.bx
            val oy = c.sa * q.ay + c.sb * q.by
            lx.add(q.x + ox); ly.add(q.y + oy)
            rx.add(q.x - ox); ry.add(q.y - oy)
            prev = c
            prevIndex = v.i
        }
        move(lx[0], ly[0])
        for (j in 1 until lx.size) line(lx[j], ly[j])
        val last = piece[piece.size - 1]
        val first = piece[0]
        val ql = s[last.i]
        val cl = corner(last.i, last.tx, last.ty)
        val ce = capCorner(ql, cl, last.tx, last.ty)
        line(ql.x + ce.first, ql.y + ce.second)
        val m = rx.size - 1
        line(rx[m], ry[m])
        if (m >= 1) for (j in m - 1 downTo 0) line(rx[j], ry[j])
        val qf = s[first.i]
        val cf = corner(first.i, first.tx, first.ty)
        val cs = capCorner(qf, cf, -first.tx, -first.ty)
        line(qf.x + cs.first, qf.y + cs.second)
    }

    private fun capCorner(q: InkGeometry.Sample, c: Corner, dx: Double, dy: Double): Pair<Double, Double> {
        val k1x = c.sa * q.ax - c.sb * q.bx
        val k1y = c.sa * q.ay - c.sb * q.by
        val k2x = -c.sa * q.ax + c.sb * q.bx
        val k2y = -c.sa * q.ay + c.sb * q.by
        return if (k1x * dx + k1y * dy >= k2x * dx + k2y * dy) k1x to k1y else k2x to k2y
    }
}

// MARK: - Smoothing

/** Live input stabilizer for the wet stroke (LibretaCore `InkStabilizer`). */
class InkStabilizer(val tool: InkTool, strength: Double = 0.5) {
    val strength: Double = if (strength.isFinite()) InkMath.clamp(strength, 0.0, 1.0) else 0.5
    private val _points = ArrayList<StrokePoint>()
    val points: List<StrokePoint> get() = _points
    private val streamlined = ArrayList<StrokePoint>()
    private var lastRaw: StrokePoint? = null
    private val pull = pull(InkGeometry.profile(tool), this.strength)
    private val passes = InkSmoothing.passes(tool)

    companion object {
        fun pull(profile: InkToolProfile, strength: Double): Double = InkMath.clamp(profile.streamline * 2 * strength, 0.0, 0.9)
    }

    fun add(sample: StrokePoint): Int {
        if (!sample.x.isFinite() || !sample.y.isFinite()) return 0
        lastRaw = sample
        var p = sample
        val prev = streamlined.lastOrNull()
        if (prev != null) {
            val k = 1 - pull
            p = p.copy(x = prev.x + (sample.x - prev.x) * k, y = prev.y + (sample.y - prev.y) * k)
            if (p.time < prev.time) p = p.copy(time = prev.time)
        }
        streamlined.add(p)
        return refreshTail()
    }

    fun finish(): List<StrokePoint> {
        val raw = lastRaw
        val last = streamlined.lastOrNull()
        if (raw != null && last != null && hypot(raw.x - last.x, raw.y - last.y) > 0.01) {
            var r = raw
            if (r.time < last.time) r = r.copy(time = last.time)
            streamlined.add(r)
            refreshTail()
        }
        return ArrayList(_points)
    }

    private fun refreshTail(): Int {
        val n = streamlined.size
        val changed = minOf(n, passes + 1)
        val from = n - changed
        while (_points.size > from) _points.removeAt(_points.size - 1)
        for (i in from until n) _points.add(InkSmoothing.smoothed(streamlined, i, passes))
        return changed
    }
}

object InkSmoothing {
    fun passes(tool: InkTool): Int = floor(InkGeometry.profile(tool).smoothing * 4 + 0.5).toInt()

    fun smooth(points: List<StrokePoint>, tool: InkTool): List<StrokePoint> = smooth(points, passes(tool))

    fun smooth(points: List<StrokePoint>, passes: Int): List<StrokePoint> {
        val n = points.size
        if (n < 3 || passes <= 0) return points
        var cur = ArrayList(points)
        var next = ArrayList(points)
        repeat(passes) {
            for (i in 1 until n - 1) next[i] = filtered(cur[i - 1], cur[i], cur[i + 1], points[i])
            val t = cur; cur = next; next = t
            next = ArrayList(cur)
        }
        return cur
    }

    internal fun filtered(a: StrokePoint, b: StrokePoint, c: StrokePoint, keep: StrokePoint): StrokePoint {
        var pressure = keep.pressure
        if (a.pressure != null && b.pressure != null && c.pressure != null) pressure = (a.pressure + 2 * b.pressure + c.pressure) * 0.25
        return keep.copy(
            x = (a.x + 2 * b.x + c.x) * 0.25,
            y = (a.y + 2 * b.y + c.y) * 0.25,
            pressure = pressure,
            tilt = (a.tilt + 2 * b.tilt + c.tilt) * 0.25,
        )
    }

    internal fun smoothed(points: List<StrokePoint>, index: Int, passes: Int): StrokePoint {
        val n = points.size
        if (passes == 0 || index == 0 || index == n - 1 || n < 3) return points[index]
        val lo = maxOf(0, index - passes)
        val hi = minOf(n - 1, index + passes)
        var cur = ArrayList(points.subList(lo, hi + 1))
        repeat(passes) {
            val next = ArrayList(cur)
            for (j in cur.indices) {
                val g = lo + j
                if (g == 0 || g == n - 1) continue
                if (j <= 0 || j >= cur.size - 1) continue
                next[j] = filtered(cur[j - 1], cur[j], cur[j + 1], points[g])
            }
            cur = next
        }
        return cur[index - lo]
    }

    fun straightLine(points: List<StrokePoint>): List<StrokePoint> {
        if (points.size <= 1) return points
        return listOf(points.first(), points.last())
    }
}
