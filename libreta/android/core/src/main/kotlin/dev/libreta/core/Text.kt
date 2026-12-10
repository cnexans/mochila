package dev.libreta.core

import java.text.BreakIterator
import java.text.Normalizer

/**
 * Swift `String`/`Character` semantics the core relies on: extended grapheme clusters, Unicode `White_Space`,
 * Foundation's `CharacterSet.whitespaces` (Zs + tab) and `.whitespacesAndNewlines`.
 */
object Unicode {
    /** Extended grapheme clusters (Swift `Array(string)`). */
    fun graphemes(s: String): List<String> {
        if (s.isEmpty()) return emptyList()
        // Fast path: ASCII without CR (every char is its own cluster).
        if (s.all { it.code in 0x20..0x7E || it == '\n' || it == '\t' }) return s.map { it.toString() }
        val it = BreakIterator.getCharacterInstance()
        it.setText(s)
        val out = ArrayList<String>(s.length)
        var start = it.first()
        var end = it.next()
        while (end != BreakIterator.DONE) {
            out.add(s.substring(start, end))
            start = end
            end = it.next()
        }
        return out
    }

    /** Unicode `White_Space`. */
    fun isWhiteSpace(cp: Int): Boolean = cp in 0x09..0x0D || cp == 0x20 || cp == 0x85 || cp == 0xA0 || cp == 0x1680 ||
        cp in 0x2000..0x200A || cp == 0x2028 || cp == 0x2029 || cp == 0x202F || cp == 0x205F || cp == 0x3000

    /**
     * Foundation `CharacterSet.whitespaces`, listed as Foundation has it (checked on macOS 26): tab, general category
     * Zs **and U+200B ZERO WIDTH SPACE** (a format character, Cf, that Foundation counts as whitespace; review round 5
     * found the cores disagreeing on pasted web text with ZWSPs).
     */
    fun isSpaceOrTab(cp: Int): Boolean = cp == 0x09 || cp == 0x20 || cp == 0xA0 || cp == 0x1680 ||
        cp in 0x2000..0x200B || cp == 0x202F || cp == 0x205F || cp == 0x3000

    /** Foundation `CharacterSet.whitespacesAndNewlines`. */
    fun isSpaceOrNewline(cp: Int): Boolean = isSpaceOrTab(cp) || cp in 0x0A..0x0D || cp == 0x85 || cp == 0x2028 || cp == 0x2029

    /** `trimmingCharacters(in:)` over code points. */
    fun trim(s: String, set: (Int) -> Boolean): String {
        var start = 0
        var end = s.length
        while (start < end) {
            val cp = s.codePointAt(start)
            if (!set(cp)) break
            start += Character.charCount(cp)
        }
        while (end > start) {
            val cp = s.codePointBefore(end)
            if (!set(cp)) break
            end -= Character.charCount(cp)
        }
        return s.substring(start, end)
    }

    fun trimSpaces(s: String) = trim(s, ::isSpaceOrTab)
    fun trimSpacesAndNewlines(s: String) = trim(s, ::isSpaceOrNewline)

    /** Swift `Character.isWhitespace` (first scalar). */
    fun isWhitespaceCluster(c: String) = c.isNotEmpty() && isWhiteSpace(c.codePointAt(0))

    /** Swift `Character.isLetter` (first scalar is Alphabetic). */
    fun isLetterCluster(c: String) = c.isNotEmpty() && Character.isAlphabetic(c.codePointAt(0))

    /** Swift `Character.isNumber` (first scalar has a numeric type). */
    fun isNumberCluster(c: String): Boolean {
        if (c.isEmpty()) return false
        val t = Character.getType(c.codePointAt(0))
        return t == Character.DECIMAL_DIGIT_NUMBER.toInt() || t == Character.LETTER_NUMBER.toInt() ||
            t == Character.OTHER_NUMBER.toInt()
    }

