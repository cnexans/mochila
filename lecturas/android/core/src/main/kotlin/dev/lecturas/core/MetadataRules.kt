package dev.lecturas.core

import java.io.File
import java.nio.file.Files
import java.nio.file.StandardCopyOption

/** Normalization and validation of book metadata (docs/SPEC.md «Import pipeline» step 3; the ficha's validation). */
object MetadataRules {
    const val MAX_TITLE = 300
    const val MAX_AUTHOR = 300
    const val MAX_PUBLISHER = 200
    const val UNTITLED = "Sin título"
    val yearRange = 1000..2999

    fun clean(raw: String, max: Int): String {
        val s = TextKey.collapse(raw)
        if (TextKey.scalarCount(s) <= max) return s
        return TextKey.collapse(TextKey.prefix(s, max))
    }

    /** An author cleaned like `clean`, without leading or trailing `; , /` (Swift `cleanAuthor`). */
    fun cleanAuthor(raw: String): String {
        val seps = setOf(';', ',', '/', ' ')
        val s = TextKey.collapse(raw).trim { it in seps }
        return clean(s, MAX_AUTHOR)
    }

    fun year(y: Int?): Int? = y?.takeIf { it in yearRange }

    private fun isDigit(cp: Int) = cp in '0'.code..'9'.code

    /** The first four consecutive digits forming a year 1000–2999 (not part of a longer number). */
    fun yearIn(text: String): Int? {
        val s = TextKey.scalars(text)
        var i = 0
        while (i + 4 <= s.size) {
            var all = true
            for (k in i until i + 4) if (!isDigit(s[k])) { all = false; break }
            if (all && (i == 0 || !isDigit(s[i - 1])) && (i + 4 == s.size || !isDigit(s[i + 4]))) {
                val y = TextKey.fromScalars(s, i, i + 4).toInt()
                if (y in yearRange) return y
            }
            i++
        }
        return null
    }

    fun language(raw: String): String {
        val s = TextKey.collapse(raw).replace("_", "-").lowercase(java.util.Locale.ROOT)
        return if (isLanguage(s)) s else ""
    }

    private fun isAsciiLetter(c: Char) = c in 'a'..'z' || c in 'A'..'Z'

    fun isLanguage(s: String): Boolean {
        val parts = s.split("-")
        val first = parts.first()
        if (first.length !in 2..3 || !first.all(::isAsciiLetter)) return false
        return parts.drop(1).all { p -> p.length in 1..8 && p.all { isAsciiLetter(it) || it in '0'..'9' } }
    }

    fun editTitle(raw: String): String {
        val t = TextKey.collapse(raw)
        if (t.isEmpty()) throw Errors.invalid("El título no puede estar vacío")
        if (TextKey.scalarCount(t) > MAX_TITLE) throw Errors.invalid("El título no puede tener más de $MAX_TITLE caracteres")
        return t
    }

    fun editText(raw: String, max: Int, field: String): String {
        val t = TextKey.collapse(raw)
        if (TextKey.scalarCount(t) > max) throw Errors.invalid("$field no puede tener más de $max caracteres")
        return t
    }

    fun editYear(y: Int?): Int? {
        if (y == null) return null
        if (y !in yearRange) throw Errors.invalid("El año tiene que estar entre 1000 y 2999")
        return y
    }

    fun editLanguage(raw: String): String {
        val t = TextKey.collapse(raw)
        if (t.isEmpty()) return ""
        val l = language(t)
        if (l.isEmpty()) throw Errors.invalid("El idioma tiene que ser un código como «es» o «es-AR»")
        return l
    }
}

/** ISBN rules (docs/SPEC.md step 3, D8; pinned by `pure/metadata.json` `isbn.*`). */
object ISBN {
    const val BAD_CHARACTERS = "El ISBN solo puede tener números, guiones y X"
    const val BAD_CHECKSUM = "El ISBN no parece válido"

    fun normalize(raw: String): String? {
        val out = StringBuilder()
        var i = 0
        while (i < raw.length) {
            val cp = raw.codePointAt(i)
            i += Character.charCount(cp)
            when (cp) {
                in '0'.code..'9'.code -> out.appendCodePoint(cp)
                'x'.code, 'X'.code -> out.append('X')
                ' '.code, '-'.code, 0x2010, 0x2011, 0x2012, 0x2013, 0x00A0 -> {}
                else -> return null
            }
        }
        val x = out.indexOf("X")
        if (x >= 0 && x != out.length - 1) return null
        return out.toString()
    }

