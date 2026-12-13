package dev.lecturas.core

import dev.libreta.core.JsonValue

// Reader/ReaderFormat.swift (GoToPage, the reader's Format strings) and Reader/BookOutline.swift (the outline model) of
// LecturasCore. `PageLabels` is in Library.kt.

/** True for the scalars of a word (D32): letters, marks and numbers (Swift `TextSelection.isWord`). */
fun isWordScalar(cp: Int): Boolean = when (Character.getType(cp)) {
    Character.NON_SPACING_MARK.toInt(), Character.COMBINING_SPACING_MARK.toInt(), Character.ENCLOSING_MARK.toInt(),
    Character.UPPERCASE_LETTER.toInt(), Character.LOWERCASE_LETTER.toInt(), Character.TITLECASE_LETTER.toInt(),
    Character.MODIFIER_LETTER.toInt(), Character.OTHER_LETTER.toInt(), Character.DECIMAL_DIGIT_NUMBER.toInt(),
    Character.LETTER_NUMBER.toInt(), Character.OTHER_NUMBER.toInt() -> true
    else -> false
}

private fun isMarkScalar(cp: Int): Boolean = when (Character.getType(cp)) {
    Character.NON_SPACING_MARK.toInt(), Character.COMBINING_SPACING_MARK.toInt(), Character.ENCLOSING_MARK.toInt() -> true
    else -> false
}

/** Swift `trimmingCharacters(in: .whitespaces)`: spaces and tabs (Unicode Zs and U+0009) at both ends. */
internal fun trimWhitespaces(s: String): String {
    fun ws(c: Char) = c == '\t' || Character.getType(c) == Character.SPACE_SEPARATOR.toInt()
    var a = 0
    var b = s.length
    while (a < b && ws(s[a])) a++
    while (b > a && ws(s[b - 1])) b--
    return s.substring(a, b)
}

/** Swift `Int(String)`: optional sign and ASCII digits only, no overflow. */
internal fun swiftInt(s: String): Int? {
    if (s.isEmpty()) return null
    var i = 0
    if (s[0] == '+' || s[0] == '-') i = 1
    if (i >= s.length || !s.substring(i).all { it in '0'..'9' }) return null
    return s.toIntOrNull()
}

/** «Ir a la página…» (D21). */
object GoToPage {
    /**
     * PDF: «#59» forces the physical page; else the first page with that label («xii», «47»); else a number 1…n
     * (physical). null when nothing matches.
     */
    fun resolve(input: String, ranges: JsonValue?, pageCount: Int): Int? {
        val s = trimWhitespaces(input)
        if (s.startsWith("#")) {
            val n = swiftInt(trimWhitespaces(s.substring(1))) ?: return null
            return if (n in 1..pageCount) n else null
        }
        PageLabels.page(s, ranges, pageCount)?.let { return it }
        val n = swiftInt(s) ?: return null
        return if (n in 1..pageCount) n else null
    }

    /** EPUB: a percentage («41 %», «41%», «41», «12,5 %») as a progression 0…1; null when not a number in 0…100. */
    fun percent(input: String): Double? {
        var s = trimWhitespaces(input)
        if (s.endsWith("%")) s = trimWhitespaces(s.dropLast(1))
        s = s.replace(",", ".")
        if (s.isEmpty() || !s.all { it in '0'..'9' || it == '.' }) return null
        if (s.count { it == '.' } > 1 || s == ".") return null
        val v = s.toDoubleOrNull() ?: return null
        if (v < 0 || v > 100) return null
        return v / 100
    }
}

/** The reader's display strings (Swift `extension Format` in ReaderFormat.swift). */
object ReaderFormat {
    /** «p. 47» / «p. xii» for a physical page (D20). */
    fun pageLabel(page: Int, ranges: JsonValue?): String = "p. " + PageLabels.label(ranges, page)

    /** «p. 132 de 412» (top bar, scrubber): the label and the physical total. */
    fun pageOf(page: Int, pageCount: Int, ranges: JsonValue?): String = "${pageLabel(page, ranges)} de ${Format.number(pageCount)}"

