package dev.lecturas.core

import kotlin.math.ln
import kotlin.math.sqrt

private typealias Vector = Map<String, Double>

/** Sparse spherical K-means, matching LecturasCore.LibraryTopics. */
object LibraryTopics {
    private val separator = Regex("[^\\p{L}]+")
    private fun counts(text: String): Map<String, Int> {
        val result = mutableMapOf<String, Int>()
        fun add(term: String) { result[term] = (result[term] ?: 0) + 1 }
        var prev = ""
        var before = ""
        for (raw in text.split(separator)) {
            if (raw.isEmpty()) continue
            val word = raw.lowercase()
            if (word.length !in 3..28 || TextKey.key(word) in topicStopWords) {
                prev = ""
                before = ""
                continue
            }
            add(word)
            val usable = raw.first().isLowerCase() || raw.all { it.isUpperCase() }
            if (usable && prev.isNotEmpty() && prev != word) {
                add("$prev $word")
                if (before.isNotEmpty()) add("$before $prev $word")
            }
            before = prev
            prev = if (usable) word else ""
        }
        return result.filterValues { it >= 2 }
    }

    private fun dot(a: Vector, b: Vector) = a.entries.sumOf { (key, w) -> w * (b[key] ?: 0.0) }
    private fun unit(v: Vector): Vector {
        val norm = sqrt(dot(v, v))
        return if (norm > 0) v.mapValues { it.value / norm } else emptyMap()
    }

    class Corpus internal constructor(internal val ids: List<String>, internal val df: Map<String, Int>,
                                      internal val vectors: List<Vector>, internal val valid: List<Int>) {
        val recommended = sqrt(2.0 * valid.size).toInt().coerceIn(2, 32)
        val maximum = minOf(32, valid.size / 3)
    }

    fun discover(samples: Map<String, String>, evidence: MutableMap<String, String> = mutableMapOf(), cancelled: () -> Boolean = { false }) =
        analyze(prepare(samples, cancelled), null, evidence, cancelled = cancelled)

    fun prepare(samples: Map<String, String>, cancelled: () -> Boolean = { false }): Corpus {
        val ids = samples.keys.sorted()
        val rows = ids.map {
            if (cancelled()) return Corpus(emptyList(), emptyMap(), emptyList(), emptyList())
            counts(samples.getValue(it))
        }
        val df = rows.flatMap { it.keys }.groupingBy { it }.eachCount()
        val vectors = rows.map { row ->
            unit(row.filterKeys { df.getValue(it) in 2..maxOf(3, ids.size * 2 / 3) }.mapValues { (term, n) ->
                val idf = 1 + ln((ids.size + 1.0) / (df.getValue(term) + 1))
                (1 + ln(n.toDouble())) * idf * (if (' ' in term) 1.8 else 1.0)
            })
        }
        val valid = ids.indices.filter { vectors[it].isNotEmpty() }
        return Corpus(ids, df, vectors, valid)
    }

