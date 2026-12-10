package dev.libreta.core

import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.sin
import kotlin.math.sqrt

// Eraser, lasso and shape fitting (docs/SPEC.md "Ink"): ports of LibretaCore's Eraser.swift, Lasso.swift and
// ShapeFitting.swift, same rules and order of operations (conformance/ink: `eraser.*`, `lasso.*`, `shape.*`).

enum class EraserMode(override val raw: String, val displayName: String) : RawEnum {
    STROKE("stroke", "Trazo"), PRECISE("precise", "Preciso"), HIGHLIGHTER_ONLY("highlighter-only", "Solo resaltador");

    companion object {
        fun of(raw: String) = entries.firstOrNull { it.raw == raw }
    }
}

enum class EraserSize(override val raw: String, val radius: Double, val displayName: String) : RawEnum {
    S("s", 3.0, "Pequeña"), M("m", 8.0, "Mediana"), L("l", 18.0, "Grande");

    companion object {
        fun of(raw: String) = entries.firstOrNull { it.raw == raw }
    }
}

data class EraseSplit(val id: String, val pieces: List<ElementContent>)

data class EraseResult(
    val removedIds: List<String> = emptyList(),
    val pieces: List<ElementContent> = emptyList(),
    val splits: List<EraseSplit> = emptyList(),
) {
    val isEmpty: Boolean get() = removedIds.isEmpty() && pieces.isEmpty()
}

object Eraser {
    const val MIN_PIECE_LENGTH = 1.0

    fun erase(path: List<Point>, radius: Double, mode: EraserMode, elements: List<Element>): EraseResult =
        erase(path, radius, mode, elements, cull = true)

    /** `cull = false` tests every stroke segment against every path segment (the reference the culling matches). */
    internal fun erase(path: List<Point>, radius: Double, mode: EraserMode, elements: List<Element>, cull: Boolean): EraseResult {
        val cleanPath = path.filter { it.x.isFinite() && it.y.isFinite() }
        if (cleanPath.isEmpty() || !radius.isFinite() || radius < 0) return EraseResult()
        val pathBounds = Rect.bounding(cleanPath) ?: return EraseResult()
        val removed = ArrayList<String>()
        val pieces = ArrayList<ElementContent>()
        val splits = ArrayList<EraseSplit>()
        val segments = PathSegments(cleanPath)
        for (e in elements) {
            val c = e.content as? ElementContent.Stroke ?: continue
            val style = c.style
            if (mode == EraserMode.HIGHLIGHTER_ONLY && style.tool != InkTool.HIGHLIGHTER) continue
            if (!e.bounds.intersects(pathBounds.outsetBy(radius))) continue
            // Only the path segments near the stroke can touch it (Swift `Eraser.erase`, review round 5).
            val near = if (cull) segments.near(e.bounds.minX, e.bounds.minY, e.bounds.maxX, e.bounds.maxY, radius + 1, null) else segments.all
            if (cleanPath.size > 1 && near.isEmpty()) continue
            val sub = PathSegments.Subset(segments, near, cull)
            val points = e.strokePoints()
            when (mode) {
                EraserMode.STROKE, EraserMode.HIGHLIGHTER_ONLY ->
                    if (touches(points, style, sub, radius)) removed.add(e.id)
                EraserMode.PRECISE -> {
                    // Pieces of a pressure-less tapered stroke keep its taper as pressure.
                    val cut = cut(InkGeometry.taperedPressures(points, style), style, sub, radius) ?: continue
                    // The pieces keep the stroke's grain (they are new elements with ids of their own).
                    val plain = style.copy(
                        shape = null,
                        grain = if (style.tool == InkTool.PENCIL && style.grain == null) InkGeometry.seed(e.id) else style.grain,
                    )
                    val contents = cut.map { ElementContent.stroke(plain, it) }
                    removed.add(e.id)
                    pieces.addAll(contents)
                    splits.add(EraseSplit(e.id, contents))
                }
            }
        }
        return EraseResult(removed, pieces, splits)
    }

    fun apply(result: EraseResult, log: OperationLog, pageId: String): OperationRecord? {
        if (result.isEmpty) return null
        if (result.splits.isEmpty()) return log.perform(OperationKind.REMOVE) { log.store.removeElements(result.removedIds) }.record
        return log.perform(OperationKind.ERASE) {
            for (split in result.splits) log.store.replaceElements(listOf(split.id), split.pieces, pageId)
        }.record
    }

    fun split(points: List<StrokePoint>, style: StrokeStyle, path: List<Point>, radius: Double): List<List<StrokePoint>> {
        val cleanPath = path.filter { it.x.isFinite() && it.y.isFinite() }
        if (cleanPath.isEmpty() || !radius.isFinite() || radius < 0) return listOf(points)
        val segments = PathSegments(cleanPath)
        return cut(InkGeometry.taperedPressures(points, style), style, PathSegments.Subset(segments, segments.all, true), radius)
            ?: listOf(points)
    }

    /**
     * The eraser polyline with each segment's bounding box and a uniform grid over them (Swift
     * `Eraser.PathSegments`): a stroke segment is tested only against the path segments whose box comes within its
     * reach (+ 1 pt). Exact; candidates in path order.
     */
    internal class PathSegments(val path: List<Point>) {
        private val n = maxOf(path.size - 1, 0)
        private val minX = DoubleArray(n)
        private val minY = DoubleArray(n)
        private val maxX = DoubleArray(n)
        private val maxY = DoubleArray(n)
        private val cell: Double
        private val originX: Double
        private val originY: Double
        private val columns: Int
        private val rows: Int
        private val grid: Array<IntArray>
        private val wide = ArrayList<Int>()

        init {
            var lx = Double.POSITIVE_INFINITY
            var ly = Double.POSITIVE_INFINITY
            var hx = Double.NEGATIVE_INFINITY
            var hy = Double.NEGATIVE_INFINITY
            for (j in 0 until n) {
                val p = path[j]
                val q = path[j + 1]
                minX[j] = swiftMin(p.x, q.x); minY[j] = swiftMin(p.y, q.y); maxX[j] = swiftMax(p.x, q.x); maxY[j] = swiftMax(p.y, q.y)
                lx = swiftMin(lx, minX[j]); ly = swiftMin(ly, minY[j]); hx = swiftMax(hx, maxX[j]); hy = swiftMax(hy, maxY[j])
            }
            var size = CELL_SIZE
            if (n > 0) {
                while (((hx - lx) / size + 1) * ((hy - ly) / size + 1) > MAX_CELLS.toDouble()) size *= 2
            }
            cell = size
            originX = if (n > 0) lx else 0.0
            originY = if (n > 0) ly else 0.0
            columns = if (n > 0) ((hx - lx) / size).toInt() + 1 else 0
            rows = if (n > 0) ((hy - ly) / size).toInt() + 1 else 0
            val lists = Array(columns * rows) { ArrayList<Int>() }
            for (i in 0 until n) {
                val c0 = ((minX[i] - originX) / size).toInt()
                val c1 = ((maxX[i] - originX) / size).toInt()
                val r0 = ((minY[i] - originY) / size).toInt()
                val r1 = ((maxY[i] - originY) / size).toInt()
                if ((c1 - c0 + 1) * (r1 - r0 + 1) > MAX_CELLS_PER_SEGMENT) { wide.add(i + 1); continue }
                for (r in r0..r1) for (col in c0..c1) lists[r * columns + col].add(i + 1)
            }
            grid = Array(lists.size) { lists[it].toIntArray() }
        }

        val all: List<Int> get() = if (path.size > 1) (1 until path.size).toList() else emptyList()

        /** Segment indices j (ascending) whose box comes within `margin` of the box. */
        fun near(x0: Double, y0: Double, x1: Double, y1: Double, margin: Double, among: List<Int>?): List<Int> {
            val lx = x0 - margin
            val ly = y0 - margin
            val hx = x1 + margin
            val hy = y1 + margin
            fun hit(j: Int): Boolean {
                val i = j - 1
                return !(minX[i] > hx || maxX[i] < lx || minY[i] > hy || maxY[i] < ly)
            }
            if (among != null) return among.filter(::hit)
            if (path.size <= 1) return emptyList()
            if (!lx.isFinite() || !ly.isFinite() || !hx.isFinite() || !hy.isFinite()) return (1 until path.size).filter(::hit)
            val c0 = maxOf(0, floor((lx - originX) / cell).toInt())
            val c1 = minOf(columns - 1, floor((hx - originX) / cell).toInt())
            val r0 = maxOf(0, floor((ly - originY) / cell).toInt())
            val r1 = minOf(rows - 1, floor((hy - originY) / cell).toInt())
            val found = java.util.TreeSet<Int>()
            if (c0 <= c1 && r0 <= r1) {
                for (r in r0..r1) for (col in c0..c1) for (j in grid[r * columns + col]) found.add(j)
            }
            found.addAll(wide)
            return found.filter(::hit)
        }