    /** «p. 47 de 1 012» when the label is the number, else «p. xii (12 de 1 012)» (D20). */
    fun pageOfDetailed(page: Int, pageCount: Int, ranges: JsonValue?): String {
        val label = PageLabels.label(ranges, page)
        if (label == page.toString()) return "p. ${Format.number(page)} de ${Format.number(pageCount)}"
        return "p. $label (${Format.number(page)} de ${Format.number(pageCount)})"
    }

    /** A spread: «p. 846–847 de 1 012». */
    fun spreadOf(left: Int, right: Int, pageCount: Int, ranges: JsonValue?): String =
        "p. ${PageLabels.label(ranges, left)}–${PageLabels.label(ranges, right)} de ${Format.number(pageCount)}"

    private val chapterWords = listOf("capítulo", "capitulo", "chapter", "cap.", "chap.", "cap", "chap")

    /**
     * `Format.chapterLabel` (D27): «Cap. N · <rest>» for titles that start with a chapter number (with or without the
     * word), else the title; full form ≤ 80 scalars, short form the part before « · », else the title ≤ 24 scalars.
     */
    fun chapterLabel(title: String): Pair<String, String> {
        val t = TextKey.collapse(title)
        chapterNumber(t)?.let { (n, rest) ->
            val full = if (rest.isEmpty()) "Cap. $n" else "Cap. $n · $rest"
            return ellipsize(full, 80) to "Cap. $n"
        }
        val full = ellipsize(t, 80)
        val k = full.indexOf(" · ")
        if (k >= 0) return full to full.substring(0, k)
        return full to ellipsize(t, 24)
    }

    /** «Cap. 7 · 41 %» (or «41 %» without a chapter); the percentage is ⌊progression × 100⌋. */
    fun epubPosition(chapterShort: String?, progression: Double): String {
        val pct = "${Math.floor(maxOf(0.0, minOf(1.0, progression)) * 100).toInt()} %"
        if (chapterShort.isNullOrEmpty()) return pct
        return "$chapterShort · $pct"
    }

    internal fun chapterNumber(t: String): Pair<String, String>? {
        val sc = TextKey.scalars(t)
        var i = 0
        var hadWord = false
        val lower = TextKey.lower(t)
        for (w in chapterWords) {
            if (!lower.startsWith(w)) continue
            val wl = TextKey.scalarCount(w)
            if (wl >= sc.size) continue
            if (sc[wl] == ' '.code || w.endsWith(".")) {
                i = wl
                while (i < sc.size && sc[i] == ' '.code) i++
                hadWord = true
                break
            }
        }
        fun isDigit(k: Int) = k < sc.size && sc[k] in '0'.code..'9'.code
        val start = i
        var number = ""
        if (isDigit(i)) {
            while (isDigit(i)) i++
            if (!hadWord && i - start >= 4) return null
            while (i + 1 < sc.size && sc[i] == '.'.code && isDigit(i + 1)) {
                i++
                while (isDigit(i)) i++
            }
            number = TextKey.fromScalars(sc, start, i)
            if (i < sc.size && sc[i] == '.'.code) i++
        } else if (hadWord) {
            val roman = "IVXLCDMivxlcdm"
            while (i < sc.size && roman.indexOf(sc[i].toChar()) >= 0 && sc[i] < 0x80) i++
            number = TextKey.fromScalars(sc, start, i).uppercase(java.util.Locale.ROOT)
        }
        if (number.isEmpty()) return null
        if (i < sc.size && isWordScalar(sc[i])) return null
        val separators = ":.-–—)· "
        while (i < sc.size && separators.contains(String(Character.toChars(sc[i])))) i++
        val rest = trimWhitespaces(TextKey.fromScalars(sc, i, sc.size))
        return number to rest
    }

