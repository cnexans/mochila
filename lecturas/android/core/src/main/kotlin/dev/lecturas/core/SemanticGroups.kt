package dev.lecturas.core

import kotlin.math.sqrt

/** Spherical K-means with stable seeds and closest examples first, as on Apple. */
class SemanticGroups(input: Map<String, DoubleArray>) {
    private val ids = input.keys.sorted()
    private val dimensions = input.values.firstOrNull()?.size ?: 0
    private val vectors = ids.map { id ->
        val v = input.getValue(id)
        require(v.size == dimensions)
        requireNotNull(unit(v))
    }
    val maximum = minOf(32, ids.size)
    val recommended = minOf(maximum, maxOf(2, sqrt(2.0 * maximum).toInt()))

    private fun dot(a: DoubleArray, b: DoubleArray): Double {
        var result = 0.0
        for (i in a.indices) result += a[i] * b[i]
        return result
    }

    private fun unit(v: DoubleArray): DoubleArray? {
        val norm = sqrt(dot(v, v))
        if (!norm.isFinite() || norm == 0.0) return null
        return DoubleArray(v.size) { v[it] / norm }
    }

    private fun center(members: List<Int>): DoubleArray {
        val sum = DoubleArray(dimensions)
        for (i in members) for (j in sum.indices) sum[j] += vectors[i][j]
        return unit(sum) ?: vectors[members.first()]
    }

    fun groups(count: Int, checkActive: () -> Unit = {}): List<List<String>> {
        if (ids.isEmpty()) return emptyList()
        val mean = center(ids.indices.toList())
        val priority = DoubleArray(ids.size) { 1 + dot(vectors[it], mean) }
        var centers = mutableListOf<DoubleArray>()
        for (seed in 0 until count.coerceIn(1, maximum)) {
            checkActive()
            val i = ids.indices.maxBy { priority[it] }
            if (priority[i] <= 1e-9) break
            centers.add(vectors[i])
            for (j in ids.indices) {
                val distance = 1 - dot(vectors[j], vectors[i])
                priority[j] = if (seed == 0) distance else minOf(priority[j], distance)
            }
        }
        var previous = emptyList<List<Int>>()
        for (round in 0 until 20) {
            checkActive()
            val bins = List(centers.size) { mutableListOf<Int>() }
            for (i in ids.indices) {
                val best = centers.indices.maxBy { dot(vectors[i], centers[it]) }
                bins[best].add(i)
            }
            val groups = bins.filter { it.isNotEmpty() }
            if (groups == previous) break
            previous = groups
            centers = groups.mapTo(mutableListOf(), ::center)
        }
        return previous.mapIndexed { j, members ->
            members.sortedByDescending { dot(vectors[it], centers[j]) }.map { ids[it] }
        }
    }
}

/** Small types share a pool, never a larger type's centroids. */
data class TopicPool(val type: String?, val ids: Set<String>, val recommended: Int) {
    val maximum get() = minOf(32, ids.size)
    companion object {
        fun plan(types: Map<String, String>, books: String, minimum: Int = 12): List<TopicPool> {
            val result = mutableListOf<TopicPool>()
            val small = mutableSetOf<String>()
            fun pool(type: String?, ids: Set<String>): TopicPool {
                val k = sqrt(ids.size * if (type == books) 1.0 else 2.0).toInt()
                return TopicPool(type, ids, minOf(32, ids.size, maxOf(2, k, (ids.size * 2 + 10) / 11)))
            }
            for ((type, ids) in types.keys.groupBy { types.getValue(it) }.toSortedMap()) {
                if (ids.size >= minimum) result += pool(type, ids.toSet()) else small.addAll(ids)
            }
            if (small.isNotEmpty()) result += pool(small.map { types.getValue(it) }.distinct().singleOrNull(), small)
            return result
        }
    }
}