    fun analyze(corpus: Corpus, count: Int?, evidence: MutableMap<String, String> = mutableMapOf(),
                uncertain: MutableSet<String> = mutableSetOf(), cancelled: () -> Boolean = { false }): Map<String, String> {
        val valid = corpus.valid
        val vectors = corpus.vectors
        val ids = corpus.ids
        val df = corpus.df
        if (valid.size < 3) return emptyMap()
        fun sum(members: List<Int>): Vector {
            val result = mutableMapOf<String, Double>()
            for (i in members) for ((term, w) in vectors[i]) result[term] = (result[term] ?: 0.0) + w
            return result
        }
        val mean = unit(sum(valid))
        val density = vectors.map { sqrt(sqrt(dot(it, mean))) }
        val priority = density.toMutableList()
        val centers = mutableListOf<Vector>()
        val k = (count ?: corpus.recommended).coerceIn(2, 32)
        for (step in 0 until k) {
            val i = valid.maxBy { priority[it] }
            if (priority[i] <= 0.00001) break
            centers.add(vectors[i])
            for (j in valid) {
                val distance = 1 - dot(vectors[j], vectors[i])
                priority[j] = minOf(priority[j], density[j] * distance * distance)
            }
        }
        val assignments = IntArray(ids.size) { -1 }
        val scores = DoubleArray(ids.size)
        for (iteration in 0 until 15) {
            if (cancelled()) return emptyMap()
            var changed = false
            for (i in valid) {
                var high = -1.0
                var best = 0
                for (j in centers.indices) {
                    val score = dot(vectors[i], centers[j])
                    if (score > high + 1e-9) { best = j; high = score }
                }
                scores[i] = high
                if (assignments[i] != best) { assignments[i] = best; changed = true }
            }
            if (!changed) break
            for (j in centers.indices) centers[j] = unit(sum(valid.filter { assignments[it] == j }))
        }
        val output = mutableMapOf<String, String>()
        for (j in centers.indices) {
            val members = valid.filter { assignments[it] == j && (count != null || scores[it] >= 0.18) }
            if (members.isEmpty() || (count == null && members.size < 3)) continue
            val sum = sum(members)
            val normSquared = dot(sum, sum)
            val keywords = sum.keys.sortedWith(compareByDescending<String> { sum[it] }.thenBy { it }).take(8)
            val support = members.flatMap { vectors[it].keys }.groupingBy { it }.eachCount()
            val fallback = if (count == null) null else (keywords.firstOrNull { ' ' in it && support.getValue(it) >= 2 } ?: keywords.firstOrNull())
            val term = sum.keys.filter { ' ' in it && support.getValue(it) >= maxOf(3, members.size / 4) }
                .sorted().maxByOrNull {
                    sum.getValue(it) * sqrt(support.getValue(it).toDouble() / df.getValue(it)) *
                        (if (it.count { ch -> ch == ' ' } == 2) 1.6 else 1.0)
                } ?: fallback ?: continue
            evidence[term.replaceFirstChar { it.uppercase() }] = keywords.joinToString(", ")
            for (i in members) {
                val projection = dot(vectors[i], sum)
                val similarity = (projection - 1) / sqrt(maxOf(1.0, normSquared - 2 * projection + 1))
                val confident = members.size >= 3 && (similarity >= 0.32 ||
                    (' ' in term && term in vectors[i] && support.getValue(term) >= 3))
                if (confident || count != null) output[ids[i]] = term.replaceFirstChar { it.uppercase() }
                val sharesLabel = term in vectors[i] || term.split(" ").any { it in vectors[i] }
                if (count != null && (!confident || !sharesLabel)) uncertain.add(ids[i])
            }
        }
        return output
    }
}

object TopicNaming {
    suspend fun suggest(evidence: Map<String, String>, saved: Map<String, String>,
                        generate: suspend (String) -> String?): Map<String, String> {
        val terms = evidence.keys.sorted()
        val names = terms.associateWith { saved[it] ?: spanishTopicNames[it.lowercase()] ?: it }.toMutableMap()
        val pending = terms.filterNot { it in saved }
        for (batch in pending.chunked(6)) {
            val rows = batch.mapIndexed { i, term -> "$i|${names[term]}|${evidence[term]}" }.joinToString("\n")
            val answer = generate("Cada fila tiene índice, nombre de referencia y términos. Traduce o mejora el nombre en español conservando su significado, sin siglas aisladas. Devuelve solo líneas número|materia.\n$rows") ?: continue
            val candidates = mutableMapOf<Int, String>()
            for (line in answer.lines().filter { it.isNotBlank() }) {
                val parts = line.split('|').map { it.trim() }
                val i = parts.first().toIntOrNull()
                if (parts.size != 2 || i == null || i !in batch.indices || i in candidates) { candidates.clear(); break }
                candidates[i] = parts.last()
            }
            if (candidates.size != batch.size) continue
            for ((i, name) in candidates) {
                val known = spanishTopicNames[batch[i].lowercase()]
                if (known != null && !TextKey.key(name).contains(TextKey.key(known))) continue
                if (name.length <= 60 && name.any { it.isLowerCase() } && name.split(" ").filter { it.isNotEmpty() }.size in 2..7)
                    names[batch[i]] = name
            }
        }
        if (terms.size < 2 || pending.isEmpty()) return names
        val rows = terms.mapIndexed { i, term -> "$i|$term|${names[term]}" }.joinToString("\n")
        val answer = generate("Cada fila contiene número, término original y materia propuesta. Une solo traducciones o sinónimos exactos. Devuelve índices origen|destino por línea o NINGUNO.\n$rows") ?: return names
        val lines = answer.lines().filter { it.isNotBlank() }
        if (lines.size > maxOf(1, terms.size / 3)) return names
        val used = mutableSetOf<Int>()
        val pairs = lines.map { line ->
            val pair = line.split('|').map { it.trim().toIntOrNull() }
            if (pair.size != 2) return names
            val i = pair.first() ?: return names
            val j = pair.last() ?: return names
            if (i !in terms.indices || j !in terms.indices || !used.add(i) || !used.add(j)) return names
            terms[i] to terms[j]
        }
        for ((source, target) in pairs) {
            if (source in saved || source.lowercase() in spanishTopicNames) continue
            fun keywords(term: String) = TextKey.key(names.getValue(term)).split(" ").filter { it.length > 3 }.toSet()
            if (keywords(source).intersect(keywords(target)).isNotEmpty()) names[source] = names.getValue(target)
        }
        return names
    }
}
