package dev.lienzo.core

import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

enum class LayoutMode(override val raw: String) : RawEnum {
    GRID("grid"), TREE("tree"), CLUSTER("cluster");

    companion object {
        fun from(raw: String?): LayoutMode? = entries.firstOrNull { it.raw == raw }
    }
}

/** Swift `Double.rounded()` (to nearest, ties away from zero). */
internal fun swiftRound(d: Double): Double {
    if (!d.isFinite()) return d
    val a = Math.abs(d)
    val f = Math.floor(a)
    val r = if (a - f >= 0.5) f + 1 else f
    return if (d < 0) -r else r
}

/** Pure layout algorithms over card sizes (port of `LayoutEngine`); positions are relative to (0, 0). */
object LayoutEngine {
    data class Node(val id: String, val w: Double, val h: Double, val color: ItemColor? = null)

    const val GAP = 40.0
    const val LAYER_GAP = 100.0
    const val GROUP_GAP = 120.0

    /** Rows left to right, wrapping at `rowWidth`. */
    fun grid(nodes: List<Node>, rowWidth: Double = Geometry.MIN_ROW_WIDTH): LinkedHashMap<String, Point> {
        val result = LinkedHashMap<String, Point>()
        var x = 0.0
        var y = 0.0
        var rowH = 0.0
        for (n in nodes) {
            if (x > 0 && x + n.w > rowWidth) {
                x = 0.0; y += rowH + GAP; rowH = 0.0
            }
            result[n.id] = Point(x, y)
            x += n.w + GAP
            rowH = max(rowH, n.h)
        }
        return result
    }

    /** Layered left-to-right tree over the edges (BFS spanning forest; parents centered on their children). */
    fun tree(nodes: List<Node>, edges: List<Pair<String, String>>): LinkedHashMap<String, Point> {
        val byId = LinkedHashMap<String, Node>().also { m -> for (n in nodes) m[n.id] = n }
        val children = HashMap<String, MutableList<String>>()
        val indegree = HashMap<String, Int>()
        for ((f, t) in edges) {
            if (f !in byId || t !in byId || f == t) continue
            children.getOrPut(f) { ArrayList() }.add(t)
            indegree[t] = (indegree[t] ?: 0) + 1
        }
        val layer = HashMap<String, Int>()
        val treeChildren = HashMap<String, MutableList<String>>()
        val roots = ArrayList<String>()
        fun bfs(root: String) {
            layer[root] = 0
            roots.add(root)
            val queue = ArrayList<String>()
            queue.add(root)
            var head = 0
            while (head < queue.size) {
                val n = queue[head++]
                for (c in children[n] ?: emptyList<String>()) {
                    if (c in layer) continue
                    layer[c] = layer.getValue(n) + 1
                    treeChildren.getOrPut(n) { ArrayList() }.add(c)
                    queue.add(c)
                }
            }
        }
        for (n in nodes) if ((indegree[n.id] ?: 0) == 0 && n.id !in layer) bfs(n.id)
        for (n in nodes) if (n.id !in layer) bfs(n.id)
        val maxLayer = layer.values.maxOrNull() ?: 0
        val layerWidth = DoubleArray(maxLayer + 1)
        for (n in nodes) {
            val l = layer.getValue(n.id)
            layerWidth[l] = max(layerWidth[l], n.w)
        }
        val layerX = DoubleArray(maxLayer + 1)
        for (l in 1..maxLayer) layerX[l] = layerX[l - 1] + layerWidth[l - 1] + LAYER_GAP
        val result = LinkedHashMap<String, Point>()
        var cursor = 0.0
        fun place(id: String): Pair<Double, Double> {
            val n = byId.getValue(id)
            val x = layerX[layer.getValue(id)]
            val kids = treeChildren[id] ?: emptyList<String>()
            if (kids.isEmpty()) {
                result[id] = Point(x, cursor)
                cursor += n.h + GAP
                return Pair(cursor - n.h - GAP, cursor - GAP)
            }
            var top = Double.MAX_VALUE
            var bottom = -Double.MAX_VALUE
            for (k in kids) {
                val span = place(k)
                top = min(top, span.first); bottom = max(bottom, span.second)
            }
            val y = max(top, (top + bottom) / 2 - n.h / 2)
            result[id] = Point(x, y)
            cursor = max(cursor, y + n.h + GAP)
            return Pair(min(top, y), max(bottom, y + n.h))
        }
        for (r in roots) {
            place(r)
            cursor += GAP
        }
        return result
    }

    /** Groups by color (yellow, green, blue, red, purple, white, none), each a square-ish grid. */
    fun cluster(nodes: List<Node>): LinkedHashMap<String, Point> {
        val order = listOf(ItemColor.YELLOW, ItemColor.GREEN, ItemColor.BLUE, ItemColor.RED, ItemColor.PURPLE, ItemColor.WHITE, null)
        val result = LinkedHashMap<String, Point>()
        var offsetX = 0.0
        for (color in order) {
            val group = nodes.filter { it.color == color }
            if (group.isEmpty()) continue
            val cols = max(1, ceil(sqrt(group.size.toDouble())).toInt())
            val maxW = group.maxOfOrNull { it.w } ?: 0.0
            val width = cols.toDouble() * (maxW + GAP) - GAP
            val local = grid(group, rowWidth = width + 1)
            for ((id, p) in local) result[id] = Point(p.x + offsetX, p.y)
            offsetX += width + GROUP_GAP
        }
        return result
    }
}
