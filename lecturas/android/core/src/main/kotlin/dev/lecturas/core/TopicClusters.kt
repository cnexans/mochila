package dev.lecturas.core

import kotlin.math.sqrt

/** Spherical K-means on a bounded neighborhood. Only a consensus can contribute tags. */
internal object TopicClusters {
    private fun normalize(v: Map<String, Double>): Map<String, Double> {
        val length = sqrt(v.values.sumOf { it * it })
        return if (length == 0.0) emptyMap() else v.mapValues { it.value / length }
    }

    private fun vector(text: String) = normalize(TextKey.key(text).split(Regex("[^\\p{L}]+"))
        .filter { it.length >= 5 }.groupingBy { it }.eachCount().mapValues { it.value.toDouble() })

    private fun similarity(x: Map<String, Double>, y: Map<String, Double>) =
        x.entries.sumOf { it.value * (y[it.key] ?: 0.0) }

    fun infer(title: String, examples: List<Pair<String, List<String>>>): List<String> {
        val query = vector(title)
        if (query.isEmpty()) return emptyList()
        val rows = examples.map { vector(it.first) to it.second }
            .filter { it.second.isNotEmpty() && similarity(query, it.first) > 0.12 }
        if (rows.size < 2) return emptyList()
        val k = minOf(6, sqrt(rows.size.toDouble()).toInt())
        val centers = MutableList(k) { rows[it * rows.size / k].first }
        fun nearest(v: Map<String, Double>): Int {
            var best = 0
            var score = -1.0
            for (i in centers.indices) {
                val s = similarity(v, centers[i])
                if (s > score + 1e-8) { best = i; score = s }
            }
            return best
        }
        repeat(5) {
            val sums = List(k) { mutableMapOf<String, Double>() }
            for ((v, _) in rows) {
                val sum = sums[nearest(v)]
                for ((key, value) in v) sum[key] = (sum[key] ?: 0.0) + value
            }
            for (i in centers.indices) if (sums[i].isNotEmpty()) centers[i] = normalize(sums[i])
        }
        val target = nearest(query)
        val matched = rows.filter { nearest(it.first) == target && similarity(it.first, query) >= 0.42 }
        return matched.flatMap { it.second.distinct() }.groupingBy { it }.eachCount()
            .filterValues { it >= maxOf(2, (2 * matched.size + 2) / 3) }.keys.sorted()
    }
}