        /** Some segments of the path (all of it when the path is one point). */
        class Subset(val segments: PathSegments, val indices: List<Int>, val cull: Boolean) {
            val path: List<Point> get() = segments.path

            fun near(a: Point, b: Point, rho: Double): Subset {
                if (!cull) return this
                return Subset(
                    segments,
                    segments.near(swiftMin(a.x, b.x), swiftMin(a.y, b.y), swiftMax(a.x, b.x), swiftMax(a.y, b.y), rho + 1, indices),
                    true,
                )
            }
        }

        companion object {
            const val CELL_SIZE = 32.0
            const val MAX_CELLS = 65_536
            const val MAX_CELLS_PER_SEGMENT = 64
        }
    }

    internal fun touches(points: List<StrokePoint>, style: StrokeStyle, path: PathSegments.Subset, radius: Double): Boolean {
        val first = points.firstOrNull() ?: return false
        if (points.size == 1) {
            val r = radius + InkGeometry.reach(first, style)
            return distanceSquared(path.near(first.point, first.point, r), first.point, first.point) <= r * r
        }
        var prevReach = InkGeometry.reach(first, style)
        for (i in 1 until points.size) {
            val rb = InkGeometry.reach(points[i], style)
            val r = radius + swiftMax(prevReach, rb)
            prevReach = rb
            val a = points[i - 1].point
            val b = points[i].point
            if (distanceSquared(path.near(a, b, r), a, b) <= r * r) return true
        }
        return false
    }

    internal fun distanceSquared(sub: PathSegments.Subset, a: Point, b: Point): Double {
        val path = sub.path
        if (path.size == 1) return InkMath.segmentDistanceSquared(path[0].x, path[0].y, a.x, a.y, b.x, b.y)
        var best = Double.POSITIVE_INFINITY
        for (j in sub.indices) {
            val d = InkMath.segmentSegmentDistanceSquared(a, b, path[j - 1], path[j])
            if (d < best) best = d
            if (best == 0.0) break
        }
        return best
    }

    internal fun extent(p: StrokePoint, style: StrokeStyle, ux: Double, uy: Double): Double {
        if (style.tool == InkTool.HIGHLIGHTER) {
            val a = InkGeometry.chiselAxes(p, style.width)
            return abs(ux * a.ax + uy * a.ay) + abs(ux * a.bx + uy * a.by)
        }
        return InkGeometry.reach(p, style)
    }

    internal fun cut(points: List<StrokePoint>, style: StrokeStyle, path: PathSegments.Subset, radius: Double): List<List<StrokePoint>>? {
        val first = points.firstOrNull() ?: return null
        if (points.size == 1) {
            val r = radius + InkGeometry.reach(first, style)
            return if (distanceSquared(path.near(first.point, first.point, r), first.point, first.point) < r * r) emptyList() else null
        }
        val pieces = ArrayList<List<StrokePoint>>()
        var current = ArrayList<StrokePoint>()
        var touched = false
        fun close() {
            if (current.size >= 2 && InkMath.length(current) >= MIN_PIECE_LENGTH) pieces.add(current)
            current = ArrayList()
        }
        for (k in 1 until points.size) {
            val a = points[k - 1]
            val b = points[k]
            val dx = b.x - a.x
            val dy = b.y - a.y
            val len = hypot(dx, dy)
            var ux = 1.0
            var uy = 0.0
            if (len > 0) { ux = dx / len; uy = dy / len }
            val ext = swiftMax(extent(a, style, ux, uy), extent(b, style, ux, uy))
            val rho = radius + ext
            val erased = erasedIntervals(a.point, b.point, path.near(a.point, b.point, rho), rho)
            if (erased.isNotEmpty()) touched = true
            var t = 0.0
            val kept = ArrayList<DoubleArray>()
            for (iv in erased) {
                if (iv[0] > t) kept.add(doubleArrayOf(t, iv[0]))
                if (iv[1] > t) t = iv[1]
            }
            if (t < 1) kept.add(doubleArrayOf(t, 1.0))
            if (kept.isEmpty()) { close(); continue }
            for (iv in kept) {
                val s = iv[0]
                val e = iv[1]
                if (s > 0) close()
                if (current.isEmpty()) current.add(if (s == 0.0) a else InkMath.interpolate(a, b, s))
                current.add(if (e == 1.0) b else InkMath.interpolate(a, b, e))
                if (e < 1) close()
            }
        }
        close()
        return if (touched) pieces else null
    }

    internal fun erasedIntervals(a: Point, b: Point, sub: PathSegments.Subset, rho: Double): List<DoubleArray> {
        val path = sub.path
        val intervals = ArrayList<DoubleArray>()
        val dx = b.x - a.x
        val dy = b.y - a.y
        val qa = dx * dx + dy * dy
        fun add(lo: Double, hi: Double) {
            val l = swiftMax(lo, 0.0)
            val h = swiftMin(hi, 1.0)
            if (l < h) intervals.add(doubleArrayOf(l, h))
        }
        if (qa == 0.0) {
            if (distanceSquared(sub, a, a) < rho * rho) return listOf(doubleArrayOf(0.0, 1.0))
            return emptyList()
        }
        val rho2 = rho * rho
        fun disc(c: Point): DoubleArray? {
            val fx = a.x - c.x
            val fy = a.y - c.y
            val bq = 2 * (dx * fx + dy * fy)
            val cq = fx * fx + fy * fy - rho2
            val d = bq * bq - 4 * qa * cq
            if (!(d > 0)) return null
            val sq = sqrt(d)
            return doubleArrayOf((-bq - sq) / (2 * qa), (-bq + sq) / (2 * qa))
        }
        if (path.size == 1) {
            disc(path[0])?.let { add(it[0], it[1]) }
        } else {
            for (j in sub.indices) {
                val c0 = path[j - 1]
                val c1 = path[j]
                var lo = Double.POSITIVE_INFINITY
                var hi = Double.NEGATIVE_INFINITY
                disc(c0)?.let { lo = swiftMin(lo, it[0]); hi = swiftMax(hi, it[1]) }
                disc(c1)?.let { lo = swiftMin(lo, it[0]); hi = swiftMax(hi, it[1]) }
                val ex = c1.x - c0.x
                val ey = c1.y - c0.y
                val el2 = ex * ex + ey * ey
                if (el2 > 0) {
                    val el = sqrt(el2)
                    var tLo = Double.NEGATIVE_INFINITY
                    var tHi = Double.POSITIVE_INFINITY
                    var empty = false
                    fun constrain(m: Double, q: Double, clo: Double, chi: Double) {
                        if (m == 0.0) {
                            if (q < clo || q > chi) empty = true
                            return
                        }
                        var t1 = (clo - q) / m
                        var t2 = (chi - q) / m
                        if (t1 > t2) { val t = t1; t1 = t2; t2 = t }
                        tLo = swiftMax(tLo, t1); tHi = swiftMin(tHi, t2)
                    }
                    val ax = a.x - c0.x
                    val ay = a.y - c0.y
                    constrain(dx * ex + dy * ey, ax * ex + ay * ey, 0.0, el2)
                    constrain(ex * dy - ey * dx, ex * ay - ey * ax, -rho * el, rho * el)
                    if (!empty && tLo < tHi) { lo = swiftMin(lo, tLo); hi = swiftMax(hi, tHi) }
                }
                if (lo < hi) add(lo, hi)
            }
        }
        if (intervals.isEmpty()) return emptyList()
        intervals.sortWith { x, y -> if (x[0] < y[0] || (x[0] == y[0] && x[1] < y[1])) -1 else if (y[0] < x[0] || (y[0] == x[0] && y[1] < x[1])) 1 else 0 }
        val merged = arrayListOf(intervals[0].copyOf())
        for (iv in intervals.drop(1)) {
            val last = merged[merged.size - 1]
            if (iv[0] <= last[1]) {
                if (iv[1] > last[1]) last[1] = iv[1]
            } else {
                merged.add(iv.copyOf())
            }
        }
        return merged
    }
}

/** Element types the lasso picks. */
data class LassoFilter(val rawValue: Int) {
    fun contains(o: LassoFilter) = (rawValue and o.rawValue) == o.rawValue
    operator fun plus(o: LassoFilter) = LassoFilter(rawValue or o.rawValue)

    fun admits(element: Element): Boolean = when (val c = element.content) {
        is ElementContent.Stroke -> contains(if (c.style.tool == InkTool.HIGHLIGHTER) HIGHLIGHTER else STROKES)
        is ElementContent.Text -> contains(TEXT)
        is ElementContent.Image -> contains(IMAGES)
    }

    val names: List<String>
        get() {
            val out = ArrayList<String>()
            if (contains(STROKES)) out.add("strokes")
            if (contains(HIGHLIGHTER)) out.add("highlighter")
            if (contains(TEXT)) out.add("text")
            if (contains(IMAGES)) out.add("images")
            return out
        }

