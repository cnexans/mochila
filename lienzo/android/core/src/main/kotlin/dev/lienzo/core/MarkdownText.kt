package dev.lienzo.core

import java.util.regex.Matcher
import java.util.regex.Pattern

/** A `[[Board]]`, `[[Board#Card]]` or `[[Board|alias]]` link in note text. `start`/`end` are UTF-16 offsets. */
data class WikiLink(val board: String, val card: String?, val alias: String?, val start: Int, val end: Int)

/** A `lienzo://b/<board>[#<item>]` deep link found in text. */
data class DeepLinkRef(val boardId: String, val itemId: String?)

/** Plain-text helpers over the Markdown subset used in notes (port of LienzoCore's `MarkdownText`). */
object MarkdownText {

    /** Wiki links in order of appearance. Links spanning lines and empty targets are skipped. */
    fun wikiLinks(text: String): List<WikiLink> {
        val result = ArrayList<WikiLink>()
        var searchStart = 0
        while (true) {
            val open = text.indexOf("[[", searchStart)
            if (open < 0) break
            val close = text.indexOf("]]", open + 2)
            if (close < 0) break
            var inner = text.substring(open + 2, close)
            // A nested "[[" means the first opener was unterminated: restart from the inner one.
            val nested = inner.indexOf("[[")
            if (nested >= 0) {
                searchStart = open + 2 + nested
                continue
            }
            searchStart = close + 2
            if (containsLineBreak(inner)) continue
            var alias: String? = null
            val bar = inner.indexOf('|')
            if (bar >= 0) {
                alias = inner.substring(bar + 1).trimSwiftWhitespace()
                inner = inner.substring(0, bar)
            }
            var board = inner
            var card: String? = null
            val hash = inner.indexOf('#')
            if (hash >= 0) {
                board = inner.substring(0, hash)
                card = inner.substring(hash + 1).trimSwiftWhitespace().ifEmpty { null }
            }
            board = board.trimSwiftWhitespace()
            if (board.isEmpty()) continue
            result.add(WikiLink(board, card, alias?.ifEmpty { null }, open, close + 2))
        }
        return result
    }

    private val deepLinkRegex = Pattern.compile("lienzo://b/([a-z0-9]+)(?:#([a-z0-9]+))?", Pattern.CASE_INSENSITIVE)

    /** Deep links in order of appearance. */
    fun deepLinks(text: String): List<DeepLinkRef> {
        if (!text.contains("lienzo://")) return emptyList()
        val m = deepLinkRegex.matcher(text)
        val r = ArrayList<DeepLinkRef>()
        while (m.find()) r.add(DeepLinkRef(m.group(1), m.group(2)))
        return r
    }

    /** First non-empty line with Markdown markers stripped, truncated to `maxLength` (with "…"). */
    fun firstLineTitle(text: String, maxLength: Int = 80): String? {
        for (raw in text.splitLines(omittingEmpty = true)) {
            val s = strip(raw)
            if (s.isNotEmpty()) {
                if (s.graphemeCount() > maxLength) return s.graphemePrefix(maxLength - 1) + "…"
                return s
            }
        }
        return null
    }

    private val U = UNICODE_REGEX

    private val leadingMarkers = Pattern.compile("""^(?:#{1,6}\s+|>\s*|[-*+]\s+(?:\[[ xX]\]\s+)?|\d+[.)]\s+|\[[ xX]\]\s+)+""", U)

    private val inlineRules: List<Pair<Pattern, String>> = listOf(
        // Images ![alt](url) -> alt, links [text](url) -> text, wiki [[a|b]] -> b, [[a]] -> a.
        Pattern.compile("""!\[([^\]]*)\]\([^)]*\)""", U) to "$1",
        Pattern.compile("""\[([^\]]+)\]\([^)]*\)""", U) to "$1",
        Pattern.compile("""\[\[([^\]|]+)\|([^\]]+)\]\]""", U) to "$2",
        Pattern.compile("""\[\[([^\]]+)\]\]""", U) to "$1",
        // Emphasis / code / strikethrough markers.
        Pattern.compile("""(\*\*|__|~~|`)""", U) to "",
        Pattern.compile("""(^|[^\w])[*_]([^*_]+)[*_](?=$|[^\w])""", U) to "$1$2",
    )

    /** Removes Markdown markers from one line (headings, quotes, bullets, checkboxes, emphasis, links). */
    fun strip(line: String): String {
        var s = line.trimSwiftWhitespace()
        if (s.isEmpty()) return s
        s = leadingMarkers.matcher(s).replaceAll("")
        if (s.none { it in "[*_`~!" }) return s.trimSwiftWhitespace()
        for ((re, template) in inlineRules) s = replaceTemplate(re, s, template)
        return s.trimSwiftWhitespace()
    }

    /** NSRegularExpression-style template replacement (`$n` of a group that did not match = ""). */
    internal fun replaceTemplate(re: Pattern, s: String, template: String): String {
        val m = re.matcher(s)
        val sb = StringBuilder()
        var last = 0
        while (m.find()) {
            sb.append(s, last, m.start())
            expand(m, template, sb)
            last = m.end()
        }
        sb.append(s, last, s.length)
        return sb.toString()
    }

    private fun expand(m: Matcher, template: String, sb: StringBuilder) {
        var i = 0
        while (i < template.length) {
            val c = template[i]
            if (c == '\\' && i + 1 < template.length) {
                sb.append(template[i + 1]); i += 2; continue
            }
            if (c == '$' && i + 1 < template.length && template[i + 1].isDigit()) {
                val g = template[i + 1] - '0'
                if (g <= m.groupCount()) m.group(g)?.let { sb.append(it) }
                i += 2
                continue
            }
            sb.append(c)
            i++
        }
    }

    /** Whitespace collapsed to single spaces, truncated to `maxLength` (with "…"). */
    fun snippet(text: String, maxLength: Int = 120): String {
        val words = ArrayList<String>()
        val cur = StringBuilder()
        for (c in text) {
            if (isUnicodeWhitespace(c)) {
                if (cur.isNotEmpty()) { words.add(cur.toString()); cur.setLength(0) }
            } else cur.append(c)
        }
        if (cur.isNotEmpty()) words.add(cur.toString())
        val collapsed = words.joinToString(" ")
        if (collapsed.graphemeCount() <= maxLength) return collapsed
        return collapsed.graphemePrefix(maxLength - 1) + "…"
    }
}
