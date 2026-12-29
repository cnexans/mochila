package dev.lienzo.core

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

/** Ready-made forms of a connection offered by the apps («Forma» menu). */
enum class ConnectionPreset(override val raw: String) : RawEnum {
    STRAIGHT("straight"),

    /** Smooth: C (one bend), S (two opposite bends), U (around the outside of both cards). */
    CURVE_C("curveC"), CURVE_S("curveS"), CURVE_U("curveU"),

    /** Straight stretches with rounded corners: L (one corner), Z (two), U (around the outside). */
    ELBOW_L("elbowL"), ELBOW_Z("elbowZ"), ELBOW_U("elbowU");

    val shape: ConnectionShape
        get() = when (this) {
            STRAIGHT -> ConnectionShape.STRAIGHT
            CURVE_C, CURVE_S, CURVE_U -> ConnectionShape.CURVED
            ELBOW_L, ELBOW_Z, ELBOW_U -> ConnectionShape.ELBOW
        }

    companion object {
        fun from(raw: String?): ConnectionPreset? = entries.firstOrNull { it.raw == raw }
    }
}

/**
 * Drawn path of a connection between two card frames: a polyline (curves and rounded corners are flattened), so
 * drawing, hit testing, the label position and trimming all use the same line. Pure; twin of the Swift
 * `ConnectionRoute` (pinned by `conformance/pure/connections.json`).
 *
 * Works in any coordinate space: frames, [vertices] and [scale] (points of that space per board unit) go together.
 */