    /** Swift `Character.isASCII`. */
    fun isAsciiCluster(c: String) = c.length == 1 && c[0].code < 0x80 || c == "\r\n"
}

/** Title rules shared by folders and notebooks (LibretaCore `Titles`). */
object Titles {
    const val UNTITLED_NOTEBOOK = "Sin título"
    const val UNTITLED_FOLDER = "Carpeta sin título"
    const val COPY_SUFFIX = " (copia)"

    /** Whitespace/control runs → one space, trimmed, cut at 200 code points. Empty → null. */
    fun sanitize(raw: String): String? {
        val out = StringBuilder()
        var pendingSpace = false
        var i = 0
        while (i < raw.length) {
            val cp = raw.codePointAt(i)
            i += Character.charCount(cp)
            if (Unicode.isWhiteSpace(cp) || Character.getType(cp) == Character.CONTROL.toInt()) {
                pendingSpace = out.isNotEmpty()
                continue
            }
            if (pendingSpace) { out.append(' '); pendingSpace = false }
            out.appendCodePoint(cp)
        }
        if (out.isEmpty()) return null
        var s = out.toString()
        if (s.codePointCount(0, s.length) > Limits.MAX_TITLE_LENGTH) {
            s = Unicode.trimSpaces(s.substring(0, s.offsetByCodePoints(0, Limits.MAX_TITLE_LENGTH)))
        }
        return s
    }

    fun forCreation(raw: String?, fallback: String): String = raw?.let { sanitize(it) } ?: fallback

    fun forRename(raw: String): String = sanitize(raw) ?: invalid("El título no puede estar vacío")

    /** NFD, nonspacing marks removed, lowercased. */
    fun collationKey(title: String): String {
        val d = Normalizer.normalize(title, Normalizer.Form.NFD)
        val sb = StringBuilder(d.length)
        var i = 0
        while (i < d.length) {
            val cp = d.codePointAt(i)
            i += Character.charCount(cp)
            if (Character.getType(cp) != Character.NON_SPACING_MARK.toInt()) sb.appendCodePoint(cp)
        }
        // Final sigma folded (LibretaCore `collationKey`: Swift's lowercasing has no final-sigma rule).
        return sb.toString().lowercase().replace('\u03C2', '\u03C3')
    }

    data class NameKey(val title: String, val createdAt: Long, val id: String)

    val nameOrder: Comparator<NameKey> = Comparator { a, b ->
        val ka = collationKey(a.title)
        val kb = collationKey(b.title)
        when {
            ka != kb -> ka.compareTo(kb)
            a.title != b.title -> a.title.compareTo(b.title)
            a.createdAt != b.createdAt -> a.createdAt.compareTo(b.createdAt)
            else -> utf8Compare(a.id, b.id)
        }
    }
}

/** Byte order of the UTF-8 encodings (Swift `utf8.lexicographicallyPrecedes`). */
fun utf8Compare(a: String, b: String): Int {
    val x = a.toByteArray(Charsets.UTF_8)
    val y = b.toByteArray(Charsets.UTF_8)
    val n = minOf(x.size, y.size)
    for (i in 0 until n) {
        val c = (x[i].toInt() and 0xFF) - (y[i].toInt() and 0xFF)
        if (c != 0) return c
    }
    return x.size - y.size
}

/**
 * Markdown → plain text for the search index (LibretaCore `MarkdownPlain`; the rules are its doc comment). Works on
 * grapheme clusters, like Swift's `Character`.
 */
object MarkdownPlain {
    /** Deepest link text treated as a link (LibretaCore `MarkdownPlain.maxLinkDepth`); deeper ones stay literal. */
    const val MAX_LINK_DEPTH = 32

    private const val MATH_OPEN = ""
    private const val MATH_CLOSE = ""