    fun isValid(digits: String): Boolean {
        val c = digits
        if (c.length == 10) {
            var sum = 0
            for ((i, u) in c.withIndex()) {
                val v = if (u == 'X') { if (i != 9) return false; 10 } else { if (u !in '0'..'9') return false; u - '0' }
                sum += v * (10 - i)
            }
            return sum % 11 == 0
        }
        if (c.length == 13) {
            var sum = 0
            for ((i, u) in c.withIndex()) {
                if (u !in '0'..'9') return false
                sum += (u - '0') * (if (i % 2 == 0) 1 else 3)
            }
            return sum % 10 == 0
        }
        return false
    }

    fun forImport(raw: String?): String {
        if (raw == null) return ""
        val n = normalize(raw) ?: return ""
        return if (isValid(n)) n else ""
    }

    data class EditResult(val isbn: String, val warning: String?)

    fun forEdit(raw: String): EditResult {
        val t = TextKey.collapse(raw)
        if (t.isEmpty()) return EditResult("", null)
        val n = normalize(t)
        if (n == null || n.isEmpty()) throw Errors.invalid(BAD_CHARACTERS)
        return EditResult(n, if (isValid(n)) null else BAD_CHECKSUM)
    }

    fun twins(isbn: String): List<String> {
        if (!isValid(isbn)) return emptyList()
        if (isbn.length == 10) {
            val body = "978" + isbn.substring(0, 9)
            return listOf(body + check13(body))
        }
        if (isbn.startsWith("978")) {
            val body = isbn.substring(3, 12)
            return listOf(body + check10(body))
        }
        return emptyList()
    }

    fun check13(twelve: String): Int {
        var sum = 0
        for ((i, ch) in twelve.withIndex()) sum += (ch.digitToIntOrNull() ?: 0) * (if (i % 2 == 0) 1 else 3)
        return (10 - sum % 10) % 10
    }

    fun check10(nine: String): String {
        var sum = 0
        for ((i, ch) in nine.withIndex()) sum += (ch.digitToIntOrNull() ?: 0) * (10 - i)
        val r = (11 - sum % 11) % 11
        return if (r == 10) "X" else r.toString()
    }

    private fun isDigit(cp: Int) = cp in '0'.code..'9'.code

    fun find(text: String): String? {
        val s = TextKey.scalars(text)
        var i = 0
        while (i + 4 <= s.size) {
            val word = TextKey.fromScalars(s, i, i + 4).uppercase(java.util.Locale.ROOT)
            val boundary = i == 0 || !Character.isAlphabetic(s[i - 1])
            if (word != "ISBN" || !boundary) { i++; continue }
            var j = i + 4
            var k = j
            if (k < s.size && (s[k] == '-'.code || s[k] == ' '.code)) k++
            if (k + 1 < s.size && s[k] == '1'.code && (s[k + 1] == '0'.code || s[k + 1] == '3'.code) &&
                (k + 2 >= s.size || !isDigit(s[k + 2]))
            ) {
                j = k + 2
            }
            while (j < s.size && s[j] in intArrayOf(':'.code, ' '.code, '.'.code, 0xA0, '\t'.code, '\n'.code, '#'.code)) j++
            val digits = StringBuilder()
            var p = j
            var lastWasSep = false
            while (p < s.size && digits.length < 13) {
                val u = s[p]
                if (isDigit(u)) { digits.appendCodePoint(u); lastWasSep = false }
                else if ((u == 'X'.code || u == 'x'.code) && digits.length == 9) { digits.append('X'); p++; break }
                else if ((u == '-'.code || u == ' '.code || u == 0x2010 || u == 0x2013) && !lastWasSep && digits.isNotEmpty()) { lastWasSep = true }
                else break
                p++
            }
            if (digits.length >= 13) {
                val d13 = digits.substring(0, 13)
                if ((d13.startsWith("978") || d13.startsWith("979")) && isValid(d13)) return d13
            }
            if (digits.length >= 10) {
                val d10 = digits.substring(0, 10)
                if (isValid(d10)) return d10
            }
            i += 4
        }
        return null
    }
}

/** Splitting an author field into people (pinned by `pure/naming.json` `author.split`). */
object AuthorList {
    private val suffixes = setOf("jr", "jr.", "sr", "sr.", "ii", "iii", "iv", "phd", "ph.d.", "md", "m.d.", "hijo")
    private val webDomains = setOf(
        "com", "net", "org", "info", "biz", "edu", "gov", "es", "ar", "mx", "co", "cl", "pe", "uy", "ve", "ec",
        "bo", "py", "cu", "ru", "io", "me", "tk", "to", "cc", "ws", "us", "uk", "de", "fr", "it", "br", "pt", "eu", "tv",
    )