class ConnectionRoute private constructor(
    val shape: ConnectionShape,
    private val from: Rect,
    private val to: Rect,
    private val scale: Double,
    /** Bend points in the space of the frames, automatic ones included. */
    val vertices: List<ConnectionPoint>,
    /** The line between consecutive bend points (`vertices.size + 1` polylines, each starting where the last ended). */
    val pieces: List<List<ConnectionPoint>>,
) {
    /** The whole polyline, from the source card to the target card. */
    val line: List<ConnectionPoint> = pieces.flatMapIndexed { i, p -> if (i == 0) p else p.drop(1) }
    val start: ConnectionPoint get() = line.first()
    val end: ConnectionPoint get() = line.last()
    val length: Double = lengthOf(line)

    /** Halfway along the line: where the label goes. */
    val midpoint: ConnectionPoint get() = pointAlong(line, length / 2)

    fun distance(x: Double, y: Double): Double {
        var best = Double.POSITIVE_INFINITY
        for (i in 1 until line.size) best = min(best, segmentDistance(x, y, line[i - 1], line[i]))
        return best
    }

    /** Bounding box of the line (it may leave the box of both cards). */
    val bounds: Rect
        get() {
            val minX = line.minOf { it.x }
            val minY = line.minOf { it.y }
            return Rect(minX, minY, line.maxOf { it.x } - minX, line.maxOf { it.y } - minY)
        }

    /** The line without its last [distance] (room for the arrowhead); whole when it is shorter than that. */
    fun trimmed(distance: Double): List<ConnectionPoint> {
        if (length <= distance) return line
        val target = length - distance
        val out = mutableListOf(line[0])
        var done = 0.0
        for (i in 1 until line.size) {
            val a = line[i - 1]
            val b = line[i]
            val d = dist(a, b)
            if (done + d >= target) {
                val t = if (d > 0) (target - done) / d else 0.0
                out.add(lerp(a, b, t))
                return out
            }
            done += d
            out.add(b)
        }
        return out
    }

    // MARK: Editing

    /** A draggable handle: an existing bend point, or a place on a stretch that bends it when dragged. */
    data class Handle(val kind: Kind, val index: Int, val position: ConnectionPoint) {
        enum class Kind {
            /** Bend point `vertices[index]`. */
            VERTEX,

            /** Stretch `pieces[index]`. */
            STRETCH,
        }
    }

    /**
     * Handles to show on a selected connection. Stretches shorter than [minLength] get none; with [avoidsLabel]
     * the handle of the stretch under the label moves away from it.
     */
    fun handles(minLength: Double, avoidsLabel: Boolean): List<Handle> {
        val out = vertices.mapIndexed { i, v -> Handle(Handle.Kind.VERTEX, i, v) }.toMutableList()
        if (vertices.size >= ConnectionPoint.MAX_COUNT) return out
        var before = 0.0
        for ((i, piece) in pieces.withIndex()) {
            val l = lengthOf(piece)
            if (l >= minLength) {
                val hidden = avoidsLabel && abs(before + l / 2 - length / 2) < l / 4
                out.add(Handle(Handle.Kind.STRETCH, i, pointAlong(piece, if (hidden) l / 4 else l / 2)))
            }
            before += l
        }
        return out
    }

    /**
     * Shape and bend points (relative, as stored) after dragging handle [kind] [index] of this route to ([x], [y]).
     * A straight arrow becomes a curve. On an elbow, bend points align with their neighbours within [snap], and a
     * horizontal or vertical stretch between two corners moves as a whole (Z stays a Z).
     */
    fun dragging(kind: Handle.Kind, index: Int, x: Double, y: Double, snap: Double): Pair<ConnectionShape, List<ConnectionPoint>> {
        val v = vertices.toMutableList()
        val newShape = if (shape == ConnectionShape.STRAIGHT) ConnectionShape.CURVED else shape
        if (kind == Handle.Kind.STRETCH) {
            if (shape == ConnectionShape.ELBOW && index > 0 && index < v.size) {
                val a = v[index - 1]
                val b = v[index]
                if (abs(a.x - b.x) < 0.5 * scale) {
                    v[index - 1] = ConnectionPoint(x, a.y)
                    v[index] = ConnectionPoint(x, b.y)
                    return newShape to relative(v)
                }
                if (abs(a.y - b.y) < 0.5 * scale) {
                    v[index - 1] = ConnectionPoint(a.x, y)
                    v[index] = ConnectionPoint(b.x, y)
                    return newShape to relative(v)
                }
            }
            v.add(min(index, v.size), ConnectionPoint(x, y))
        } else {
            if (index !in v.indices) return newShape to relative(v)
            v[index] = ConnectionPoint(x, y)
        }
        if (newShape == ConnectionShape.ELBOW) {
            val neighbours = listOf(if (index > 0) v[index - 1] else center(from), if (index + 1 < v.size) v[index + 1] else center(to))
            v[index] = ConnectionPoint(snapped(x, neighbours.map { it.x }, snap), snapped(y, neighbours.map { it.y }, snap))
        }
        return newShape to relative(v)
    }

    /** Shape and bend points (relative) without bend point [index]; without bends the arrow is straight again. */
    fun removingVertex(index: Int): Pair<ConnectionShape, List<ConnectionPoint>?> {
        val v = vertices.filterIndexed { i, _ -> i != index }
        return if (v.isEmpty()) ConnectionShape.STRAIGHT to null else shape to relative(v)
    }

    private fun relative(points: List<ConnectionPoint>) = relative(points, from, to, scale)

    companion object {
        /** Gap between a card border and the arrow ends. */
        const val GAP = 4.0

        /** Radius of the rounded corners of an elbow (board units). */
        const val CORNER_RADIUS = 14.0

        /** How far a U passes from the cards (board units). */
        const val U_MARGIN = 60.0
        private const val CURVE_STEPS = 24
        private const val CORNER_STEPS = 8

        /**
         * Route between two card frames. [points] are the stored bend points (relative to the midpoint between both
         * centers, board units). [fromLook], [toLook]: looks of the cards; arrows touch the outline of a shape, not its box.
         * Null when nothing sensible can be drawn: overlapping cards without bend points.
         */
        fun between(
            from: Rect, to: Rect, shape: ConnectionShape, points: List<ConnectionPoint>? = null, gap: Double = GAP, scale: Double = 1.0,
            fromLook: ElementLook? = null, toLook: ElementLook? = null,
        ): ConnectionRoute? {
            val mid = middle(from, to)
            val vertices = when {
                shape == ConnectionShape.STRAIGHT -> emptyList()
                !points.isNullOrEmpty() -> points.map { ConnectionPoint(mid.x + it.x * scale, mid.y + it.y * scale) }
                shape == ConnectionShape.CURVED -> arcVertices(from, to, gap, fromLook, toLook)
                else -> stepVertices(from, to, scale)
            }
            if (vertices.isEmpty()) {
                val (a, b) = straightSegment(from, to, gap, fromLook, toLook) ?: return null
                return ConnectionRoute(shape, from, to, scale, vertices, listOf(listOf(a, b)))
            }
            val start = attach(shape, from, vertices.first(), gap, fromLook)
            val end = attach(shape, to, vertices.last(), gap, toLook)
            val nodes = listOf(start) + vertices + listOf(end)
            val pieces = if (shape == ConnectionShape.CURVED) curvePieces(nodes) else elbowPieces(nodes, CORNER_RADIUS * scale)
            return ConnectionRoute(shape, from, to, scale, vertices, pieces)
        }

        /** Bend points (relative, as stored) of [preset] between two card frames in board units; null = none. */
        fun presetPoints(preset: ConnectionPreset, from: Rect, to: Rect): List<ConnectionPoint>? {
            val a = center(from)
            val b = center(to)
            val vertices: List<ConnectionPoint> = when (preset) {
                // Automatic bends: they are computed again whenever the cards move.
                ConnectionPreset.STRAIGHT, ConnectionPreset.CURVE_C, ConnectionPreset.ELBOW_Z -> emptyList()
                ConnectionPreset.CURVE_S -> {
                    val (s, e) = straightSegment(from, to, GAP) ?: return null
                    val l = dist(s, e)
                    val off = max(l, 60.0) * 0.25
                    val nx = (e.y - s.y) / l * off
                    val ny = -(e.x - s.x) / l * off
                    val p = lerp(s, e, 0.3)
                    val q = lerp(s, e, 0.7)
                    listOf(ConnectionPoint(p.x + nx, p.y + ny), ConnectionPoint(q.x - nx, q.y - ny))
                }
                ConnectionPreset.CURVE_U, ConnectionPreset.ELBOW_U ->
                    if (abs(b.x - a.x) >= abs(b.y - a.y)) {
                        val y = max(from.maxY, to.maxY) + U_MARGIN
                        listOf(ConnectionPoint(a.x, y), ConnectionPoint(b.x, y))
                    } else {
                        val x = max(from.maxX, to.maxX) + U_MARGIN
                        listOf(ConnectionPoint(x, a.y), ConnectionPoint(x, b.y))
                    }
                ConnectionPreset.ELBOW_L -> {
                    val corner = ConnectionPoint(b.x, a.y)
                    val other = ConnectionPoint(a.x, b.y)
                    if (isOutside(corner, from) && isOutside(corner, to)) listOf(corner)
                    else if (isOutside(other, from) && isOutside(other, to)) listOf(other)
                    else emptyList()
                }
            }
            return if (vertices.isEmpty()) null else relative(vertices, from, to, 1.0)
        }

        // MARK: Geometry

        private fun relative(points: List<ConnectionPoint>, from: Rect, to: Rect, scale: Double): List<ConnectionPoint> {
            val mid = middle(from, to)
            return points.map { ConnectionPoint(rounded((it.x - mid.x) / scale), rounded((it.y - mid.y) / scale)) }
        }

        /** To half a board unit: the midpoint of two centers often falls on one. */
        private fun rounded(v: Double): Double = kotlin.math.floor(v * 2 + 0.5) / 2

        private fun center(r: Rect) = ConnectionPoint(r.x + r.w / 2, r.y + r.h / 2)

        private fun middle(from: Rect, to: Rect) = lerp(center(from), center(to), 0.5)

        private fun lerp(a: ConnectionPoint, b: ConnectionPoint, t: Double) = ConnectionPoint(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t)

        private fun dist(a: ConnectionPoint, b: ConnectionPoint): Double {
            val dx = b.x - a.x
            val dy = b.y - a.y
            return sqrt(dx * dx + dy * dy)
        }

        private fun lengthOf(line: List<ConnectionPoint>): Double {
            var l = 0.0
            for (i in 1 until line.size) l += dist(line[i - 1], line[i])
            return l
        }

        private fun pointAlong(line: List<ConnectionPoint>, distance: Double): ConnectionPoint {
            var left = distance
            for (i in 1 until line.size) {
                val d = dist(line[i - 1], line[i])
                if (d > 0 && left <= d) return lerp(line[i - 1], line[i], left / d)
                left -= d
            }
            return line.last()
        }

        private fun segmentDistance(x: Double, y: Double, a: ConnectionPoint, b: ConnectionPoint): Double {
            val dx = b.x - a.x
            val dy = b.y - a.y
            val l2 = dx * dx + dy * dy
            val t = if (l2 > 0) max(0.0, min(1.0, ((x - a.x) * dx + (y - a.y) * dy) / l2)) else 0.0
            return dist(ConnectionPoint(x, y), ConnectionPoint(a.x + t * dx, a.y + t * dy))
        }

        private fun snapped(v: Double, targets: List<Double>, snap: Double): Double {
            var best = v
            var gap = snap
            for (t in targets) if (abs(t - v) <= gap) { best = t; gap = abs(t - v) }
            return best
        }

        private fun isOutside(p: ConnectionPoint, r: Rect) = p.x < r.x || p.x > r.maxX || p.y < r.y || p.y > r.maxY

        /** Where the ray from the center of [r] toward [target] leaves it, pushed [gap] further. */
        private fun borderPoint(r: Rect, target: ConnectionPoint, gap: Double, look: ElementLook?): ConnectionPoint {
            val c = center(r)
            val dx = target.x - c.x
            val dy = target.y - c.y
            val l = sqrt(dx * dx + dy * dy)
            if (l <= 0) return c
            val tx = if (dx == 0.0) Double.POSITIVE_INFINITY else r.w / 2 / abs(dx)
            val ty = if (dy == 0.0) Double.POSITIVE_INFINITY else r.h / 2 / abs(dy)
            val t = min(tx, ty)
            val border = outlinePoint(look, r, ConnectionPoint(c.x + dx * t, c.y + dy * t), c)
            return ConnectionPoint(border.x + dx / l * gap, border.y + dy / l * gap)
        }

        /** Where the segment from [outer] (on the border of [r]) to [inner] enters the outline of [look]; [outer] when [inner] is outside. */
        private fun outlinePoint(look: ElementLook?, r: Rect, outer: ConnectionPoint, inner: ConnectionPoint): ConnectionPoint {
            if (look == null || !look.hasOwnBorder) return outer
            val c = center(r)
            fun inside(p: ConnectionPoint) = look.contains(p.x - c.x, p.y - c.y, r.w, r.h)
            if (!inside(inner)) return outer
            var out = 0.0
            var into = 1.0
            repeat(30) {
                val m = (out + into) / 2
                if (inside(lerp(outer, inner, m))) into = m else out = m
            }
            return lerp(outer, inner, into)
        }

        /** End of the arrow at [r] when its first bend is [p]. An elbow leaves the side facing the bend at a right angle. */
        private fun attach(shape: ConnectionShape, r: Rect, p: ConnectionPoint, gap: Double, look: ElementLook?): ConnectionPoint {
            if (shape == ConnectionShape.ELBOW) {
                val c = center(r)
                if (p.x >= r.x && p.x <= r.maxX) {
                    if (p.y < r.y) return ConnectionPoint(p.x, outlinePoint(look, r, ConnectionPoint(p.x, r.y), ConnectionPoint(p.x, c.y)).y - gap)
                    if (p.y > r.maxY) return ConnectionPoint(p.x, outlinePoint(look, r, ConnectionPoint(p.x, r.maxY), ConnectionPoint(p.x, c.y)).y + gap)
                } else if (p.y >= r.y && p.y <= r.maxY) {
                    val left = p.x < r.x
                    val side = outlinePoint(look, r, ConnectionPoint(if (left) r.x else r.maxX, p.y), ConnectionPoint(c.x, p.y)).x
                    return ConnectionPoint(if (left) side - gap else side + gap, p.y)
                }
            }
            return borderPoint(r, p, gap, look)
        }

        /** Segment between the borders along the line joining the centers; null when the cards overlap. */
        private fun straightSegment(
            from: Rect, to: Rect, gap: Double, fromLook: ElementLook? = null, toLook: ElementLook? = null,
        ): Pair<ConnectionPoint, ConnectionPoint>? {
            val a = center(from)
            val b = center(to)
            if (dist(a, b) <= 1) return null
            val start = borderPoint(from, b, gap, fromLook)
            val end = borderPoint(to, a, gap, toLook)
            // When the frames overlap the border points cross.
            if ((end.x - start.x) * (b.x - a.x) + (end.y - start.y) * (b.y - a.y) <= 2) return null
            return start to end
        }

        /** Automatic bend of a curve (C): halfway, to the left of the arrow's direction (above, left to right). */
        private fun arcVertices(from: Rect, to: Rect, gap: Double, fromLook: ElementLook?, toLook: ElementLook?): List<ConnectionPoint> {
            val (s, e) = straightSegment(from, to, gap, fromLook, toLook) ?: return emptyList()
            val m = lerp(s, e, 0.5)
            return listOf(ConnectionPoint(m.x + (e.y - s.y) * 0.25, m.y - (e.x - s.x) * 0.25))
        }

        /** Automatic corners of an elbow (Z): halfway between the facing sides; none when the cards are aligned. */
        private fun stepVertices(from: Rect, to: Rect, scale: Double): List<ConnectionPoint> {
            val a = center(from)
            val b = center(to)
            val gapX = max(to.x - from.maxX, from.x - to.maxX)
            val gapY = max(to.y - from.maxY, from.y - to.maxY)
            val room = 12 * scale
            if (gapX >= gapY) {
                if (gapX < room || abs(b.y - a.y) < scale) return emptyList()
                val x = if (b.x > a.x) (from.maxX + to.x) / 2 else (to.maxX + from.x) / 2
                return listOf(ConnectionPoint(x, a.y), ConnectionPoint(x, b.y))
            }
            if (gapY < room || abs(b.x - a.x) < scale) return emptyList()
            val y = if (b.y > a.y) (from.maxY + to.y) / 2 else (to.maxY + from.y) / 2
            return listOf(ConnectionPoint(a.x, y), ConnectionPoint(b.x, y))
        }

        /** Smooth curve through [nodes]: cubic stretches whose tangent at each inner node bisects its two stretches. */
        private fun curvePieces(nodes: List<ConnectionPoint>): List<List<ConnectionPoint>> {
            val last = nodes.size - 1
            fun tangent(i: Int): ConnectionPoint {
                val before = dist(nodes[i - 1], nodes[i])
                val after = dist(nodes[i], nodes[i + 1])
                if (before <= 0 || after <= 0) return ConnectionPoint(0.0, 0.0)
                val x = (nodes[i].x - nodes[i - 1].x) / before + (nodes[i + 1].x - nodes[i].x) / after
                val y = (nodes[i].y - nodes[i - 1].y) / before + (nodes[i + 1].y - nodes[i].y) / after
                val l = sqrt(x * x + y * y)
                return if (l <= 1e-9) ConnectionPoint(0.0, 0.0) else ConnectionPoint(x / l, y / l)
            }
            return (0 until last).map { i ->
                val p = nodes[i]
                val q = nodes[i + 1]
                val reach = dist(p, q) * 0.38
                val out = if (i > 0) tangent(i) else null
                val into = if (i + 1 < last) tangent(i + 1) else null
                var c1 = out?.let { ConnectionPoint(p.x + it.x * reach, p.y + it.y * reach) }
                var c2 = into?.let { ConnectionPoint(q.x - it.x * reach, q.y - it.y * reach) }
                // The ends have no direction of their own: they aim at the other control point.
                if (c1 == null) c1 = lerp(p, c2 ?: q, 0.5)
                if (c2 == null) c2 = lerp(q, c1, 0.5)
                (0..CURVE_STEPS).map { k ->
                    val t = k.toDouble() / CURVE_STEPS
                    val u = 1 - t
                    ConnectionPoint(
                        u * u * u * p.x + 3 * u * u * t * c1.x + 3 * u * t * t * c2.x + t * t * t * q.x,
                        u * u * u * p.y + 3 * u * u * t * c1.y + 3 * u * t * t * c2.y + t * t * t * q.y,
                    )
                }
            }
        }

        /** Straight stretches through [nodes] with rounded corners; each corner is split between its two stretches. */
        private fun elbowPieces(nodes: List<ConnectionPoint>, radius: Double): List<List<ConnectionPoint>> {
            val pieces = mutableListOf<List<ConnectionPoint>>()
            var piece = mutableListOf(nodes[0])
            for (i in 1 until nodes.size - 1) {
                val v = nodes[i]
                val before = dist(nodes[i - 1], v)
                val after = dist(v, nodes[i + 1])
                val r = min(radius, min(before, after) / 2)
                if (r <= 0) {
                    piece.add(v)
                    pieces.add(piece)
                    piece = mutableListOf(v)
                    continue
                }
                val p = lerp(v, nodes[i - 1], r / before)
                val q = lerp(v, nodes[i + 1], r / after)
                for (k in 0..CORNER_STEPS) {
                    val t = k.toDouble() / CORNER_STEPS
                    val u = 1 - t
                    val c = ConnectionPoint(u * u * p.x + 2 * u * t * v.x + t * t * q.x, u * u * p.y + 2 * u * t * v.y + t * t * q.y)
                    piece.add(c)
                    if (k == CORNER_STEPS / 2) {
                        pieces.add(piece)
                        piece = mutableListOf(c)
                    }
                }
            }
            piece.add(nodes.last())
            pieces.add(piece)
            return pieces
        }
    }
}