    fun plainText(markdown: String): String {
        val text = markdown.replace("\r\n", "\n").replace("\r", "\n")
        val maths = ArrayList<String>()
        val protectedText = extractMath(text, maths)
        val out = ArrayList<String>()
        var inFence = false
        var fenceMarker = ""
        for (line in protectedText.split("\n")) {
            val trimmed = Unicode.trimSpaces(line)
            if (trimmed.startsWith("```") || trimmed.startsWith("~~~")) {
                val marker = trimmed.substring(0, 3)
                if (!inFence) { inFence = true; fenceMarker = marker; continue }
                if (marker == fenceMarker) { inFence = false; continue }
            }
            if (inFence) { out.add(line); continue }
            if (isTableSeparator(trimmed) || isThematicBreak(trimmed)) continue
            out.add(inline(stripBlockPrefixes(trimmed)))
        }
        val lines = ArrayList<String>()
        for (l in out.map { restoreMath(it, maths) }) {
            val t = collapseSpaces(l)
            if (t.isEmpty() && (lines.lastOrNull()?.isEmpty() ?: true)) continue
            lines.add(t)
        }
        while (lines.lastOrNull()?.isEmpty() == true) lines.removeAt(lines.size - 1)
        return lines.joinToString("\n")
    }

    /** `escaped[k]`: cluster `k` follows an odd run of backslashes. */
    private fun escapedFlags(chars: List<String>): BooleanArray {
        val escaped = BooleanArray(chars.size)
        var run = 0
        for (k in chars.indices) {
            escaped[k] = run % 2 == 1
            run = if (chars[k] == "\\") run + 1 else 0
        }
        return escaped
    }

    private fun extractMath(text: String, maths: MutableList<String>): String {
        val chars = Unicode.graphemes(text)
        val n = chars.size
        val escaped = escapedFlags(chars)
        val nextDisplay = IntArray(n + 3) { n }
        val nextInline = IntArray(n + 3) { n }
        for (k in n - 1 downTo 0) {
            val live = !escaped[k]
            nextDisplay[k] = if (live && chars[k] == "$" && k + 1 < n && chars[k + 1] == "$") k else nextDisplay[k + 1]
            nextInline[k] = if (live && (chars[k] == "$" || chars[k] == "\n")) k else nextInline[k + 1]
        }
        val out = StringBuilder()
        var i = 0
        fun placeholder(tex: String): String {
            maths.add(tex)
            return "$MATH_OPEN${maths.size - 1}$MATH_CLOSE"
        }
        while (i < n) {
            val c = chars[i]
            if (c == "\\" && i + 1 < n && chars[i + 1] == "$") {
                out.append("\\$"); i += 2; continue
            }
            if (c == "$" && i + 1 < n && chars[i + 1] == "$") {
                val found = nextDisplay[i + 2]
                if (found < n) {
                    val tex = Unicode.trimSpacesAndNewlines(chars.subList(i + 2, found).joinToString(""))
                    out.append(placeholder(tex))
                    i = found + 2
                    continue
                }
                out.append("$$"); i += 2; continue
            }
            if (c == "$") {
                val found = nextInline[i + 1]
                if (found < n && chars[found] == "$" && found > i + 1 && !Unicode.isWhitespaceCluster(chars[i + 1]) &&
                    !Unicode.isWhitespaceCluster(chars[found - 1])
                ) {
                    out.append(placeholder(chars.subList(i + 1, found).joinToString("")))
                    i = found + 1
                    continue
                }
            }
            out.append(c)
            i++
        }
        return out.toString()
    }

    /** `open digits close` with a known index becomes the TeX; any other `open` is dropped. */
    private fun restoreMath(line: String, maths: List<String>): String {
        if (!line.contains(MATH_OPEN)) return line
        val chars = Unicode.graphemes(line)
        val out = StringBuilder()
        var i = 0
        while (i < chars.size) {
            if (chars[i] != MATH_OPEN) { out.append(chars[i]); i++; continue }
            var j = i + 1
            var value = 0L
            while (j < chars.size && chars[j].length == 1 && chars[j][0] in '0'..'9') {
                value = minOf(value * 10 + (chars[j][0] - '0'), Int.MAX_VALUE.toLong())
                j++
            }
            if (j > i + 1 && j < chars.size && chars[j] == MATH_CLOSE && value < maths.size) {
                out.append(maths[value.toInt()])
                i = j + 1
            } else {
                i++
            }
        }
        return out.toString()
    }

