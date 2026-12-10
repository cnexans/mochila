package dev.libreta.core

import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.sin
import kotlin.math.sqrt

// Plain value geometry shared by every part of the core (LibretaCore `Geometry/`). Double precision, page coordinates
// in PDF points, origin top-left, y down. Equality follows Swift's `Double ==` (-0 == 0).

/** A point in page coordinates. */
class Point(@JvmField val x: Double, @JvmField val y: Double) {
    operator fun plus(b: Point) = Point(x + b.x, y + b.y)
    operator fun minus(b: Point) = Point(x - b.x, y - b.y)
    operator fun times(s: Double) = Point(x * s, y * s)
    fun distance(p: Point): Double = hypot(p.x - x, p.y - y)
    override fun equals(other: Any?) = other is Point && other.x == x && other.y == y
    override fun hashCode() = 31 * h(x) + h(y)
    override fun toString() = "($x, $y)"

    companion object {
        val zero = Point(0.0, 0.0)
    }
}

internal fun h(d: Double): Int = if (d == 0.0) 0 else d.hashCode()

class Size(@JvmField val width: Double, @JvmField val height: Double) {
    override fun equals(other: Any?) = other is Size && other.width == width && other.height == height
    override fun hashCode() = 31 * h(width) + h(height)
    override fun toString() = "${width}x$height"
}

/** An axis-aligned rectangle `{x, y, w, h}`. */
class Rect(@JvmField val x: Double, @JvmField val y: Double, @JvmField val w: Double, @JvmField val h: Double) {
    val minX get() = x
    val minY get() = y
    val maxX get() = x + w
    val maxY get() = y + h
    val center get() = Point(x + w / 2, y + h / 2)
    val isEmpty get() = w <= 0 || h <= 0

    /** The rect rebuilt from its extents until that changes nothing (stored bounds read back bit-identical). */
    val extentStable: Rect
        get() {
            var r = this
            repeat(8) {
                val n = fromExtents(r.minX, r.minY, r.maxX, r.maxY)
                if (n == r) return n
                r = n
            }
            return r
        }

    fun insetBy(d: Double) = Rect(x + d, y + d, w - 2 * d, h - 2 * d)
    fun outsetBy(d: Double) = insetBy(-d)
    fun intersects(r: Rect) = minX <= r.maxX && r.minX <= maxX && minY <= r.maxY && r.minY <= maxY
    fun contains(p: Point) = p.x >= minX && p.x <= maxX && p.y >= minY && p.y <= maxY
    fun union(r: Rect) = fromExtents(swiftMin(minX, r.minX), swiftMin(minY, r.minY), swiftMax(maxX, r.maxX), swiftMax(maxY, r.maxY))

    val json: JsonValue get() = jsonObj("x" to x.json, "y" to y.json, "w" to w.json, "h" to h.json)

    override fun equals(other: Any?) = other is Rect && other.x == x && other.y == y && other.w == w && other.h == h
    override fun hashCode() = ((h(x) * 31 + h(y)) * 31 + h(w)) * 31 + h(h)
    override fun toString() = "{x:$x, y:$y, w:$w, h:$h}"

    companion object {
        val zero = Rect(0.0, 0.0, 0.0, 0.0)

        /** Bounding box of two corners (any order). Swift `Rect(minX:minY:maxX:maxY:)`. */
        fun fromExtents(minX: Double, minY: Double, maxX: Double, maxY: Double) =
            Rect(swiftMin(minX, maxX), swiftMin(minY, maxY), abs(maxX - minX), abs(maxY - minY))

        fun bounding(points: Iterable<Point>): Rect? {
            val it = points.iterator()
            if (!it.hasNext()) return null
            val first = it.next()
            var lx = first.x
            var ly = first.y
            var hx = first.x
            var hy = first.y
            while (it.hasNext()) {
                val p = it.next()
                lx = swiftMin(lx, p.x); ly = swiftMin(ly, p.y); hx = swiftMax(hx, p.x); hy = swiftMax(hy, p.y)
            }
            return Rect(lx, ly, hx - lx, hy - ly)
        }
    }
}

/** Swift's `min(a, b)`: `b < a ? b : a` (NaN and signed zeros resolve like Swift). */
fun swiftMin(a: Double, b: Double): Double = if (b < a) b else a

/** Swift's `max(a, b)`: `b >= a ? b : a`. */
fun swiftMax(a: Double, b: Double): Double = if (b >= a) b else a