    private fun isSite(raw: String): Boolean {
        val word = raw.trim().trimStart { it in "([«" }.trimEnd { it in ")]».,;:" }.lowercase()
        if (' ' in word) return false
        if (word.startsWith("https://") || word.startsWith("http://") || word.startsWith("www.") && word.length > 4) return true
        val parts = word.split('.')
        return parts.size > 1 && parts.last() in webDomains &&
            parts.all { label -> label.isNotEmpty() && label.all { it in 'a'..'z' || it in '0'..'9' || it == '-' } }
    }

    private fun stripSite(name: String): String {
        var s = TextKey.collapse(name)
        if (isSite(s)) return ""
        while (true) {
            val cut = listOf(" - ", " – ", " — ", " | ").maxOf { s.lastIndexOf(it) }
            if (cut >= 0 && isSite(s.substring(cut + 3))) {
                s = s.take(cut).trim()
                continue
            }
            val bracket = when (s.lastOrNull()) {
                ')' -> s.lastIndexOf(" (")
                ']' -> s.lastIndexOf(" [")
                else -> -1
            }
            if (bracket < 0 || !isSite(s.substring(bracket + 1))) return s
            s = s.take(bracket).trim()
        }
    }

    /** Same conservative sort-name conversion as Swift AuthorList.displayForm. */
    private fun displayForm(name: String): String {
        if (name.count { it == ',' } != 1 || '(' in name || '[' in name) return name
        val last = name.substringBefore(',').trim()
        var first = name.substringAfter(',').trim()
        val lw = words(last).size
        val fw = words(first).size
        if (lw !in 1..3 || fw !in 1..3 || minOf(lw, fw) != 1 || TextKey.lower(first) in suffixes) return name
        val tail = first.substringAfterLast(' ')
        if (tail.endsWith('.') && tail.codePoints().filter { Character.isAlphabetic(it) }.count() >= 2 &&
            TextKey.lower(tail) !in suffixes) first = first.dropLast(1)
        return "$first $last"
    }

    fun pdfNames(raw: String): List<String> = outside(TextKey.collapse(raw), ";")
        .map { MetadataRules.cleanAuthor(stripSite(it)) }.filter { it.isNotEmpty() }.map(::displayForm)


    fun split(raw: String): List<String> {
        val text = TextKey.collapse(raw)
        if (text.isEmpty()) return emptyList()
        var parts = listOf(text)
        for (sep in listOf(";", " & ", " y ", " and ")) parts = parts.flatMap { outside(it, sep) }
        parts = parts.map { TextKey.collapse(it) }.filter { it.isNotEmpty() }
        val out = ArrayList<String>()
        for (p in parts) {
            val commaParts = outside(p, ", ").map { TextKey.collapse(it) }.filter { it.isNotEmpty() }
            if (commaParts.size > 1 && commaParts.all { words(it).size >= 2 }) out.addAll(commaParts) else out.add(p)
        }
        return out
    }

    /** `s` split at `separator` only outside brackets «(…)» «[…]» (Swift `outside`). */
    fun outside(s: String, separator: String): List<String> {
        val out = ArrayList<String>()
        var depth = 0
        var start = 0
        var i = 0
        while (i < s.length) {
            val c = s[i]
            if (c == '(' || c == '[') depth++ else if ((c == ')' || c == ']') && depth > 0) depth--
            if (depth == 0 && s.startsWith(separator, i)) {
                out.add(s.substring(start, i))
                i += separator.length
                start = i
                continue
            }
            i++
        }
        out.add(s.substring(start))
        return out
    }

    private val corporateConnectors = setOf("of", "the", "for")

    /** A name kept whole by the surname rule (Swift `isCorporate`). */
    fun isCorporate(name: String): Boolean {
        val keys = words(name).map { TextKey.lower(it).trim { c -> isPunctuation(c) } }
        if (keys.size <= 1) return false
        if (keys.any { it in corporateWords }) return true
        return keys.size >= 3 && keys.drop(1).any { it in corporateConnectors }
    }

    /** Swift `split(separator: " ")` (empty pieces omitted). */
    fun words(s: String): List<String> = s.split(' ').filter { it.isNotEmpty() }