    private fun isTableSeparator(t: String): Boolean {
        if (!(t.contains("-") && (t.contains("|") || t.startsWith(":") || t.startsWith("-")))) return false
        val g = Unicode.graphemes(t)
        val cells = splitClusters(g, "|").filter { it.isNotEmpty() }
        if (cells.isEmpty() || !g.contains("|")) return false
        return cells.all { cell ->
            val c = Unicode.graphemes(Unicode.trimSpaces(cell.joinToString("")))
            if (c.size < 3) return@all false
            var body = c
            if (body.firstOrNull() == ":") body = body.drop(1)
            if (body.lastOrNull() == ":") body = body.dropLast(1)
            body.isNotEmpty() && body.all { it == "-" }
        }
    }

    private fun splitClusters(g: List<String>, sep: String): List<List<String>> {
        val out = ArrayList<List<String>>()
        var cur = ArrayList<String>()
        for (c in g) {
            if (c == sep) { out.add(cur); cur = ArrayList() } else cur.add(c)
        }
        out.add(cur)
        return out
    }

    private fun isThematicBreak(t: String): Boolean {
        val compact = Unicode.graphemes(t).filter { it != " " }
        if (compact.size < 3) return false
        val f = compact[0]
        if (f != "-" && f != "*" && f != "_") return false
        return compact.all { it == f }
    }

    private fun stripBlockPrefixes(line: String): String {
        var s = Unicode.graphemes(line)
        // Quotes.
        while (s.firstOrNull() == ">") s = s.drop(1).dropWhile { it == " " }
        // Headings.
        val hashes = s.takeWhile { it == "#" }.size
        if (hashes in 1..6 && (s.size == hashes || s.getOrNull(hashes) == " ")) {
            s = s.drop(hashes).dropWhile { it == " " }
            var t = s.toMutableList()
            while (t.lastOrNull() == "#") t.removeAt(t.size - 1)
            s = Unicode.graphemes(Unicode.trimSpaces(t.joinToString("")))
        }
        // List markers.
        val f = s.firstOrNull()
        if (f != null && (f == "-" || f == "*" || f == "+") && s.getOrNull(1) == " ") {
            s = s.drop(2).dropWhile { it == " " }
        } else {
            val digits = s.takeWhile { Unicode.isAsciiCluster(it) && Unicode.isNumberCluster(it) }
            if (digits.isNotEmpty() && digits.size <= 9) {
                val rest = s.drop(digits.size)
                val m = rest.firstOrNull()
                if (m != null && (m == "." || m == ")") && (rest.getOrNull(1) == " " || rest.size == 1)) {
                    s = rest.drop(1).dropWhile { it == " " }
                }
            }
        }
        // Task boxes.
        for (box in listOf("[ ] ", "[x] ", "[X] ")) {
            val b = Unicode.graphemes(box)
            if (s.size >= b.size && s.subList(0, b.size) == b) {
                s = s.drop(b.size)
                break
            }
        }
        return s.joinToString("")
    }

    private const val ASCII_PUNCTUATION = "!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~"

    private fun isPunct(c: String) = c.length == 1 && ASCII_PUNCTUATION.indexOf(c[0]) >= 0

    private val MAILTO = listOf("m", "a", "i", "l", "t", "o", ":")