/** 2D affine transform `x' = a·x + c·y + tx`, `y' = b·x + d·y + ty`. */
class AffineTransform(
    @JvmField val a: Double, @JvmField val b: Double, @JvmField val c: Double,
    @JvmField val d: Double, @JvmField val tx: Double, @JvmField val ty: Double,
) {
    /** `this` followed by `t`. */
    fun concatenating(t: AffineTransform) = AffineTransform(
        a * t.a + b * t.c, a * t.b + b * t.d,
        c * t.a + d * t.c, c * t.b + d * t.d,
        tx * t.a + ty * t.c + t.tx, tx * t.b + ty * t.d + t.ty,
    )

    fun apply(p: Point) = Point(a * p.x + c * p.y + tx, b * p.x + d * p.y + ty)

    /** sqrt(|det|). */
    val scaleFactor: Double get() = sqrt(abs(a * d - b * c))

    override fun equals(other: Any?) = other is AffineTransform && other.a == a && other.b == b && other.c == c &&
        other.d == d && other.tx == tx && other.ty == ty
    override fun hashCode() = listOf(a, b, c, d, tx, ty).fold(0) { acc, v -> acc * 31 + h(v) }
    override fun toString() = "[$a $b $c $d $tx $ty]"

    companion object {
        val identity = AffineTransform(1.0, 0.0, 0.0, 1.0, 0.0, 0.0)
        fun translation(dx: Double, dy: Double) = AffineTransform(1.0, 0.0, 0.0, 1.0, dx, dy)
        fun scale(sx: Double, sy: Double) = AffineTransform(sx, 0.0, 0.0, sy, 0.0, 0.0)

        /** Rotation by `radians` (positive = clockwise on screen). */
        fun rotation(radians: Double): AffineTransform {
            val cs = cos(radians)
            val sn = sin(radians)
            return AffineTransform(cs, sn, -sn, cs, 0.0, 0.0)
        }
    }
}

/** sRGB color with straight alpha, `#RRGGBBAA`. Components 0…255. */
data class RGBAColor(val r: Int, val g: Int, val b: Int, val a: Int = 255) {
    /** `#RRGGBBAA` uppercase. */
    val hex: String get() = "#%02X%02X%02X%02X".format(r, g, b, a)
    val hexRGB: String get() = "#%02X%02X%02X".format(r, g, b)
    override fun toString() = hex

    /** ARGB int for Android `Color`. */
    val argb: Int get() = (a shl 24) or (r shl 16) or (g shl 8) or b

    companion object {
        val black = RGBAColor(0, 0, 0)
        val white = RGBAColor(255, 255, 255)
        val clear = RGBAColor(0, 0, 0, 0)

        /** Parses `#RRGGBB` / `#RRGGBBAA` (either case); null when malformed. */
        fun parse(hex: String): RGBAColor? {
            val u = hex.toByteArray(Charsets.UTF_8)
            if (u.isEmpty() || u[0] != '#'.code.toByte() || (u.size != 7 && u.size != 9)) return null
            fun nib(c: Byte): Int? = when (val v = c.toInt() and 0xFF) {
                in 0x30..0x39 -> v - 0x30
                in 0x41..0x46 -> v - 0x41 + 10
                in 0x61..0x66 -> v - 0x61 + 10
                else -> null
            }
            fun byte(i: Int): Int? {
                val hi = nib(u[i]) ?: return null
                val lo = nib(u[i + 1]) ?: return null
                return hi shl 4 or lo
            }
            val r = byte(1) ?: return null
            val g = byte(3) ?: return null
            val b = byte(5) ?: return null
            val a = if (u.size == 9) byte(7) ?: return null else 255
            return RGBAColor(r, g, b, a)
        }

        fun isValid(hex: String) = parse(hex) != null
    }
}

/** One command of a vector path. */
sealed class PathCommand {
    data class Move(val p: Point) : PathCommand()
    data class Line(val p: Point) : PathCommand()
    data class Quad(val control: Point, val to: Point) : PathCommand()
    data class Cubic(val control1: Point, val control2: Point, val to: Point) : PathCommand()
    object Close : PathCommand() {
        override fun toString() = "Close"
    }
}

enum class FillRule(val raw: String) { NON_ZERO("nonzero"), EVEN_ODD("evenodd") }

data class VectorPath(val commands: List<PathCommand> = emptyList(), val fillRule: FillRule = FillRule.NON_ZERO) {
    val isEmpty get() = commands.isEmpty()

    val controlBounds: Rect?
        get() = Rect.bounding(commands.flatMap { c ->
            when (c) {
                is PathCommand.Move -> listOf(c.p)
                is PathCommand.Line -> listOf(c.p)
                is PathCommand.Quad -> listOf(c.control, c.to)
                is PathCommand.Cubic -> listOf(c.control1, c.control2, c.to)
                PathCommand.Close -> emptyList()
            }
        })

    companion object {
        fun polygon(points: List<Point>, fillRule: FillRule = FillRule.NON_ZERO): VectorPath {
            if (points.isEmpty()) return VectorPath(fillRule = fillRule)
            val cmds = ArrayList<PathCommand>(points.size + 1)
            cmds.add(PathCommand.Move(points[0]))
            for (i in 1 until points.size) cmds.add(PathCommand.Line(points[i]))
            cmds.add(PathCommand.Close)
            return VectorPath(cmds, fillRule)
        }
    }
}

enum class BlendMode(val raw: String) { NORMAL("normal"), MULTIPLY("multiply") }

/** Procedural texture modulating a fill's alpha (pencil grain). `seed` is an unsigned 64-bit value. */
/** Procedural grain (LibretaCore `GrainTexture`); `pressure` = the pencil's local pressure, applied by `grainAlpha`. */
data class GrainTexture(val seed: Long, val scale: Double, val strength: Double, val pressure: GrainPressure? = null)