    private val particles = setOf(
        "de", "del", "la", "las", "los", "van", "von", "der", "den", "da", "das", "do", "dos", "di", "du", "le", "ter", "ten", "zu",
        "af", "bin", "ibn", "al",
    )
    private val corporateWords = setOf(
        "team", "staff", "inc", "llc", "ltd", "press", "publishing", "publications", "games", "studio", "studios", "group",
        "corporation", "corp", "company", "editorial", "ediciones", "editores", "universidad", "university", "instituto", "institute",
        "society", "sociedad", "association", "asociación", "foundation", "fundación", "collective", "colectivo",
        "media", "books", "comics", "entertainment", "software", "labs",
    )

    /** The surname rule of file names and covers (Swift `surname`): particles, Spanish double surnames, corporate names. */
    fun surname(name: String): String {
        val w = name.split(' ').filter { it.isNotEmpty() }
        if (w.size <= 1) return w.firstOrNull() ?: name
        if (isCorporate(name)) return w.joinToString(" ")
        val keys = w.map { TextKey.lower(it).trim { c -> isPunctuation(c) } }
        var k = w.size - 1
        while (k > 1 && keys[k - 1] in particles) k--
        if (k == w.size - 1 && w.size == 3) {
            fun isInitial(s: String) = s.endsWith(".") || s.codePoints().filter { Character.isAlphabetic(it) }.count() < 2
            if (w.none { isInitial(it) }) k = 1
        }
        return w.subList(k, w.size).joinToString(" ")
    }

    /** Swift `CharacterSet.punctuationCharacters` (general categories P*). */
    private fun isPunctuation(c: Char): Boolean = when (Character.getType(c).toByte()) {
        Character.CONNECTOR_PUNCTUATION, Character.DASH_PUNCTUATION, Character.START_PUNCTUATION, Character.END_PUNCTUATION,
        Character.INITIAL_QUOTE_PUNCTUATION, Character.FINAL_QUOTE_PUNCTUATION, Character.OTHER_PUNCTUATION,
        -> true
        else -> false
    }

    private val junkAuthors = setOf(
        "unknown", "administrator", "admin", "user", "owner", "autor", "author", "usuario", "desconocido", "desconocida",
        "autor desconocido", "autora desconocida", "unknown author", "sin autor", "anonymous",
    )

    fun isJunk(author: String, creator: String?): Boolean {
        val a = TextKey.collapse(author)
        if (a.isEmpty() || a.contains("@")) return true
        val k = TextKey.lower(a)
        if (k in junkAuthors) return true
        if (creator != null && TextKey.lower(TextKey.collapse(creator)) == k) return true
        return false
    }
}

/** Metadata from a file name (`filename.parse`). */
object FilenameParser {
    data class Result(val title: String, val author: String?, val year: Int?)

    /** NSString `lastPathComponent`. */
    fun lastPathComponent(path: String): String {
        var p = path
        while (p.length > 1 && p.endsWith("/")) p = p.dropLast(1)
        val i = p.lastIndexOf('/')
        return if (i >= 0 && p.length > 1) p.substring(i + 1) else p
    }

    fun parse(fileName: String): Result {
        var stem = lastPathComponent(fileName)
        val dot = stem.lastIndexOf('.')
        if (dot > 0) stem = stem.substring(0, dot)
        stem = TextKey.nfc(stem)
        val spaced = stem.replace("_", " ")
        for (sep in listOf(" - ", " – ")) {
            val r = spaced.indexOf(sep)
            if (r > 0) {
                val author = TextKey.collapse(spaced.substring(0, r))
                var rest = spaced.substring(r + sep.length)
                var year: Int? = null
                trailingParenYear(rest)?.let { (t, y) -> rest = t; year = y }
                val title = TextKey.collapse(rest)
                if (author.isNotEmpty() && title.isNotEmpty()) return Result(title, author, MetadataRules.year(year))
            }
        }
        var title = stem
        var year: Int? = null
        val paren = trailingParenYear(title)
        if (paren != null) {
            title = paren.first; year = paren.second
        } else {
            val u = title.lastIndexOf('_')
            if (u >= 0) {
                val tail = title.substring(u + 1)
                if (tail.length == 4 && tail.all { it in '0'..'9' }) {
                    year = tail.toInt()
                    title = title.substring(0, u)
                }
            }
        }
        title = TextKey.collapse(title.replace("_", " "))
        return Result(title, null, MetadataRules.year(year))
    }

    fun trailingParenYear(s: String): Pair<String, Int>? {
        val sc = TextKey.scalars(s)
        val n = sc.size
        if (n < 6 || sc[n - 1] != ')'.code || sc[n - 6] != '('.code) return null
        for (k in n - 5 until n - 1) if (sc[k] !in '0'.code..'9'.code) return null
        val y = TextKey.fromScalars(sc, n - 5, n - 1).toInt()
        var head = TextKey.fromScalars(sc, 0, n - 6)
        while (head.endsWith(" ")) head = head.dropLast(1)
        return head to y
    }
}