    private fun inline(line: String): String {
        val chars = Unicode.graphemes(line)
        val n = chars.size
        val escaped = escapedFlags(chars)
        val match = IntArray(n) { -1 }
        val opens = ArrayList<Int>()
        for (k in 0 until n) {
            if (escaped[k]) continue
            if (chars[k] == "[") opens.add(k)
            else if (chars[k] == "]" && opens.isNotEmpty()) match[opens.removeAt(opens.size - 1)] = k
        }
        val nextParen = IntArray(n + 2) { n }
        val nextAngle = IntArray(n + 2) { n }
        val nextSpace = IntArray(n + 2) { n }
        val nextScheme = IntArray(n + 2) { n }
        for (k in n - 1 downTo 0) {
            nextParen[k] = if (chars[k] == ")") k else nextParen[k + 1]
            nextAngle[k] = if (chars[k] == ">") k else nextAngle[k + 1]
            nextSpace[k] = if (chars[k] == " ") k else nextSpace[k + 1]
            val scheme = k + 2 < n && chars[k] == ":" && chars[k + 1] == "/" && chars[k + 2] == "/"
            nextScheme[k] = if (scheme) k else nextScheme[k + 1]
        }
        val out = StringBuilder()
        // Link texts being walked: the enclosing range and where to resume after the link (lo, hi, resume).
        val frames = ArrayList<IntArray>()
        var lo = 0
        var hi = n
        var i = 0
        fun isWord(c: String?) = c != null && (Unicode.isLetterCluster(c) || Unicode.isNumberCluster(c))
        /** `[text](url)` at `start` within the current range: the text's `]` and the index after `)`, or null. */
        fun linkAt(start: Int): IntArray? {
            if (frames.size >= MAX_LINK_DEPTH) return null
            val j = match[start]
            if (!(j > start && j + 1 < hi && chars[j + 1] == "(")) return null
            val close = nextParen[j + 2]
            if (close >= hi) return null
            return intArrayOf(j, close + 1)
        }
        while (true) {
            if (i >= hi) {
                val f = frames.removeLastOrNull() ?: break
                lo = f[0]; hi = f[1]; i = f[2]
                continue
            }
            val c = chars[i]
            if (c == "\\" && i + 1 < hi && isPunct(chars[i + 1])) {
                out.append(chars[i + 1]); i += 2; continue
            }
            if (c == "!" && i + 1 < hi && chars[i + 1] == "[") {
                val l = linkAt(i + 1)
                if (l != null) {
                    frames.add(intArrayOf(lo, hi, l[1]))
                    lo = i + 2; hi = l[0]; i = i + 2
                    continue
                }
            }
            if (c == "[") {
                val l = linkAt(i)
                if (l != null) {
                    frames.add(intArrayOf(lo, hi, l[1]))
                    lo = i + 1; hi = l[0]; i = i + 1
                    continue
                }
            }
            if (c == "<" && nextAngle[i + 1] < hi) {
                val close = nextAngle[i + 1]
                val scheme = nextScheme[i + 1] + 3 <= close
                val isMail = close - (i + 1) >= MAILTO.size && chars.subList(i + 1, i + 1 + MAILTO.size) == MAILTO
                if ((scheme || isMail) && nextSpace[i + 1] >= close) {
                    for (k in i + 1 until close) out.append(chars[k])
                    i = close + 1; continue
                }
            }
            if (c == "*" || c == "`") { i++; continue }
            if (c == "~" && i + 1 < hi && chars[i + 1] == "~") { i += 2; continue }
            if (c == "_") {
                val prev = if (i > lo) chars[i - 1] else null
                val next = if (i + 1 < hi) chars[i + 1] else null
                if (!(isWord(prev) && isWord(next))) { i++; continue }
            }
            if (c == "|") { out.append(" "); i++; continue }
            out.append(c)
            i++
        }
        return out.toString()
    }

    private fun collapseSpaces(s: String): String {
        val out = StringBuilder()
        var lastSpace = false
        for (c in Unicode.graphemes(s)) {
            if (c == " " || c == "\t") {
                if (!lastSpace) out.append(" ")
                lastSpace = true
            } else {
                out.append(c)
                lastSpace = false
            }
        }
        return Unicode.trimSpaces(out.toString())
    }
}