    companion object {
        val STROKES = LassoFilter(1)
        val HIGHLIGHTER = LassoFilter(2)
        val TEXT = LassoFilter(4)
        val IMAGES = LassoFilter(8)
        val ALL = LassoFilter(15)

        fun of(names: List<String>): LassoFilter {
            var f = 0
            for (n in names) {
                when (n) {
                    "strokes" -> f = f or 1
                    "highlighter" -> f = f or 2
                    "text" -> f = f or 4
                    "images" -> f = f or 8
                }
            }
            return LassoFilter(f)
        }
    }
}

object Lasso {
    const val PASTEBOARD_TYPE = "dev.libreta.elements"
    const val MAX_PASTEBOARD_ELEMENTS = 100_000
    const val MAX_PASTEBOARD_BYTES = 512 * 1024 * 1024

    fun select(polygon: List<Point>, elements: List<Element>, filter: LassoFilter = LassoFilter.ALL): List<String> {
        val poly = polygon.filter { it.x.isFinite() && it.y.isFinite() }
        if (poly.size < 3) return emptyList()
        val polyBounds = Rect.bounding(poly) ?: return emptyList()
        val prepared = Prepared(poly)
        val out = ArrayList<String>()
        for (e in elements) {
            if (!filter.admits(e)) continue
            if (!e.bounds.intersects(polyBounds)) continue
            when (val c = e.content) {
                is ElementContent.Stroke -> if (strokeSelected(e.strokePoints(), c.style, prepared)) out.add(e.id)
                is ElementContent.Text -> if (frameSelected(corners(c.data.frame, 0.0), poly)) out.add(e.id)
                is ElementContent.Image -> if (frameSelected(corners(c.data.frame, c.data.rotation), poly)) out.add(e.id)
            }
        }
        return out
    }

    fun rectangle(a: Point, b: Point): List<Point> {
        val r = Rect.fromExtents(a.x, a.y, b.x, b.y)
        return listOf(Point(r.minX, r.minY), Point(r.maxX, r.minY), Point(r.maxX, r.maxY), Point(r.minX, r.maxY))
    }

    fun selectAll(elements: List<Element>, filter: LassoFilter = LassoFilter.ALL): List<String> =
        elements.filter { filter.admits(it) }.map { it.id }

    fun tapTarget(
        point: Point, elements: List<Element>, tolerance: Double = 0.0, includeStrokes: Boolean = false,
        filter: LassoFilter = LassoFilter.ALL,
    ): String? {
        for (e in elements.asReversed()) {
            if (!filter.admits(e)) continue
            if (e.content is ElementContent.Stroke && !includeStrokes) continue
            if (InkGeometry.hitTest(e, point, tolerance)) return e.id
        }
        return null
    }

    /**
     * The lasso polygon prepared once per selection (Swift `Lasso.Prepared`): its edges' boxes, and the edges grouped in
     * horizontal bands so the even-odd test of a sample visits only the edges whose vertical extent can span it. Exact:
     * [contains] answers as [InkMath.pointInPolygon] (same edges toggle, same arithmetic), and a stroke's edge test skips
     * only edges whose box misses the stroke's box grown by its largest reach. Review round 6: a lasso over 2000 strokes
     * tested every sample against all 200 edges.
     */
    internal class Prepared(val points: List<Point>) {
        private val edgeBounds: List<Rect> = points.indices.map { j ->
            val a = points[j]
            val b = points[(j + 1) % points.size]
            Rect.fromExtents(a.x, a.y, b.x, b.y)
        }
        private val y0: Double
        private val y1: Double
        private val bandHeight: Double
        /** Band b holds the edges i (from vertex i to the previous one, `pointInPolygon`'s order) overlapping it. */
        private val bands: Array<IntArray>

        init {
            val n = points.size
            var lo = Double.POSITIVE_INFINITY
            var hi = Double.NEGATIVE_INFINITY
            for (p in points) {
                lo = swiftMin(lo, p.y)
                hi = swiftMax(hi, p.y)
            }
            y0 = lo
            y1 = hi
            val count = maxOf(1, minOf(256, n / 2))
            val h = (hi - lo) / count
            if (n == 0 || !(h > 0) || !h.isFinite()) {
                bandHeight = 0.0
                bands = emptyArray()
            } else {
                bandHeight = h
                val lists = Array(count) { ArrayList<Int>() }
                for (i in 0 until n) {
                    val a = points[i]
                    val b = points[(i + n - 1) % n]
                    val first = band(swiftMin(a.y, b.y), lo, h, count) ?: 0
                    val last = band(swiftMax(a.y, b.y), lo, h, count) ?: (count - 1)
                    for (k in first..maxOf(first, last)) lists[k].add(i)
                }
                bands = Array(count) { lists[it].toIntArray() }
            }
        }

        /** `InkMath.pointInPolygon(px, py, points)`, visiting only the edges of py's band. */
        fun contains(px: Double, py: Double): Boolean {
            if (bands.isEmpty()) return InkMath.pointInPolygon(px, py, points)
            // Outside [y0, y1) no edge has one end above py and the other not.
            if (!(py >= y0 && py < y1)) return false
            val k = band(py, y0, bandHeight, bands.size) ?: return InkMath.pointInPolygon(px, py, points)
            val n = points.size
            var inside = false
            for (i in bands[k]) {
                val a = points[i]
                val b = points[(i + n - 1) % n]
                if ((a.y > py) != (b.y > py)) {
                    val xCross = (b.x - a.x) * (py - a.y) / (b.y - a.y) + a.x
                    if (px < xCross) inside = !inside
                }
            }
            return inside
        }

        /** Indices of the edges whose box meets [box] (ascending). */
        fun edgesMeeting(box: Rect): IntArray {
            val out = ArrayList<Int>()
            for (j in points.indices) if (edgeBounds[j].intersects(box)) out.add(j)
            return out.toIntArray()
        }

        /** True when the segment a–b comes within [r] of one of the lasso edges [candidates] (all edges when null). */
        fun touchesEdge(a: Point, b: Point, r: Double, candidates: IntArray? = null): Boolean {
            val sb = Rect.fromExtents(a.x, a.y, b.x, b.y).outsetBy(r)
            val r2 = r * r
            val js = candidates ?: IntArray(points.size) { it }
            for (j in js) {
                if (!edgeBounds[j].intersects(sb)) continue
                if (InkMath.segmentSegmentDistanceSquared(a, b, points[j], points[(j + 1) % points.size]) <= r2) return true
            }
            return false
        }

        private companion object {
            /** Band of a y (clamped to the bands), null when it cannot be computed (non-finite). */
            fun band(y: Double, y0: Double, h: Double, count: Int): Int? {
                val f = floor((y - y0) / h)
                if (!f.isFinite()) return null
                return swiftMax(0.0, swiftMin((count - 1).toDouble(), f)).toInt()
            }
        }
    }

    internal fun strokeSelected(pts: List<StrokePoint>, style: StrokeStyle, polygon: Prepared): Boolean {
        if (pts.isEmpty()) return false
        var inside = 0
        for (p in pts) if (polygon.contains(p.x, p.y)) inside++
        if (inside * 2 >= pts.size) return true
        // Ink crossing the lasso edge: only edges near the stroke (its samples' box grown by the largest reach).
        val reaches = DoubleArray(pts.size) { InkGeometry.reach(pts[it], style) }
        var minX = pts[0].x
        var minY = pts[0].y
        var maxX = pts[0].x
        var maxY = pts[0].y
        var maxReach = reaches[0]
        for (i in pts.indices) {
            val p = pts[i]
            minX = swiftMin(minX, p.x); maxX = swiftMax(maxX, p.x)
            minY = swiftMin(minY, p.y); maxY = swiftMax(maxY, p.y)
            maxReach = swiftMax(maxReach, reaches[i])
        }
        // The margin past the reach absorbs the rounding of the boxes' x + w (extra edges are tested exactly anyway).
        val near = polygon.edgesMeeting(Rect.fromExtents(minX, minY, maxX, maxY).outsetBy(maxReach * 1.01 + 1e-3))
        if (near.isEmpty()) return false
        if (pts.size == 1) return polygon.touchesEdge(pts[0].point, pts[0].point, reaches[0], near)
        for (i in 1 until pts.size) {
            if (polygon.touchesEdge(pts[i - 1].point, pts[i].point, swiftMax(reaches[i - 1], reaches[i]), near)) return true
        }
        return false
    }

    internal fun corners(frame: Rect, rotation: Double): List<Point> {
        val pts = listOf(Point(frame.minX, frame.minY), Point(frame.maxX, frame.minY), Point(frame.maxX, frame.maxY), Point(frame.minX, frame.maxY))
        if (!rotation.isFinite() || rotation % 360.0 == 0.0) return pts
        val c = frame.center
        val rad = rotation * Math.PI / 180
        val cs = cos(rad)
        val sn = sin(rad)
        return pts.map { p ->
            val dx = p.x - c.x
            val dy = p.y - c.y
            Point(c.x + cs * dx - sn * dy, c.y + sn * dx + cs * dy)
        }
    }

