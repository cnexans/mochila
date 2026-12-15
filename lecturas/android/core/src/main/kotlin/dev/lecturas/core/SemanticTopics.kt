package dev.lecturas.core

import kotlin.math.sqrt

/** Distributed text only. Topic labels are never features. */
object SemanticTopics {

    fun sample(title: String, text: String): String {
        val clean = buildString {
            var gap = false
            for (c in text) {
                if (c.isWhitespace()) {
                    gap = isNotEmpty()
                } else {
                    if (gap) append(' ')
                    append(c)
                    gap = false
                }
            }
        }
        val chars = clean.codePoints().toArray()
        val parts = if (chars.size <= 1225) clean else listOf(14, 31, 49, 69, 86).joinToString(" | ") {
            val start = chars.size * it / 100
            String(chars, start, minOf(245, chars.size - start))
        }
        val bytes = (if (parts.isEmpty()) title else "$title | $parts").toByteArray()
        return String(bytes, 0, minOf(bytes.size, 1596), Charsets.UTF_8)
    }

    fun examples(ids: List<String>) = if (ids.size <= 8) ids else (0..7).map { ids[it * (ids.size - 1) / 7] }

    private fun dot(a: DoubleArray, b: DoubleArray): Double {
        var sum = 0.0
        for (i in a.indices) sum += a[i] * b[i]
        return sum
    }

    private fun unit(v: DoubleArray): DoubleArray {
        val norm = sqrt(dot(v, v))
        return if (norm > 1e-12) DoubleArray(v.size) { v[it] / norm } else v
    }

    fun blend(title: DoubleArray, sample: DoubleArray): DoubleArray {
        require(title.size == sample.size)
        val a = unit(title)
        val b = unit(sample)
        return unit(DoubleArray(a.size) { 0.75 * a[it] + 0.25 * b[it] })
    }

    data class Result(val groups: List<List<String>>, val pending: Set<String>)

    fun cluster(input: Map<String, DoubleArray>, count: Int, checkActive: () -> Unit = {}): Result {
        val ids = input.keys.sorted()
        val n = ids.size
        if (n == 0) return Result(emptyList(), emptySet())
        if (n == 1) return Result(listOf(ids), ids.toSet())
        val vectors = ids.map { unit(input.getValue(it)) }
        val mean = DoubleArray(vectors.first().size)
        for (v in vectors) for (j in mean.indices) mean[j] += v[j] / n
        val x = vectors.map { v -> unit(DoubleArray(mean.size) { v[it] - mean[it] }) }
        if (x.all { dot(it, it) < 1e-12 }) return Result(listOf(ids), emptySet())
        if (n > 512) {
            val groups = SemanticGroups(ids.zip(x).toMap()).groups(count, checkActive)
            return Result(groups, groups.filter { it.size == 1 }.flatten().toSet())
        }
        val sim = Array(n) { DoubleArray(n) { Double.NEGATIVE_INFINITY } }
        for (i in ids.indices) {
            checkActive()
            for (j in 0 until i) {
                sim[i][j] = dot(x[i], x[j])
                sim[j][i] = sim[i][j]
            }
        }
        val peers = ids.indices.map { i ->
            ids.indices.filter { it != i }.sortedByDescending { sim[i][it] }.take(3)
        }
        val bins = ids.indices.map { mutableListOf(it) }
        val active = ids.indices.toMutableList()
        while (active.size > count.coerceIn(1, 32)) {
            checkActive()
            var best = Double.NEGATIVE_INFINITY
            var a = 0
            var b = 0
            for (i in active) for (j in active) if (j > i && sim[i][j] > best) {
                best = sim[i][j]
                a = i
                b = j
            }
            val left = bins[a].size
            val right = bins[b].size
            active.remove(b)
            for (j in active) if (j != a) {
                sim[a][j] = (sim[a][j] * left + sim[b][j] * right) / (left + right)
                sim[j][a] = sim[a][j]
            }
            bins[a].addAll(bins[b])
        }
        val pending = mutableSetOf<String>()
        val groups = active.map { index ->
            val members = bins[index]
            val set = members.toSet()
            val sum = DoubleArray(mean.size)
            for (i in members) {
                if (peers[i].none { it in set }) pending.add(ids[i])
                for (j in sum.indices) sum[j] += x[i][j]
            }
            members.sortedByDescending { dot(x[it], sum) }.map { ids[it] }
        }
        return Result(groups, pending)
    }
}