    /**
     * `s` cut to at most `max` Unicode scalars, ending in «…» when cut (never between a scalar and its combining marks;
     * trailing spaces before the «…» removed).
     */
    fun ellipsize(s: String, max: Int): String {
        val sc = TextKey.scalars(s)
        if (sc.size <= max || max < 1) return s
        var n = max - 1
        while (n > 0 && isMarkScalar(sc[n])) n--
        var out = TextKey.fromScalars(sc, 0, n)
        while (out.endsWith(" ")) out = out.dropLast(1)
        return "$out…"
    }
}

/** Where an outline entry goes. */
sealed class OutlineTarget {
    /** A PDF page (1-based) and an optional point in page space (points, origin top-left). */
    data class Pdf(val page: Int, val x: Double?, val y: Double?) : OutlineTarget()

    /** An EPUB position. */
    data class Epub(val locator: Locator) : OutlineTarget()

    val json: JsonValue
        get() = when (this) {
            is Pdf -> {
                val o = linkedMapOf<String, JsonValue>("kind" to JsonValue.Str("pdf"), "page" to num(page))
                x?.let { o["x"] = JsonValue.Num(round2(it)) }
                y?.let { o["y"] = JsonValue.Num(round2(it)) }
                JsonValue.Obj(o)
            }
            is Epub -> locator.json
        }
}

/** One entry of a book's table of contents (PDF outline or EPUB nav/NCX). */
data class OutlineEntry(
    val title: String,
    /** null: «Sin destino» (dimmed). */
    val target: OutlineTarget?,
    /** 1 = top level. */
    val level: Int,
    val children: List<OutlineEntry> = emptyList(),
) {
    /** `{"title", "level", "target": {…} | null, "children": […]}` (CLI `show --toc`, conformance). */
    val json: JsonValue
        get() = obj(
            "title" to JsonValue.Str(title), "level" to num(level), "target" to (target?.json ?: JsonValue.Null),
            "children" to arr(children.map { it.json }),
        )
}

/** The Índice panel's data (docs/SPEC.md «Reader» Índice panel, CA6). */
object BookOutline {
    /** Whether a target is at or before a position: PDF by page; EPUB by (spine index, progression). */
    internal fun atOrBefore(t: OutlineTarget, locator: Locator): Boolean = when {
        t is OutlineTarget.Pdf && locator is Locator.Pdf -> t.page <= locator.page
        t is OutlineTarget.Epub && t.locator is Locator.Epub && locator is Locator.Epub -> {
            val s = t.locator.spine
            s < locator.spine || (s == locator.spine && t.locator.progression <= locator.progression)
        }
        else -> false
    }

    /**
     * The current section for a position: the last entry in document order (depth-first) whose target is at or before
     * `locator`. The path of indexes from the top; null when none. `maxLevel` limits the levels considered.
     */
    fun current(entries: List<OutlineEntry>, locator: Locator, maxLevel: Int = Int.MAX_VALUE): List<Int>? {
        var best: List<Int>? = null
        fun walk(list: List<OutlineEntry>, path: List<Int>, level: Int) {
            if (level > maxLevel) return
            list.forEachIndexed { i, e ->
                val p = path + i
                val t = e.target
                if (t != null && atOrBefore(t, locator)) best = p
                walk(e.children, p, level + 1)
            }
        }
        walk(entries, emptyList(), 1)
        return best
    }

    /** The entry at a path of `current`. */
    fun entry(entries: List<OutlineEntry>, path: List<Int>): OutlineEntry? {
        var list = entries
        var e: OutlineEntry? = null
        for (i in path) {
            if (i < 0 || i >= list.size) return null
            e = list[i]
            list = list[i].children
        }
        return e
    }

    /** The chapter of a position (D27): the deepest entry within the first two levels at or before it. */
    fun chapter(entries: List<OutlineEntry>, locator: Locator): OutlineEntry? =
        current(entries, locator, 2)?.let { entry(entries, it) }

    /** Every entry, depth first (parents before children). */
    fun flatten(entries: List<OutlineEntry>): List<OutlineEntry> {
        val out = ArrayList<OutlineEntry>()
        fun walk(l: List<OutlineEntry>) { for (e in l) { out.add(e); walk(e.children) } }
        walk(entries)
        return out
    }
}