    internal fun frameSelected(corners: List<Point>, polygon: List<Point>): Boolean {
        val cx = (corners[0].x + corners[2].x) / 2
        val cy = (corners[0].y + corners[2].y) / 2
        if (InkMath.pointInPolygon(cx, cy, polygon)) return true
        val area = abs(InkMath.signedArea(corners))
        if (!(area > 0)) return false
        val clipped = InkMath.clip(polygon, corners)
        return abs(InkMath.signedArea(clipped)) * 2 >= area
    }

    fun selectionBounds(elements: List<Element>): Rect? =
        elements.map { it.bounds }.fold(null as Rect?) { acc, r -> acc?.union(r) ?: r }

    fun rotationDegrees(t: AffineTransform): Double = atan2(t.b, t.a) * 180 / Math.PI

    fun axisScales(t: AffineTransform): Pair<Double, Double> {
        val sx = hypot(t.a, t.b)
        val det = abs(t.a * t.d - t.b * t.c)
        return sx to (if (sx > 0) det / sx else 0.0)
    }

    /**
     * Scales of an image's own width and height under `t` (LibretaCore `Lasso.imageScales`): along its own axes when
     * it is turned by a multiple of 90° ((sy, sx) at 90° / 270°), else uniform √|det| under a non-uniform scale or a
     * shear; tolerances 1e-9 (relative).
     */
    fun imageScales(t: AffineTransform, rotation: Double): Pair<Double, Double> {
        val (sx, sy) = axisScales(t)
        val tolerance = 1e-9 * maxOf(sx, sy)
        val shear = if (sx > 0) (t.a * t.c + t.b * t.d) / sx else 0.0
        val quarters = if (rotation.isFinite()) rotation / 90 else 0.0
        val nearest = roundHalfAwayFromZero(quarters)
        if (abs(quarters - nearest) <= 1e-9) {
            return if (abs(nearest) % 2.0 == 1.0) sy to sx else sx to sy
        }
        if (abs(sx - sy) <= tolerance && abs(shear) <= tolerance) return sx to sy
        val f = t.scaleFactor
        return f to f
    }

    private fun roundHalfAwayFromZero(v: Double): Double = if (v < 0) -kotlin.math.floor(-v + 0.5) else kotlin.math.floor(v + 0.5)

    fun gestureTransform(pivot: Point, sx: Double = 1.0, sy: Double = 1.0, degrees: Double = 0.0, dx: Double = 0.0, dy: Double = 0.0): AffineTransform {
        var t = AffineTransform.translation(-pivot.x, -pivot.y).concatenating(AffineTransform.scale(sx, sy))
        if (degrees != 0.0) t = t.concatenating(AffineTransform.rotation(degrees * Math.PI / 180))
        return t.concatenating(AffineTransform.translation(pivot.x + dx, pivot.y + dy))
    }

    fun transform(elements: List<Element>, transform: AffineTransform, scaleWidths: Boolean = true): List<Element> {
        val values = listOf(transform.a, transform.b, transform.c, transform.d, transform.tx, transform.ty)
        if (!values.all { it.isFinite() }) invalid("Transformación no válida")
        return elements.map { e ->
            val content = transformed(e.content, transform, scaleWidths)
            e.copy(content = content, bounds = content.bounds())
        }
    }

    internal fun transformed(content: ElementContent, t: AffineTransform, scaleWidths: Boolean): ElementContent {
        val rot = rotationDegrees(t)
        val (sx, sy) = axisScales(t)
        val factor = t.scaleFactor
        return when (content) {
            is ElementContent.Stroke -> {
                var style = content.style
                val pts = StrokeBlob.decode(content.blob).points
                val moved = pts.map { p ->
                    val np = t.apply(p.point)
                    var q = p.copy(x = np.x, y = np.y)
                    if (rot != 0.0) q = q.copy(azimuth = InkMath.normalizeDegrees(p.azimuth + rot))
                    q
                }
                if (scaleWidths && factor != 1.0) {
                    style = style.copy(
                        width = InkMath.clamp(style.width * factor, Limits.strokeWidthRange.start, Limits.strokeWidthRange.endInclusive),
                    )
                }
                style.shape?.let { style = style.copy(shape = ShapeFitter.transformed(it, t)) }
                ElementContent.stroke(style, moved)
            }
            is ElementContent.Text -> {
                var data = content.data
                val c = t.apply(data.frame.center)
                val w = data.frame.w * sx
                val h = data.frame.h * sy
                data = data.copy(frame = Rect(c.x - w / 2, c.y - h / 2, w, h))
                if (factor != 1.0) {
                    data = data.copy(
                        size = InkMath.clamp(data.size * factor, Limits.textSizeRange.start, Limits.textSizeRange.endInclusive),
                        math = data.math.map { m -> m.copy(width = m.width * factor, height = m.height * factor, depth = m.depth * factor) },
                    )
                }
                ElementContent.Text(data)
            }
            is ElementContent.Image -> {
                var data = content.data
                val c = t.apply(data.frame.center)
                val (ix, iy) = imageScales(t, data.rotation)
                val w = data.frame.w * ix
                val h = data.frame.h * iy
                data = data.copy(frame = Rect(c.x - w / 2, c.y - h / 2, w, h))
                if (rot != 0.0) {
                    var r = InkMath.normalizeDegrees(data.rotation + rot)
                    if (r > 180) r -= 360
                    data = data.copy(rotation = r)
                }
                ElementContent.Image(data)
            }
        }
    }

    fun recolor(elements: List<Element>, color: String): List<Element> {
        val rgba = RGBAColor.parse(color) ?: return elements
        return elements.map { e ->
            when (val c = e.content) {
                is ElementContent.Stroke -> {
                    val style = if (c.style.tool == InkTool.HIGHLIGHTER) {
                        c.style.copy(color = rgba.copy(a = c.style.rgba.a).hex)
                    } else {
                        c.style.copy(color = rgba.hex)
                    }
                    e.copy(content = ElementContent.Stroke(style, c.blob))
                }
                is ElementContent.Text -> e.copy(content = ElementContent.Text(c.data.copy(color = rgba.hex)))
                is ElementContent.Image -> e
            }
        }
    }

    fun rewidth(elements: List<Element>, width: Double): List<Element> {
        if (!width.isFinite()) return elements
        val w = InkMath.clamp(width, Limits.strokeWidthRange.start, Limits.strokeWidthRange.endInclusive)
        return elements.map { e ->
            val c = e.content as? ElementContent.Stroke ?: return@map e
            val content = ElementContent.Stroke(c.style.copy(width = w), c.blob)
            val b = runCatching { content.bounds() }.getOrNull()
            e.copy(content = content, bounds = b ?: e.bounds)
        }
    }

    fun duplicate(elements: List<Element>, dx: Double, dy: Double): List<ElementContent> {
        if (!dx.isFinite() || !dy.isFinite()) invalid("Desplazamiento no válido")
        // Copies keep the originals' pencil grain (`keepingGrain`).
        if (dx == 0.0 && dy == 0.0) return elements.map { it.content.keepingGrain(it.id) }
        val t = AffineTransform.translation(dx, dy)
        return elements.map { transformed(it.content.keepingGrain(it.id), t, false) }
    }

    fun pasteboardData(elements: List<Element>): ByteArray = CanonicalJson.bytes(
        jsonObj(
            "format" to "libreta-elements".json,
            "version" to 1.json,
            "elements" to JsonValue.Arr(
                elements.map { e ->
                    val o = linkedMapOf("kind" to e.content.kind.raw.json, "data" to e.content.keepingGrain(e.id).dataJson)
                    e.content.strokeBlob?.let { o["stroke"] = Base64Text.encode(it).json }
                    JsonValue.Obj(o)
                },
            ),
        ),
    )

    fun contentsFromPasteboard(data: ByteArray): List<ElementContent> {
        fun bad(why: String): Nothing = invalid("El portapapeles no contiene elementos de Libreta válidos: $why")
        if (data.size > MAX_PASTEBOARD_BYTES) bad("demasiado grande")
        val root = try {
            JsonValue.parse(data)
        } catch (e: LibretaException) {
            bad("no es JSON")
        }
        if (root["format"]?.stringValue != "libreta-elements") bad("formato desconocido")
        if (root["version"]?.intValue != 1) bad("versión no compatible")
        val items = root["elements"]?.arrayValue ?: bad("faltan los elementos")
        if (items.size > MAX_PASTEBOARD_ELEMENTS) bad("demasiados elementos (${items.size})")
        return items.map { item ->
            val kind = item["kind"]?.stringValue?.let { ElementKind.of(it) } ?: bad("tipo de elemento desconocido")
            var blob: ByteArray? = null
            if (kind == ElementKind.STROKE) {
                val s = item["stroke"]?.stringValue
                if (s == null || !Base64Text.isCanonical(s)) bad("trazo sin puntos válidos")
                blob = Base64Text.decode(s) ?: bad("trazo sin puntos válidos")
            }
            ElementContent.of(kind, item["data"], blob)
        }
    }
}

