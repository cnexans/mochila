package dev.lienzo.core

import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

/** Axis-aligned rectangle in board coordinates. */
data class Rect(val x: Double, val y: Double, val w: Double, val h: Double) : JsonEncodable {
    val maxX: Double get() = x + w
    val maxY: Double get() = y + h

    fun inset(d: Double) = Rect(x - d, y - d, w + 2 * d, h + 2 * d)

    fun intersects(o: Rect): Boolean = x < o.maxX && o.x < maxX && y < o.maxY && o.y < maxY

    fun union(o: Rect): Rect {
        val nx = min(x, o.x)
        val ny = min(y, o.y)
        return Rect(nx, ny, max(maxX, o.maxX) - nx, max(maxY, o.maxY) - ny)
    }

    override fun toJson() = jsonObject("x" to x, "y" to y, "w" to w, "h" to h)

    companion object {
        fun boundingBox(rects: List<Rect>): Rect? {
            if (rects.isEmpty()) return null
            var r = rects[0]
            for (i in 1 until rects.size) r = r.union(rects[i])
            return r
        }
    }
}

enum class PlacementDirection(override val raw: String) : RawEnum {
    RIGHT("right"), BELOW("below");

    companion object {
        fun from(raw: String?): PlacementDirection? = entries.firstOrNull { it.raw == raw }
    }
}

/** Where a new card goes. */
sealed class Placement {
    object Auto : Placement()
    data class At(val x: Double, val y: Double) : Placement()
    data class Near(val itemId: String, val direction: PlacementDirection) : Placement()
}

/** A point (x, y), used for placement results. */
data class Point(val x: Double, val y: Double)

/** Free-slot placement and column metrics (port of `Geometry`). */
object Geometry {
    const val NEAR_GAP = 60.0
    const val GRID_GAP = 40.0
    const val PADDING = 30.0
    const val MIN_ROW_WIDTH = 1400.0
    const val COLUMN_HEADER = 44.0
    const val COLUMN_SPACING = 8.0
    const val COLUMN_INSET = 12.0
    const val MAX_COORDINATE = 10_000_000.0
    const val MAX_SIZE = 1_000_000.0
    const val MAX_INTEGER_FIELD = 1_000_000_000.0
    internal const val MAX_GRID_COLUMNS = 2_000

    fun validateCoordinate(v: Double, name: String = "coordinate") {
        if (!v.isFinite() || abs(v) > MAX_COORDINATE) {
            throw LienzoException.invalid(
                "$name must be a finite number between -${MAX_COORDINATE.toLong()} and ${MAX_COORDINATE.toLong()} (got ${swiftDouble(v)})",
            )
        }
    }

    fun validateSize(v: Double, name: String) {
        if (!v.isFinite() || v <= 0 || v > MAX_SIZE) {
            throw LienzoException.invalid("$name must be positive and at most ${MAX_SIZE.toLong()} (got ${swiftDouble(v)})")
        }
    }

    fun columnInnerWidth(column: Item): Double = max(40.0, column.w - COLUMN_INSET * 2)

    /** Height of a card inside a column (images scale to the column's inner width). */
    fun childHeight(child: Item, column: Item): Double {
        val h = child.h
        if (child.kind == ItemKind.IMAGE && h != null && child.w > 0) return h * columnInnerWidth(column) / child.w
        return child.estimatedHeight
    }

    /** Column height: explicit `h`, else header + children + inset (at least 120). */
    fun columnHeight(column: Item, children: List<Item>): Double {
        column.h?.let { return it }
        val content = children.fold(0.0) { acc, c -> acc + childHeight(c, column) + COLUMN_SPACING }
        return max(120.0, COLUMN_HEADER + content + COLUMN_INSET)
    }

    /** Occupied rectangles of top-level cards (cards inside live columns are skipped), keyed by id, in input order. */
    fun frames(items: List<Item>): LinkedHashMap<String, Rect> {
        val children = HashMap<String, MutableList<Item>>()
        for (i in items) i.parentItemId?.let { children.getOrPut(it) { ArrayList() }.add(i) }
        val result = LinkedHashMap<String, Rect>()
        val ids = items.mapTo(HashSet()) { it.id }
        for (i in items) {
            val p = i.parentItemId
            if (p != null && p in ids) continue
            val h = if (i.kind == ItemKind.COLUMN) {
                columnHeight(i, (children[i.id] ?: emptyList<Item>()).sortedBy { it.sortIndex })
            } else i.estimatedHeight
            result[i.id] = Rect(i.x, i.y, i.w, h)
        }
        return result
    }

    data class ChildPosition(val id: String, val x: Double, val y: Double)

    /** Positions of a column's children (already sorted by `sortIndex`). */
    fun columnChildPositions(column: Item, children: List<Item>): List<ChildPosition> {
        var y = column.y + COLUMN_HEADER
        val result = ArrayList<ChildPosition>()
        for (c in children) {
            result.add(ChildPosition(c.id, column.x + COLUMN_INSET, y))
            y += childHeight(c, column) + COLUMN_SPACING
        }
        return result
    }

    internal fun overlaps(r: Rect, occupied: List<Rect>): Rect? {
        val padded = r.inset(PADDING)
        return occupied.firstOrNull { padded.intersects(it) }
    }

    /**
     * Free slot for a `w`×`h` card: next to `near` (to its right or below, sliding past obstacles), or the
     * first free grid cell scanning rows from the content's bounding box (below the content as fallback).
     */
    fun findSlot(w: Double, h: Double, occupied: List<Rect>, near: Rect? = null, direction: PlacementDirection = PlacementDirection.RIGHT): Point {
        if (near != null) {
            var cx = if (direction == PlacementDirection.RIGHT) near.maxX + NEAR_GAP else near.x
            var cy = if (direction == PlacementDirection.RIGHT) near.y else near.maxY + NEAR_GAP
            repeat(10_000) {
                val hit = overlaps(Rect(cx, cy, w, h), occupied) ?: return Point(cx, cy)
                if (direction == PlacementDirection.RIGHT) cy = max(cy + 1, hit.maxY + PADDING + 0.5)
                else cx = max(cx + 1, hit.maxX + PADDING + 0.5)
            }
            return Point(cx, cy)
        }
        val bbox = Rect.boundingBox(occupied) ?: return Point(0.0, 0.0)
        val cellW = w + GRID_GAP
        val cellH = h + GRID_GAP
        val rowWidth = max(MIN_ROW_WIDTH, bbox.w)
        // Clamped: a card with extreme coordinates must not make the scan explode (or trap).
        val cols = min(MAX_GRID_COLUMNS.toLong(), max(1L, clampToLong(floor(rowWidth / cellW)))).toInt()
        val below = Point(bbox.x, bbox.maxY + GRID_GAP + PADDING)
        // Bounded scan: past this many cells (sparse boards with far-away cards) go below the content.
        var budget = 20_000
        var row = 0
        while (true) {
            val y = bbox.y + row.toDouble() * cellH
            for (col in 0 until cols) {
                val x = bbox.x + col.toDouble() * cellW
                if (overlaps(Rect(x, y, w, h), occupied) == null) return Point(x, y)
                budget -= 1
                if (budget <= 0) return below
            }
            row += 1
            // Below the bounding box every cell is free; this terminates.
            if (y > bbox.maxY + cellH * 2) return below
        }
    }
}