/** Names of the library's own copies (pinned by `pure/naming.json` `filename.build`). */
object FileNaming {
    const val MAX_BYTES = 240

    fun name(author: String, title: String, year: Int?, ext: String): String {
        val authors = AuthorList.split(author)
        val authorPart = when (authors.size) {
            0 -> ""
            1 -> authors[0]
            2, 3 -> authors.joinToString(", ") { AuthorList.surname(it) }
            else -> AuthorList.surname(authors[0]) + " et al."
        }
        var stem = if (authorPart.isEmpty()) title else "$authorPart - $title"
        if (year != null) stem += " ($year)"
        var clean = sanitize(stem)
        if (clean.isEmpty()) clean = MetadataRules.UNTITLED
        val e = sanitize(ext).lowercase(java.util.Locale.ROOT)
        return fit(clean, e)
    }

    fun sanitize(s: String): String {
        val out = StringBuilder()
        val n = TextKey.nfc(s)
        var i = 0
        while (i < n.length) {
            val cp = n.codePointAt(i)
            i += Character.charCount(cp)
            when (cp) {
                ':'.code -> out.append(" -")
                '/'.code, '\\'.code -> out.append('-')
                '*'.code, '?'.code, '"'.code, '<'.code, '>'.code, '|'.code -> {}
                else -> if (cp < 0x20 || cp in 0x7F..0x9F) {} else out.appendCodePoint(cp)
            }
        }
        var r = TextKey.collapse(out.toString())
        while (r.startsWith(".")) r = TextKey.collapse(r.substring(1))
        return r
    }

    fun isMark(cp: Int): Boolean {
        val t = Character.getType(cp)
        return t == Character.NON_SPACING_MARK.toInt() || t == Character.COMBINING_SPACING_MARK.toInt() ||
            t == Character.ENCLOSING_MARK.toInt()
    }

    private fun utf8(s: String) = s.toByteArray(Charsets.UTF_8).size

    fun fit(stem: String, ext: String): String {
        val reserve = utf8(" (99)") + 1 + utf8(ext)
        if (utf8(stem) + reserve <= MAX_BYTES) return "$stem.$ext"
        val budget = MAX_BYTES - reserve - utf8("…")
        val clusters = ArrayList<String>()
        val current = StringBuilder()
        var i = 0
        while (i < stem.length) {
            val cp = stem.codePointAt(i)
            i += Character.charCount(cp)
            if (isMark(cp) && current.isNotEmpty()) { current.appendCodePoint(cp); continue }
            if (current.isNotEmpty()) clusters.add(current.toString())
            current.setLength(0)
            current.appendCodePoint(cp)
        }
        if (current.isNotEmpty()) clusters.add(current.toString())
        val out = StringBuilder()
        var bytes = 0
        for (c in clusters) {
            val b = utf8(c)
            if (bytes + b > budget) break
            out.append(c)
            bytes += b
        }
        var r = out.toString()
        while (r.endsWith(" ")) r = r.dropLast(1)
        return "$r….$ext"
    }

    /** NSString `pathExtension` / `deletingPathExtension` for a plain file name. */
    fun splitExtension(name: String): Pair<String, String> {
        val dot = name.lastIndexOf('.')
        if (dot <= 0 || dot == name.length - 1) return name to ""
        return name.substring(0, dot) to name.substring(dot + 1)
    }

    fun numbered(name: String, n: Int): String {
        val (stem, ext) = splitExtension(name)
        return if (ext.isEmpty()) "$stem ($n)" else "$stem ($n).$ext"
    }

    /** Renames a file, also when only the case changes (through a temporary name). */
    fun move(from: File, to: File) {
        try {
            if (from.path.lowercase() == to.path.lowercase() && from.path != to.path) {
                val tmp = File(from.parentFile, ".renaming-${dev.libreta.core.IdGenerator.make()}")
                Files.move(from.toPath(), tmp.toPath())
                Files.move(tmp.toPath(), to.toPath())
            } else if (from.path != to.path) {
                Files.move(from.toPath(), to.toPath(), StandardCopyOption.ATOMIC_MOVE)
            }
        } catch (e: java.io.IOException) {
            throw Errors.ioError("No se puede renombrar «${from.name}»: ${SystemErrorText.spanish(e)}")
        }
    }
}