// MARK: - Shapes

enum class ShapeKind(override val raw: String, val displayName: String) : RawEnum {
    LINE("line", "Línea"), ARROW("arrow", "Flecha"), RECTANGLE("rectangle", "Rectángulo"), ELLIPSE("ellipse", "Elipse"),
    CIRCLE("circle", "Círculo"), TRIANGLE("triangle", "Triángulo"), POLYGON("polygon", "Polígono");

    companion object {
        fun of(raw: String) = entries.firstOrNull { it.raw == raw }
    }
}

data class ShapeThresholds(
    val holdMs: Double = 500.0,
    val maxRelativeError: Double = 0.08,
    val closeGap: Double = 0.15,
    val holdRadius: Double = 3.0,
    val minSize: Double = 8.0,
) {
    companion object {
        val default = ShapeThresholds()
    }
}

data class FittedShape(val kind: ShapeKind, val params: JsonValue, val points: List<StrokePoint>) {
    val shape: StrokeShape get() = StrokeShape(kind.raw, params)
}

object ShapeFitter {
    /** A closed stroke thinner than this (pt across its principal axis) is a retraced line. */
    const val THIN_MINIMUM = 5.0

    /** … or thinner than this fraction of its length along the axis. */
    const val THIN_RATIO = 0.04

    fun fit(points: List<StrokePoint>, thresholds: ShapeThresholds = ShapeThresholds.default): FittedShape? {
        val finite = points.filter { it.x.isFinite() && it.y.isFinite() }
        val pts = ArrayList<Point>(finite.size)
        for (p in finite) {
            val last = pts.lastOrNull()
            if (last != null && hypot(p.x - last.x, p.y - last.y) < 0.5) continue
            pts.add(p.point)
        }
        if (pts.size < 2) return null
        val bounds = Rect.bounding(pts) ?: return null
        val diag = hypot(bounds.w, bounds.h)
        if (!(diag >= thresholds.minSize)) return null
        var length = 0.0
        for (i in 1 until pts.size) length += pts[i].distance(pts[i - 1])
        val e = thresholds.maxRelativeError
        val closed = pts.size >= 4 && pts[0].distance(pts[pts.size - 1]) <= thresholds.closeGap * length
        val extents = if (closed) principalExtents(pts) else null
        val result = when {
            !closed -> fitLine(pts, e) ?: fitArrow(pts, diag, e)
            // A thin closed stroke is a line drawn and retraced (Swift `ShapeFitter.fit`, review round 5).
            extents != null && extents.second < swiftMax(THIN_MINIMUM, THIN_RATIO * extents.first) -> {
                var far = pts[0]
                var best = -1.0
                for (p in pts) {
                    val d = p.distance(pts[0])
                    if (d > best) { best = d; far = p }
                }
                fitLine(pts, e, pts[0], far)
            }
            else -> fitClosed(pts, diag, e)
        }
        val (kind, params) = result ?: return null
        val clean = cleanPoints(kind, params, finite)
        if (clean.isEmpty()) return null
        return FittedShape(kind, params, clean)
    }

    fun points(kind: ShapeKind, params: JsonValue): List<StrokePoint> = geometry(kind, params).map { StrokePoint(it.x, it.y) }