/** A factor (and optional shade) along a stroke's centerline looked up at a page point (LibretaCore `GrainPressure`; same rules). */
class GrainPressure(
    val xs: DoubleArray,
    val ys: DoubleArray,
    val factors: DoubleArray,
    reach: Double,
    /** Pencil shade per sample, or null when the grain strength is uniform. */
    val shades: DoubleArray? = null,
) {
    val reach: Double = if (reach.isFinite()) swiftMax(reach, 0.0) else 0.0
    private val minX: Double
    private val minY: Double
    private val cell: Double
    private val cols: Int
    private val rows: Int
    private val buckets: Array<IntArray>

    init {
        val r = this.reach
        var lx = Double.POSITIVE_INFINITY
        var ly = Double.POSITIVE_INFINITY
        var hx = Double.NEGATIVE_INFINITY
        var hy = Double.NEGATIVE_INFINITY
        for (i in xs.indices) { lx = swiftMin(lx, xs[i]); ly = swiftMin(ly, ys[i]); hx = swiftMax(hx, xs[i]); hy = swiftMax(hy, ys[i]) }
        if (xs.isEmpty() || !lx.isFinite() || !ly.isFinite() || !hx.isFinite() || !hy.isFinite()) {
            minX = 0.0; minY = 0.0; cell = 1.0; cols = 0; rows = 0; buckets = emptyArray()
        } else {
            minX = lx - r
            minY = ly - r
            val w = hx - lx + 2 * r
            val h = hy - ly + 2 * r
            var c = swiftMax(4.0, 2 * r)
            while (Math.floor(w / c) + 1 > 256 || Math.floor(h / c) + 1 > 256) c *= 2
            cell = c
            cols = Math.floor(w / c).toInt() + 1
            rows = Math.floor(h / c).toInt() + 1
            val lists = Array(cols * rows) { ArrayList<Int>() }
            val segments = maxOf(xs.size - 1, 1)
            for (s in 0 until segments) {
                val e = minOf(s + 1, xs.size - 1)
                val c0 = Math.floor((swiftMin(xs[s], xs[e]) - r - minX) / c).toInt()
                val c1 = Math.floor((swiftMax(xs[s], xs[e]) + r - minX) / c).toInt()
                val r0 = Math.floor((swiftMin(ys[s], ys[e]) - r - minY) / c).toInt()
                val r1 = Math.floor((swiftMax(ys[s], ys[e]) + r - minY) / c).toInt()
                for (row in maxOf(0, r0)..minOf(rows - 1, r1)) {
                    for (col in maxOf(0, c0)..minOf(cols - 1, c1)) lists[row * cols + col].add(s)
                }
            }
            buckets = Array(lists.size) { lists[it].toIntArray() }
        }
    }

    fun factor(x: Double, y: Double): Double = sample(x, y).first

    /** The factor and, with [shades], the shade at a page point (shade null where no segment is near). */
    fun sample(x: Double, y: Double): Pair<Double, Double?> {
        if (cols <= 0 || !x.isFinite() || !y.isFinite()) return 1.0 to null
        val col = Math.floor((x - minX) / cell)
        val row = Math.floor((y - minY) / cell)
        if (col < 0 || row < 0 || col >= cols.toDouble() || row >= rows.toDouble()) return 1.0 to null
        var best = Double.POSITIVE_INFINITY
        var value = 1.0
        var shade: Double? = null
        val sh = shades
        for (s in buckets[row.toInt() * cols + col.toInt()]) {
            val e = minOf(s + 1, xs.size - 1)
            val ax = xs[s]
            val ay = ys[s]
            val dx = xs[e] - ax
            val dy = ys[e] - ay
            val l2 = dx * dx + dy * dy
            var t = 0.0
            if (l2 > 0) t = InkMath.clamp(((x - ax) * dx + (y - ay) * dy) / l2, 0.0, 1.0)
            val px = ax + dx * t - x
            val py = ay + dy * t - y
            val d = px * px + py * py
            if (d < best) {
                best = d
                value = factors[s] + (factors[e] - factors[s]) * t
                if (sh != null) shade = sh[s] + (sh[e] - sh[s]) * t
            }
        }
        return value to shade
    }

    override fun equals(other: Any?): Boolean = other === this || (
        other is GrainPressure && other.xs.contentEquals(xs) && other.ys.contentEquals(ys) &&
            other.factors.contentEquals(factors) && other.reach == reach &&
            (other.shades?.contentEquals(shades ?: DoubleArray(0)) ?: (shades == null))
        )

    override fun hashCode(): Int = (xs.size * 31 + (xs.firstOrNull()?.hashCode() ?: 0)) * 31 + (factors.firstOrNull()?.hashCode() ?: 0)
}

data class Paint(
    val color: RGBAColor,
    val opacity: Double = 1.0,
    val blend: BlendMode = BlendMode.NORMAL,
    val grain: GrainTexture? = null,
)

data class LineStyle(val color: RGBAColor, val width: Double, val dash: List<Double> = emptyList())
