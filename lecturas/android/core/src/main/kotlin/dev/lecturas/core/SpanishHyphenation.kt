package dev.lecturas.core

import java.text.Normalizer

/**
 * Where a long cover-title word may be broken with «-»: Spanish syllable boundaries (review round 2; the Swift
 * `SpanishHyphenation` documents the rules). Same results as Swift, pinned by `covers/layout.json`
 * (`cover.hyphenation`).
 */
object SpanishHyphenation {
    private val inseparable = setOf("pl", "pr", "bl", "br", "cl", "cr", "dr", "fl", "fr", "gl", "gr", "kl", "kr", "tr", "ch", "ll", "rr")
    private val vowels = setOf('a', 'e', 'i', 'o', 'u')

    /** The folded base letter of a cluster: «a»…«z», «ñ», or null (not a Latin letter). */
    internal fun base(cluster: String): Char? {
        if (cluster.isEmpty()) return null
        val first = String(Character.toChars(cluster.codePointAt(0)))
        val lower = first.lowercase()
        if (lower == "ñ") return 'ñ'
        val folded = Normalizer.normalize(lower, Normalizer.Form.NFD)
        if (folded.isEmpty()) return null
        val c = folded[0]
        return if (c in 'a'..'z') c else null
    }

    private fun isLetterCluster(c: String) = c.isNotEmpty() && Character.isAlphabetic(c.codePointAt(0))
    private fun isDigitCluster(c: String) = c.isNotEmpty() && Character.getType(c.codePointAt(0)) == Character.DECIMAL_DIGIT_NUMBER.toInt()

    /** The cluster indices `k` (break before cluster k) allowed in `clusters`, ascending. */
    fun breaks(clusters: List<String>): List<Int> {
        if (clusters.any { (isLetterCluster(it) && base(it) == null) || isDigitCluster(it) }) return emptyList()
        val out = ArrayList<Int>()
        var runStart = 0
        for (i in 0..clusters.size) {
            if (i == clusters.size || !isLetterCluster(clusters[i])) {
                out += run(clusters.subList(runStart, i).mapNotNull(::base), runStart)
                runStart = i + 1
            }
        }
        return out.filter { it >= 3 && clusters.size - it >= 2 }
    }

    private fun run(letters: List<Char>, offset: Int): List<Int> {
        val n = letters.size
        if (n < 2) return emptyList()
        val isVowel = BooleanArray(n) { letters[it] in vowels }
        for (k in 0 until n) if (letters[k] == 'y') isVowel[k] = !(k + 1 < n && letters[k + 1] in vowels)
        val out = ArrayList<Int>()
        var k = 0
        var seenVowel = false
        while (k < n) {
            if (isVowel[k]) { seenVowel = true; k++; continue }
            val start = k
            while (k < n && !isVowel[k]) k++
            if (!seenVowel || k >= n) continue
            fun pair(a: Int) = "${letters[a]}${letters[a + 1]}" in inseparable
            val at = when (k - start) {
                1 -> start
                2 -> if (pair(start)) start else start + 1
                else -> if (pair(k - 2)) k - 2 else k - 1
            }
            out += offset + at
        }
        return out
    }
}