    fun holdDetected(points: List<StrokePoint>, now: Double, thresholds: ShapeThresholds = ShapeThresholds.default): Boolean {
        val last = points.lastOrNull() ?: return false
        if (!now.isFinite() || points.size < 2) return false
        var j = points.size - 1
        while (j > 0 && hypot(points[j - 1].x - last.x, points[j - 1].y - last.y) <= thresholds.holdRadius) j--
        if (j <= 0) return false
        var moved = 0.0
        for (i in 1..j) moved += hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)
        return moved >= thresholds.minSize && now - points[j].time >= thresholds.holdMs
    }

    private fun obj(vararg pairs: Pair<String, Double>): JsonValue = jsonObj(*pairs.map { it.first to it.second.json }.toTypedArray())

    /** Extents (along, across) of the stroke's principal axis, unsnapped (Swift `principalExtents`). */
    internal fun principalExtents(pts: List<Point>): Pair<Double, Double>? {
        val n = pts.size
        var w = 0.0
        var mx = 0.0
        var my = 0.0
        for (i in 1 until n) {
            val a = pts[i - 1]
            val b = pts[i]
            val l = a.distance(b)
            w += l; mx += l * (a.x + b.x) / 2; my += l * (a.y + b.y) / 2
        }
        if (!(w > 0)) return null
        mx /= w; my /= w
        var sxx = 0.0
        var syy = 0.0
        var sxy = 0.0
        for (i in 1 until n) {
            val a = pts[i - 1]
            val b = pts[i]
            val l = a.distance(b)
            val x = (a.x + b.x) / 2 - mx
            val y = (a.y + b.y) / 2 - my
            sxx += l * x * x; syy += l * y * y; sxy += l * x * y
        }
        val phi = 0.5 * atan2(2 * sxy, sxx - syy)
        val ux = cos(phi)
        val uy = sin(phi)
        var ulo = Double.POSITIVE_INFINITY
        var uhi = Double.NEGATIVE_INFINITY
        var vlo = Double.POSITIVE_INFINITY
        var vhi = Double.NEGATIVE_INFINITY
        for (p in pts) {
            val u = p.x * ux + p.y * uy
            val v = -p.x * uy + p.y * ux
            ulo = swiftMin(ulo, u); uhi = swiftMax(uhi, u); vlo = swiftMin(vlo, v); vhi = swiftMax(vhi, v)
        }
        val a = uhi - ulo
        val b = vhi - vlo
        return swiftMax(a, b) to swiftMin(a, b)
    }

    internal fun fitLine(pts: List<Point>, e: Double): Pair<ShapeKind, JsonValue>? = fitLine(pts, e, pts[0], pts[pts.size - 1])

    internal fun fitLine(pts: List<Point>, e: Double, a: Point, b: Point): Pair<ShapeKind, JsonValue>? {
        val chord = a.distance(b)
        if (!(chord > 0)) return null
        var sum = 0.0
        var worst = 0.0
        for (p in pts) {
            val d = sqrt(InkMath.segmentDistanceSquared(p.x, p.y, a.x, a.y, b.x, b.y))
            sum += d
            if (d > worst) worst = d
        }
        if (!(sum / pts.size <= e / 2 * chord && worst <= e * chord)) return null
        var end = b
        val dx = b.x - a.x
        val dy = b.y - a.y
        if (abs(dy) <= abs(dx) * 0.05240777928304121) {
            end = Point(a.x + (if (dx < 0) -chord else chord), a.y)
        } else if (abs(dx) <= abs(dy) * 0.05240777928304121) {
            end = Point(a.x, a.y + (if (dy < 0) -chord else chord))
        }
        return ShapeKind.LINE to obj("x1" to a.x, "y1" to a.y, "x2" to end.x, "y2" to end.y)
    }

    internal fun fitArrow(pts: List<Point>, diag: Double, e: Double): Pair<ShapeKind, JsonValue>? {
        val idx = rdp(pts, 0, pts.size - 1, swiftMax(1.0, 0.05 * diag))
        if (idx.size < 4) return null
        val start = pts[idx[0]]
        val tip = pts[idx[1]]
        val shaft = start.distance(tip)
        if (!(shaft > 0)) return null
        for (i in idx[0]..idx[1]) {
            val p = pts[i]
            val d = sqrt(InkMath.segmentDistanceSquared(p.x, p.y, start.x, start.y, tip.x, tip.y))
            if (d > e * shaft) return null
        }
        // Barbs: the two vertices after the tip farthest from it, in stroke order (review round 3); every other
        // vertex stays closer to the tip than 0.15 × shaft and within 0.35 × the longest barb.
        val after = (2 until idx.size).map { pts[idx[it]] }
        if (after.size < 2) return null
        val ranked = after.indices.sortedWith { a, b ->
            val da = after[a].distance(tip)
            val db = after[b].distance(tip)
            if (da != db) db.compareTo(da) else a.compareTo(b)
        }
        val pair = ranked.take(2).sorted()
        val barbs = listOf(after[pair[0]], after[pair[1]])
        val l1 = barbs[0].distance(tip)
        val l2 = barbs[1].distance(tip)
        val longest = swiftMax(l1, l2)
        for (k in ranked.drop(2)) {
            val d = after[k].distance(tip)
            if (d >= 0.15 * shaft || d > 0.35 * longest) return null
        }
        for (l in listOf(l1, l2)) if (l < 0.08 * shaft || l > 0.7 * shaft) return null
        val bx = (start.x - tip.x) / shaft
        val by = (start.y - tip.y) / shaft
        val sides = ArrayList<Double>()
        for ((v, l) in listOf(barbs[0] to l1, barbs[1] to l2)) {
            val vx = (v.x - tip.x) / l
            val vy = (v.y - tip.y) / l
            val c = vx * bx + vy * by
            if (!(c >= 0.25881904510252074 && c <= 0.984807753012208)) return null
            sides.add(bx * vy - by * vx)
        }
        if (!(sides[0] * sides[1] < 0)) return null
        val head = (l1 + l2) / 2
        return ShapeKind.ARROW to obj("x1" to start.x, "y1" to start.y, "x2" to tip.x, "y2" to tip.y, "head" to head)
    }

    internal class EllipseFit(val cx: Double, val cy: Double, val rx: Double, val ry: Double, val rotation: Double, val error: Double)
    internal class PolygonFit(val corners: List<Point>, val error: Double, val sharpness: Double)

    internal fun fitClosed(pts: List<Point>, diag: Double, e: Double): Pair<ShapeKind, JsonValue>? {
        val ellipse = fitEllipse(pts)
        val polygon = fitPolygon(pts, diag)
        val limit = e / 2
        val ellOK = ellipse?.let { it.error <= limit } ?: false
        val polyOK = polygon?.let { it.error <= limit } ?: false
        // A rectangle with rounded corners (LibretaCore `roundedRectangle`).
        if (polygon == null || polygon.corners.size > 4) {
            val rr = roundedRectangle(pts)
            if (rr != null && rr.second <= limit && !(ellOK && ellipse!!.error <= rr.second)) {
                return ShapeKind.RECTANGLE to jsonObj("points" to JsonValue.Arr(rr.first.map { JsonValue.Arr(listOf(it.x.json, it.y.json)) }))
            }
        }
        if (ellipse != null && ellOK) {
            var takeEllipse = true
            if (polygon != null && polyOK) {
                takeEllipse = if (polygon.corners.size > 4) {
                    val polygonWins = polygon.error * 5 < ellipse.error || (polygon.sharpness >= 0.55 && polygon.error * 2 < ellipse.error)
                    !polygonWins
                } else {
                    polygon.error >= 0.6 * ellipse.error
                }
            }
            if (takeEllipse) return ellipseParams(ellipse)
        }
        if (polygon != null && polyOK) return polygonParams(polygon)
        return null
    }

    /** The closed stroke resampled at `m` points evenly spaced by arc length (LibretaCore `resampledClosed`). */
    internal fun resampledClosed(pts: List<Point>, m: Int): List<Point>? {
        val n = pts.size
        if (n < 2) return null
        val cum = DoubleArray(n + 1)
        for (i in 0 until n) cum[i + 1] = cum[i] + pts[i].distance(pts[(i + 1) % n])
        val total = cum[n]
        if (!(total > 0)) return null
        val res = ArrayList<Point>(m)
        var seg = 0
        for (k in 0 until m) {
            val s = total * k.toDouble() / m.toDouble()
            while (seg < n - 1 && cum[seg + 1] < s) seg++
            val l = cum[seg + 1] - cum[seg]
            val f = if (l > 0) (s - cum[seg]) / l else 0.0
            val a = pts[seg]
            val b = pts[(seg + 1) % n]
            res.add(Point(a.x + (b.x - a.x) * f, a.y + (b.y - a.y) * f))
        }
        return res
    }

    /** A rectangle drawn with rounded corners: corners in drawing order and the fit error (LibretaCore `roundedRectangle`). */
    internal fun roundedRectangle(pts: List<Point>): Pair<List<Point>, Double>? {
        val m = 128
        val res = resampledClosed(pts, m) ?: return null
        var sc = 0.0
        var ss = 0.0
        var total = 0.0
        val dux = DoubleArray(m)
        val duy = DoubleArray(m)
        val dl = DoubleArray(m)
        for (k in 0 until m) {
            val a = res[k]
            val b = res[(k + 1) % m]
            val l = a.distance(b)
            if (!(l > 0)) { dux[k] = 1.0; duy[k] = 0.0; dl[k] = 0.0; continue }
            val ux = (b.x - a.x) / l
            val uy = (b.y - a.y) / l
            val c2 = ux * ux - uy * uy
            val s2 = 2 * ux * uy
            sc += l * (c2 * c2 - s2 * s2)
            ss += l * (2 * s2 * c2)
            total += l
            dux[k] = ux; duy[k] = uy; dl[k] = l
        }
        if (!(total > 0) || hypot(sc, ss) < 0.25 * total) return null
        val theta = 0.25 * atan2(ss, sc)
        val ex = cos(theta)
        val ey = sin(theta)
        var mx = 0.0
        var my = 0.0
        for (p in res) { mx += p.x; my += p.y }
        mx /= m.toDouble()
        my /= m.toDouble()
        val sum = DoubleArray(4)
        val count = IntArray(4)
        val lo = DoubleArray(4) { Double.POSITIVE_INFINITY }
        val hi = DoubleArray(4) { Double.NEGATIVE_INFINITY }
        val cos15 = 0.9659258262890683
        for (k in 0 until m) {
            if (!(dl[k] > 0)) continue
            val a = res[k]
            val b = res[(k + 1) % m]
            val px = (a.x + b.x) / 2 - mx
            val py = (a.y + b.y) / 2 - my
            val u = px * ex + py * ey
            val v = -px * ey + py * ex
            val du = dux[k] * ex + duy[k] * ey
            val side: Int
            val along: Double
            if (abs(du) >= cos15) {
                side = if (v >= 0) 1 else 3; along = u
                sum[side] += v
            } else if (abs(du) <= 0.25881904510252074) {
                side = if (u >= 0) 0 else 2; along = v
                sum[side] += u
            } else {
                continue
            }
            count[side]++
            lo[side] = swiftMin(lo[side], along)
            hi[side] = swiftMax(hi[side], along)
        }
        if (count.any { it < 3 }) return null
        val uPlus = sum[0] / count[0]
        val vPlus = sum[1] / count[1]
        val uMinus = sum[2] / count[2]
        val vMinus = sum[3] / count[3]
        val width = uPlus - uMinus
        val height = vPlus - vMinus
        if (!(width > 0 && height > 0) ||
            hi[1] - lo[1] < 0.25 * width || hi[3] - lo[3] < 0.25 * width ||
            hi[0] - lo[0] < 0.25 * height || hi[2] - lo[2] < 0.25 * height
        ) return null
        val frame = listOf(uPlus to vPlus, uMinus to vPlus, uMinus to vMinus, uPlus to vMinus)
        var corners = frame.map { (fu, fv) -> Point(mx + fu * ex - fv * ey, my + fu * ey + fv * ex) }
        var area = 0.0
        for (k in 0 until m) {
            val a = res[k]
            val b = res[(k + 1) % m]
            area += a.x * b.y - b.x * a.y
        }
        if (area < 0) corners = corners.reversed()
        var first = 0
        for (j in 1 until 4) if (corners[j].distance(pts[0]) < corners[first].distance(pts[0])) first = j
        corners = corners.subList(first, 4) + corners.subList(0, first)
        val rect = rectangle(corners) ?: return null
        val pb = Rect.bounding(rect) ?: return null
        val pdiag = hypot(pb.w, pb.h)
        if (!(pdiag > 0)) return null
        var err = 0.0
        for (p in pts) {
            var best = Double.POSITIVE_INFINITY
            for (j in 0 until 4) {
                val a = rect[j]
                val b = rect[(j + 1) % 4]
                best = swiftMin(best, InkMath.segmentDistanceSquared(p.x, p.y, a.x, a.y, b.x, b.y))
            }
            err += sqrt(best)
        }
        return rect to err / pts.size.toDouble() / pdiag
    }

    internal fun cornerSharpness(pts: List<Point>, corners: List<Point>): Double {
        val m = 128
        val res = resampledClosed(pts, m) ?: return 0.0
        val turn = DoubleArray(m)
        var sum = 0.0
        for (k in 0 until m) {
            val a = res[(k + m - 2) % m]
            val b = res[(k + 2) % m]
            val c = res[(k + 3) % m]
            val d = res[(k + m - 1) % m]
            val t1x = b.x - a.x
            val t1y = b.y - a.y
            val t2x = c.x - d.x
            val t2y = c.y - d.y
            turn[k] = abs(atan2(t1x * t2y - t1y * t2x, t1x * t2x + t1y * t2y))
            sum += turn[k]
        }
        if (!(sum > 0)) return 0.0
        val near = BooleanArray(m)
        val w = (m.toDouble() * 0.04).toInt()
        for (c in corners) {
            var best = 0
            var bestD = Double.POSITIVE_INFINITY
            for (k in 0 until m) {
                val d = res[k].distance(c)
                if (d < bestD) { bestD = d; best = k }
            }
            for (o in -w..w) near[((best + o) % m + m) % m] = true
        }
        var inside = 0.0
        for (k in 0 until m) if (near[k]) inside += turn[k]
        return inside / sum
    }

    internal fun fitEllipse(pts: List<Point>): EllipseFit? {
        val n = pts.size
        var w = 0.0
        var mx = 0.0
        var my = 0.0
        for (i in 0 until n) {
            val a = pts[i]
            val b = pts[(i + 1) % n]
            val l = a.distance(b)
            w += l; mx += l * (a.x + b.x) / 2; my += l * (a.y + b.y) / 2
        }
        if (!(w > 0)) return null
        mx /= w; my /= w
        var sxx = 0.0
        var syy = 0.0
        var sxy = 0.0
        for (i in 0 until n) {
            val a = pts[i]
            val b = pts[(i + 1) % n]
            val l = a.distance(b)
            val x = (a.x + b.x) / 2 - mx
            val y = (a.y + b.y) / 2 - my
            sxx += l * x * x; syy += l * y * y; sxy += l * x * y
        }
        var phi = 0.5 * atan2(2 * sxy, sxx - syy)
        var ux = cos(phi)
        var uy = sin(phi)
        val snap = 8 * Math.PI / 180
        if (abs(phi) <= snap) {
            phi = 0.0; ux = 1.0; uy = 0.0
        } else if (abs(abs(phi) - Math.PI / 2) <= snap) {
            phi = 0.0; ux = 1.0; uy = 0.0
        }
        var ulo = Double.POSITIVE_INFINITY
        var uhi = Double.NEGATIVE_INFINITY
        var vlo = Double.POSITIVE_INFINITY
        var vhi = Double.NEGATIVE_INFINITY
        for (p in pts) {
            val dx = p.x - mx
            val dy = p.y - my
            val u = dx * ux + dy * uy
            val v = -dx * uy + dy * ux
            ulo = swiftMin(ulo, u); uhi = swiftMax(uhi, u); vlo = swiftMin(vlo, v); vhi = swiftMax(vhi, v)
        }
        val rx = (uhi - ulo) / 2
        val ry = (vhi - vlo) / 2
        if (!(rx > 0 && ry > 0)) return null
        val cu = (uhi + ulo) / 2
        val cv = (vhi + vlo) / 2
        val cx = mx + cu * ux - cv * uy
        val cy = my + cu * uy + cv * ux
        var sum = 0.0
        for (p in pts) {
            val dx = p.x - cx
            val dy = p.y - cy
            val u = dx * ux + dy * uy
            val v = -dx * uy + dy * ux
            val rho = sqrt((u / rx) * (u / rx) + (v / ry) * (v / ry))
            val dist = hypot(u, v)
            sum += if (rho > 0) abs(1 - 1 / rho) * dist else swiftMin(rx, ry)
        }
        val error = sum / pts.size.toDouble() / (2 * hypot(rx, ry))
        return EllipseFit(cx, cy, rx, ry, phi * 180 / Math.PI, error)
    }

    internal fun ellipseParams(el: EllipseFit): Pair<ShapeKind, JsonValue> {
        val ratio = swiftMin(el.rx, el.ry) / swiftMax(el.rx, el.ry)
        if (ratio >= 0.8) {
            val r = (el.rx + el.ry) / 2
            return ShapeKind.CIRCLE to obj("cx" to el.cx, "cy" to el.cy, "rx" to r, "ry" to r, "rotation" to 0.0)
        }
        var rot = el.rotation
        if (rot <= -90) rot += 180 else if (rot > 90) rot -= 180
        return ShapeKind.ELLIPSE to obj("cx" to el.cx, "cy" to el.cy, "rx" to el.rx, "ry" to el.ry, "rotation" to rot)
    }

    internal fun fitPolygon(pts: List<Point>, diag: Double): PolygonFit? {
        val n = pts.size
        if (n < 4) return null
        var far = 0
        var farD = -1.0
        for (i in 0 until n) {
            val d = pts[i].distance(pts[0])
            if (d > farD) { farD = d; far = i }
        }
        if (far <= 0) return null
        val eps = 0.05 * diag
        val verts = ArrayList(rdp(pts, 0, far, eps))
        val second = rdp(pts, far, n - 1, eps)
        verts.addAll(second.drop(1))
        if (verts.size > 1) verts.removeAt(verts.size - 1)
        val cosStraight = 0.882947592858927
        val minEdge = 0.08 * diag
        while (verts.size > 3) {
            var worst = -1
            var worstCos = -2.0
            for (j in verts.indices) {
                val a = pts[verts[(j + verts.size - 1) % verts.size]]
                val b = pts[verts[j]]
                val c = pts[verts[(j + 1) % verts.size]]
                val l1 = a.distance(b)
                val l2 = b.distance(c)
                var cosTurn = 1.0
                if (l1 > 0 && l2 > 0) cosTurn = ((b.x - a.x) * (c.x - b.x) + (b.y - a.y) * (c.y - b.y)) / (l1 * l2)
                val short = l1 < minEdge || l2 < minEdge
                val removable = cosTurn > cosStraight || short
                if (removable && cosTurn > worstCos) { worstCos = cosTurn; worst = j }
            }
            if (worst < 0) break
            verts.removeAt(worst)
        }
        val k = verts.size
        if (k < 3 || k > 8) return null
        class Line(val px: Double, val py: Double, val dx: Double, val dy: Double)
        val lines = ArrayList<Line>()
        for (j in 0 until k) {
            val i0 = verts[j]
            val i1 = verts[(j + 1) % k]
            val idx = ArrayList<Int>()
            var i = i0
            while (true) {
                idx.add(i)
                if (i == i1) break
                i = (i + 1) % n
                if (idx.size > n) break
            }
            val m = idx.size
            val trim = (m.toDouble() * 0.2).toInt()
            val sel = if (m - 2 * trim >= 2) idx.subList(trim, m - trim) else idx
            var cx = 0.0
            var cy = 0.0
            for (t in sel) { cx += pts[t].x; cy += pts[t].y }
            cx /= sel.size.toDouble(); cy /= sel.size.toDouble()
            var sxx = 0.0
            var syy = 0.0
            var sxy = 0.0
            for (t in sel) {
                val x = pts[t].x - cx
                val y = pts[t].y - cy
                sxx += x * x; syy += y * y; sxy += x * y
            }
            val ang = 0.5 * atan2(2 * sxy, sxx - syy)
            var dx = cos(ang)
            var dy = sin(ang)
            val ex = pts[i1].x - pts[i0].x
            val ey = pts[i1].y - pts[i0].y
            if (dx * ex + dy * ey < 0) { dx = -dx; dy = -dy }
            lines.add(Line(cx, cy, dx, dy))
        }
        val corners = ArrayList<Point>()
        for (j in 0 until k) {
            val l1 = lines[(j + k - 1) % k]
            val l2 = lines[j]
            val raw = pts[verts[j]]
            val cr = l1.dx * l2.dy - l1.dy * l2.dx
            var corner = raw
            if (abs(cr) >= 0.17364817766693033) {
                val t = ((l2.px - l1.px) * l2.dy - (l2.py - l1.py) * l2.dx) / cr
                val q = Point(l1.px + l1.dx * t, l1.py + l1.dy * t)
                if (q.distance(raw) <= 0.15 * diag) corner = q
            }
            corners.add(corner)
        }
        val pb = Rect.bounding(corners) ?: return null
        val pdiag = hypot(pb.w, pb.h)
        if (!(pdiag > 0)) return null
        var sum = 0.0
        for (p in pts) {
            var best = Double.POSITIVE_INFINITY
            for (j in 0 until k) {
                val a = corners[j]
                val b = corners[(j + 1) % k]
                best = swiftMin(best, InkMath.segmentDistanceSquared(p.x, p.y, a.x, a.y, b.x, b.y))
            }
            sum += sqrt(best)
        }
        return PolygonFit(corners, sum / n.toDouble() / pdiag, cornerSharpness(pts, corners))
    }

    internal fun polygonParams(pg: PolygonFit): Pair<ShapeKind, JsonValue> {
        var corners = pg.corners
        var kind = if (corners.size == 3) ShapeKind.TRIANGLE else ShapeKind.POLYGON
        if (corners.size == 4) {
            rectangle(corners)?.let { corners = it; kind = ShapeKind.RECTANGLE }
        }
        return kind to jsonObj("points" to JsonValue.Arr(corners.map { JsonValue.Arr(listOf(it.x.json, it.y.json)) }))
    }

    internal fun rectangle(c: List<Point>): List<Point>? {
        var sc = 0.0
        var ss = 0.0
        for (j in 0 until 4) {
            val a = c[(j + 3) % 4]
            val b = c[j]
            val d = c[(j + 1) % 4]
            val l1 = a.distance(b)
            val l2 = b.distance(d)
            if (!(l1 > 0 && l2 > 0)) return null
            val cosA = ((a.x - b.x) * (d.x - b.x) + (a.y - b.y) * (d.y - b.y)) / (l1 * l2)
            if (!(abs(cosA) <= 0.3420201433256687)) return null
            val ux = (d.x - b.x) / l2
            val uy = (d.y - b.y) / l2
            val c2 = ux * ux - uy * uy
            val s2 = 2 * ux * uy
            val c4 = c2 * c2 - s2 * s2
            val s4 = 2 * s2 * c2
            sc += l2 * c4; ss += l2 * s4
        }
        var theta = 0.25 * atan2(ss, sc)
        if (abs(theta) <= 5 * Math.PI / 180) theta = 0.0
        val ux = cos(theta)
        val uy = sin(theta)
        val mx = (c[0].x + c[1].x + c[2].x + c[3].x) / 4
        val my = (c[0].y + c[1].y + c[2].y + c[3].y) / 4
        val us = DoubleArray(4)
        val vs = DoubleArray(4)
        for ((i, p) in c.withIndex()) {
            val dx = p.x - mx
            val dy = p.y - my
            us[i] = dx * ux + dy * uy; vs[i] = -dx * uy + dy * ux
        }
        val su = us.sorted()
        val sv = vs.sorted()
        val ulo = (su[0] + su[1]) / 2
        val uhi = (su[2] + su[3]) / 2
        val vlo = (sv[0] + sv[1]) / 2
        val vhi = (sv[2] + sv[3]) / 2
        return (0 until 4).map { j ->
            val u = if (us[j] - ulo < uhi - us[j]) ulo else uhi
            val v = if (vs[j] - vlo < vhi - vs[j]) vlo else vhi
            Point(mx + u * ux - v * uy, my + u * uy + v * ux)
        }
    }

    internal fun number(params: JsonValue, key: String): Double? {
        val v = params[key]?.doubleValue ?: return null
        return if (v.isFinite()) v else null
    }

    internal fun pointList(params: JsonValue): List<Point>? {
        val arr = params["points"]?.arrayValue ?: return null
        val out = ArrayList<Point>()
        for (item in arr) {
            val a = item.arrayValue ?: return null
            if (a.size != 2) return null
            val x = a[0].doubleValue ?: return null
            val y = a[1].doubleValue ?: return null
            if (!x.isFinite() || !y.isFinite()) return null
            out.add(Point(x, y))
        }
        return out
    }

    internal fun geometry(kind: ShapeKind, params: JsonValue): List<Point> = when (kind) {
        ShapeKind.LINE, ShapeKind.ARROW -> run {
            val x1 = number(params, "x1") ?: return@run emptyList()
            val y1 = number(params, "y1") ?: return@run emptyList()
            val x2 = number(params, "x2") ?: return@run emptyList()
            val y2 = number(params, "y2") ?: return@run emptyList()
            val a = Point(x1, y1)
            val b = Point(x2, y2)
            if (kind != ShapeKind.ARROW) return@run listOf(a, b)
            val len = a.distance(b)
            if (!(len > 0)) return@run listOf(a, b)
            val head = number(params, "head") ?: swiftMin(0.25 * len, 24.0)
            val bx = (x1 - x2) / len * head
            val by = (y1 - y2) / len * head
            val c = 0.8660254037844387
            val s = 0.5
            val p1 = Point(x2 + bx * c - by * s, y2 + bx * s + by * c)
            val p2 = Point(x2 + bx * c + by * s, y2 - bx * s + by * c)
            listOf(a, b, p1, b, p2)
        }
        ShapeKind.RECTANGLE, ShapeKind.TRIANGLE, ShapeKind.POLYGON -> {
            val pts = pointList(params)
            if (pts == null || pts.size < 2) emptyList() else pts + pts[0]
        }
        ShapeKind.ELLIPSE, ShapeKind.CIRCLE -> run {
            val cx = number(params, "cx") ?: return@run emptyList()
            val cy = number(params, "cy") ?: return@run emptyList()
            val rx = number(params, "rx") ?: return@run emptyList()
            val ry = number(params, "ry") ?: return@run emptyList()
            if (!(rx >= 0 && ry >= 0)) return@run emptyList()
            val rot = (number(params, "rotation") ?: 0.0) * Math.PI / 180
            val h = sqrt((3 * rx + ry) * (rx + 3 * ry))
            val perimeter = Math.PI * (3 * (rx + ry) - h)
            val n = InkMath.clamp(ceil(perimeter / 3), 24.0, 240.0).toInt()
            val cr = cos(rot)
            val sr = sin(rot)
            val out = ArrayList<Point>(n + 1)
            for (j in 0..n) {
                val t = 2 * Math.PI * (j % n).toDouble() / n.toDouble()
                val ex = rx * cos(t)
                val ey = ry * sin(t)
                out.add(Point(cx + ex * cr - ey * sr, cy + ex * sr + ey * cr))
            }
            out
        }
    }

    internal fun cleanPoints(kind: ShapeKind, params: JsonValue, original: List<StrokePoint>): List<StrokePoint> {
        val geo = geometry(kind, params)
        val first = original.firstOrNull() ?: return emptyList()
        val last = original.last()
        if (geo.isEmpty()) return emptyList()
        var pressure: Double? = 0.0
        var tilt = 0.0
        for (p in original) {
            val pr = pressure
            val v = p.pressure
            pressure = if (pr != null && v != null) pr + v else null
            tilt += p.tilt
        }
        val n = original.size.toDouble()
        pressure = pressure?.let { it / n }
        tilt /= n
        val cum = DoubleArray(geo.size)
        for (i in 1 until geo.size) cum[i] = cum[i - 1] + geo[i].distance(geo[i - 1])
        val total = cum[geo.size - 1]
        val t0 = first.time
        val t1 = swiftMax(last.time, first.time)
        return geo.mapIndexed { i, g ->
            val f = if (total > 0) cum[i] / total else 0.0
            StrokePoint(g.x, g.y, pressure, tilt, first.azimuth, t0 + (t1 - t0) * f)
        }
    }

    fun transformed(shape: StrokeShape, t: AffineTransform): StrokeShape? {
        val kind = ShapeKind.of(shape.kind) ?: return null
        val p = shape.params
        return when (kind) {
            ShapeKind.LINE, ShapeKind.ARROW -> {
                val x1 = number(p, "x1") ?: return null
                val y1 = number(p, "y1") ?: return null
                val x2 = number(p, "x2") ?: return null
                val y2 = number(p, "y2") ?: return null
                val a = t.apply(Point(x1, y1))
                val b = t.apply(Point(x2, y2))
                val o = linkedMapOf("x1" to a.x.json, "y1" to a.y.json, "x2" to b.x.json, "y2" to b.y.json)
                number(p, "head")?.let { o["head"] = (it * t.scaleFactor).json }
                StrokeShape(kind.raw, JsonValue.Obj(o))
            }
            ShapeKind.RECTANGLE, ShapeKind.TRIANGLE, ShapeKind.POLYGON -> {
                val pts = pointList(p) ?: return null
                StrokeShape(kind.raw, jsonObj("points" to JsonValue.Arr(pts.map { q -> val m = t.apply(q); JsonValue.Arr(listOf(m.x.json, m.y.json)) })))
            }
            ShapeKind.ELLIPSE, ShapeKind.CIRCLE -> {
                val cx = number(p, "cx") ?: return null
                val cy = number(p, "cy") ?: return null
                val rx = number(p, "rx") ?: return null
                val ry = number(p, "ry") ?: return null
                val c = t.apply(Point(cx, cy))
                val (sx, sy) = Lasso.axisScales(t)
                var rot = InkMath.normalizeDegrees((number(p, "rotation") ?: 0.0) + Lasso.rotationDegrees(t))
                if (rot > 180) rot -= 360
                if (rot <= -90) rot += 180 else if (rot > 90) rot -= 180
                val nrx = rx * sx
                val nry = ry * sy
                val k = if (kind == ShapeKind.CIRCLE && abs(nrx - nry) > 1e-9 * swiftMax(nrx, nry)) ShapeKind.ELLIPSE else kind
                StrokeShape(k.raw, obj("cx" to c.x, "cy" to c.y, "rx" to nrx, "ry" to nry, "rotation" to rot))
            }
        }
    }

    internal fun rdp(pts: List<Point>, from: Int, to: Int, epsilon: Double): List<Int> {
        if (to <= from) return listOf(from)
        val keep = BooleanArray(to - from + 1)
        keep[0] = true; keep[to - from] = true
        val stack = ArrayDeque<IntArray>()
        stack.addLast(intArrayOf(from, to))
        val eps2 = epsilon * epsilon
        while (stack.isNotEmpty()) {
            val (a, b) = stack.removeLast().let { it[0] to it[1] }
            if (b <= a + 1) continue
            var best = -1.0
            var bi = -1
            for (i in a + 1 until b) {
                val d = InkMath.segmentDistanceSquared(pts[i].x, pts[i].y, pts[a].x, pts[a].y, pts[b].x, pts[b].y)
                if (d > best) { best = d; bi = i }
            }
            if (best > eps2) {
                keep[bi - from] = true
                stack.addLast(intArrayOf(a, bi)); stack.addLast(intArrayOf(bi, b))
            }
        }
        return keep.indices.filter { keep[it] }.map { it + from }
    }
}
