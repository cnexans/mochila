package dev.lecturas.core

/** Mirrors OfflineOrganization in LecturasCore. Only applied on first import. */
data class OfflineOrganization(
    val category: String?, val tags: List<String>, val title: String?, val author: String?, val language: String?,
) {
    companion object {
        internal fun repair(raw: String): String {
            if ('´' !in raw && '˜' !in raw) return raw
            var text = raw
            for ((base, accented) in "aeiouıAEIOU".zip("áéíóúíÁÉÍÓÚ")) text = text.replace("´$base", accented.toString())
            return text.replace("˜n", "ñ").replace("˜N", "Ñ")
        }

        private val separator = Regex("[^\\p{L}]+")
        private fun words(s: String) = TextKey.key(s).split(separator).filter { it.isNotEmpty() }
        private fun features(text: String): Map<String, Int> {
            val tokens = words(text)
            val counts = mutableMapOf<String, Int>()
            for (i in tokens.indices) {
                var term = ""
                for (j in i until minOf(i + 4, tokens.size)) {
                    term = if (j == i) tokens[j] else "$term ${tokens[j]}"
                    counts[term] = (counts[term] ?: 0) + 1
                }
            }
            return counts
        }

        fun subject(text: String): String? {
            val counts = features(repair(text.take(24000)))
            val ranked = subjectSeeds.map { (name, terms) ->
                name to terms.sumOf { term ->
                    val n = counts[term] ?: 0
                    if (n == 0) 0 else minOf(n, 5) + if (' ' in term) 5 else 1
                }
            }.sortedByDescending { it.second }
            return ranked[0].takeIf { it.second >= 6 && it.second - ranked[1].second >= 2 }?.first
        }

        fun predict(text: String, metadata: BookMetadata, pages: Int): OfflineOrganization {
            val lines = repair(text.take(24000)).lines().filter(String::isNotEmpty).map(TextKey::collapse)
            val heading = lines.take(12).firstOrNull { line ->
                val w = words(line)
                line.length in 5..120 && w.size in 2..16 && '@' !in line && "://" !in line && !line.endsWith(".") &&
                    w.first() !in listOf("universidad", "facultad", "departamento", "escuela", "por", "prof", "by", "copyright", "profesor", "autor", "isbn")
            }
            val author = lines.take(15).firstNotNullOfOrNull { line ->
                if (':' in line && TextKey.key(line.substringBefore(':')) in listOf("autor", "autora", "author", "autores", "authors"))
                    TextKey.collapse(line.substringAfter(':')).takeIf(String::isNotEmpty) else null
            }
            val body = features(lines.joinToString(" "))
            val lead = features(metadata.title + " " + lines.take(3).joinToString(" "))
            val scores = offlineSeeds.mapNotNull { (label, terms) ->
                var score = 0
                for (term in terms) {
                    val n = body[term] ?: 0
                    val head = term in lead
                    if (n > 0 || head) score += (if (head) 4 else 0) + minOf(n, 3) + (if (' ' in term) 4 else 0)
                }
                if (label == "@guias-practicas" && listOf("t p", "tp", "trabajo practico", "guia practica").any { it in lead }) score += 12
                if (label == "@apuntes" && "nota de clase" in body) score += 12
                if (label == "@papers" && pages > 100) score /= 3
                if (label == "@libros-de-texto" && pages < 60) score /= 4
                if (label == "@ejercicios" && pages > 90) score /= 4
                if (score >= 4) label to score else null
            }.sortedWith(compareByDescending<Pair<String, Int>> { it.second }.thenBy { it.first })
            val classes = scores.filter { it.first.startsWith("@") }
            val category = classes.firstOrNull()?.takeIf {
                it.second >= 5 && it.second > (classes.getOrNull(1)?.second ?: 0)
            }?.first?.drop(1)
            val tags = scores.filterNot { it.first.startsWith("@") }.take(3).map { it.first }
            val langs = listOf("es" to "de el la que los las para una del", "en" to "the of and to for is with are this",
                "fr" to "les des est une dans pour avec sur du").map { (lang, terms) ->
                lang to terms.split(' ').sumOf { body[it] ?: 0 }
            }.sortedByDescending { it.second }
            return OfflineOrganization(category, tags, heading, author,
                langs.first().first.takeIf { langs.first().second >= langs[1].second + 4 })
        }
    }
}

fun Library.topicSample(book: Book): String {
    val rows = db.query(
        "SELECT substr(text,1,2400) AS sample FROM page_text WHERE book_id = ? " +
            "AND (unit < 5 OR unit % ? = 0) AND length(trim(text)) >= 20 ORDER BY unit LIMIT 10",
        book.id, maxOf(1, book.textUnitsDone / 7),
    )
    return OfflineOrganization.repair(rows.joinToString("\n") { it.string("sample").orEmpty() })
}

fun Library.indexedSubject(book: Book) = OfflineOrganization.subject(topicSample(book))
