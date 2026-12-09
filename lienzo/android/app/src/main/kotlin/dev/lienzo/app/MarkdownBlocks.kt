package dev.lienzo.app

/**
 * The markdown subset note cards render (docs/SPEC.md "Item kinds"): headings, checklists (`- [ ]`),
 * bullets, numbered lists, quotes, paragraphs and inline bold/italic/code/links/`[[wiki links]]`.
 * Pure parsing (unit-tested on the JVM); `NoteMarkdown` turns it into Compose text.
 */
object MarkdownBlocks {
    sealed class Block {
        /** `line` is the 0-based source line the block starts at. */
        abstract val line: Int

        data class Heading(override val line: Int, val level: Int, val text: String) : Block()
        data class Task(override val line: Int, val checked: Boolean, val text: String, val indent: Int) : Block()
        data class Bullet(override val line: Int, val text: String, val indent: Int) : Block()
        data class Numbered(override val line: Int, val number: String, val text: String, val indent: Int) : Block()
        data class Quote(override val line: Int, val text: String) : Block()
        data class Paragraph(override val line: Int, val text: String) : Block()
        data class Code(override val line: Int, val text: String) : Block()
        data class Rule(override val line: Int) : Block()
    }

    enum class SpanKind { BOLD, ITALIC, CODE, STRIKE, LINK, WIKI }

    /** Inline style over `[start, end)` of the *rendered* text; `target` is the URL or wiki target. */
    data class Span(val kind: SpanKind, val start: Int, val end: Int, val target: String? = null)

    /** Rendered inline text (markup removed) with its spans. */
    data class Inline(val text: String, val spans: List<Span>)

    private val heading = Regex("""^(#{1,6})\s+(.*)$""")
    private val task = Regex("""^(\s*)[-*+]\s+\[( |x|X)]\s?(.*)$""")
    private val bullet = Regex("""^(\s*)[-*+]\s+(.*)$""")
    private val numbered = Regex("""^(\s*)(\d{1,4})[.)]\s+(.*)$""")
    private val quote = Regex("""^>\s?(.*)$""")
    private val rule = Regex("""^\s*([-*_])(\s*\1){2,}\s*$""")

    fun lines(text: String): List<String> = text.replace("\r\n", "\n").replace('\r', '\n').split('\n')

    fun parse(text: String): List<Block> {
        val out = ArrayList<Block>()
        val src = lines(text)
        var i = 0
        val paragraph = StringBuilder()
        var paragraphLine = 0
        fun flush() {
            if (paragraph.isNotEmpty()) {
                out.add(Block.Paragraph(paragraphLine, paragraph.toString()))
                paragraph.clear()
            }
        }
        while (i < src.size) {
            val line = src[i]
            if (line.trimStart().startsWith("```")) {
                flush()
                val start = i
                val body = StringBuilder()
                i++
                while (i < src.size && !src[i].trimStart().startsWith("```")) {
                    if (body.isNotEmpty()) body.append('\n')
                    body.append(src[i])
                    i++
                }
                out.add(Block.Code(start, body.toString()))
                i++
                continue
            }
            if (line.isBlank()) { flush(); i++; continue }
            val block: Block? = heading.matchEntire(line)?.let { Block.Heading(i, it.groupValues[1].length, it.groupValues[2].trim()) }
                ?: task.matchEntire(line)?.let { Block.Task(i, it.groupValues[2] != " ", it.groupValues[3], indentOf(it.groupValues[1])) }
                ?: rule.matchEntire(line)?.let { Block.Rule(i) }
                ?: bullet.matchEntire(line)?.let { Block.Bullet(i, it.groupValues[2], indentOf(it.groupValues[1])) }
                ?: numbered.matchEntire(line)?.let { Block.Numbered(i, it.groupValues[2], it.groupValues[3], indentOf(it.groupValues[1])) }
                ?: quote.matchEntire(line)?.let { Block.Quote(i, it.groupValues[1]) }
            if (block != null) {
                flush()
                out.add(block)
            } else {
                if (paragraph.isEmpty()) paragraphLine = i else paragraph.append('\n')
                paragraph.append(line.trimEnd())
            }
            i++
        }
        flush()
        return out
    }

    private fun indentOf(ws: String): Int = ws.fold(0) { acc, c -> acc + if (c == '\t') 4 else 1 } / 2

    /** Flips the checkbox of the task on source line `line` (no-op when that line is not a task). */
    fun toggleTask(text: String, line: Int): String {
        val src = lines(text).toMutableList()
        if (line !in src.indices) return text
        val m = task.matchEntire(src[line]) ?: return text
        val box = m.groups[2]!!.range
        val checked = m.groupValues[2] != " "
        src[line] = src[line].replaceRange(box, if (checked) " " else "x")
        return src.joinToString("\n")
    }

    /** (done, total) checklist counts. */
    fun taskProgress(text: String): Pair<Int, Int> {
        var done = 0
        var total = 0
        for (l in lines(text)) task.matchEntire(l)?.let { total++; if (it.groupValues[2] != " ") done++ }
        return done to total
    }

    /** Parses inline markup: `**b**`, `__b__`, `*i*`, `_i_`, `` `c` ``, `~~s~~`, `[t](url)`, `[[wiki]]`, bare URLs. */
    fun inline(src: String): Inline {
        val out = StringBuilder()
        val spans = ArrayList<Span>()
        var i = 0
        fun styled(open: String, close: String, kind: SpanKind): Boolean {
            if (!src.startsWith(open, i)) return false
            val end = src.indexOf(close, i + open.length)
            if (end <= i + open.length) return false
            val inner = inline(src.substring(i + open.length, end))
            val start = out.length
            out.append(inner.text)
            spans.add(Span(kind, start, out.length))
            inner.spans.forEach { spans.add(it.copy(start = it.start + start, end = it.end + start)) }
            i = end + close.length
            return true
        }
        while (i < src.length) {
            val c = src[i]
            if (c == '\\' && i + 1 < src.length && src[i + 1] in "\\`*_[]()#~>-!") {
                out.append(src[i + 1]); i += 2; continue
            }
            if (src.startsWith("[[", i)) {
                val end = src.indexOf("]]", i + 2)
                if (end > i + 2) {
                    val raw = src.substring(i + 2, end)
                    val pipe = raw.indexOf('|')
                    val target = (if (pipe >= 0) raw.substring(0, pipe) else raw).trim()
                    val label = if (pipe >= 0) raw.substring(pipe + 1).trim().ifEmpty { target } else target
                    val start = out.length
                    out.append(label)
                    spans.add(Span(SpanKind.WIKI, start, out.length, target))
                    i = end + 2
                    continue
                }
            }
            if (c == '`') {
                val end = src.indexOf('`', i + 1)
                if (end > i + 1) {
                    val start = out.length
                    out.append(src, i + 1, end)
                    spans.add(Span(SpanKind.CODE, start, out.length))
                    i = end + 1
                    continue
                }
            }
            if (c == '[') {
                val close = src.indexOf("](", i + 1)
                val paren = if (close > i) src.indexOf(')', close + 2) else -1
                if (close > i && paren > close + 2 && !src.substring(i + 1, close).contains('\n')) {
                    val inner = inline(src.substring(i + 1, close))
                    val start = out.length
                    out.append(inner.text)
                    inner.spans.forEach { spans.add(it.copy(start = it.start + start, end = it.end + start)) }
                    spans.add(Span(SpanKind.LINK, start, out.length, src.substring(close + 2, paren).trim()))
                    i = paren + 1
                    continue
                }
            }
            if (styled("**", "**", SpanKind.BOLD) || styled("__", "__", SpanKind.BOLD) || styled("~~", "~~", SpanKind.STRIKE)) continue
            if ((c == '*' || c == '_') && i + 1 < src.length && !src[i + 1].isWhitespace() && (i == 0 || !src[i - 1].isLetterOrDigit())) {
                if (styled(c.toString(), c.toString(), SpanKind.ITALIC)) continue
            }
            if ((c == 'h' || c == 'l') && (i == 0 || !src[i - 1].isLetterOrDigit())) {
                val bare = if (src.startsWith("lienzo://", i)) Regex("""lienzo://\S+""").find(src, i)?.takeIf { it.range.first == i }?.value
                else SharePayload.firstUrl(src.substring(i)).takeIf { it != null && src.startsWith(it, i) }
                if (bare != null) {
                    val start = out.length
                    out.append(bare)
                    spans.add(Span(SpanKind.LINK, start, out.length, bare))
                    i += bare.length
                    continue
                }
            }
            out.append(c)
            i++
        }
        return Inline(out.toString(), spans)
    }
}
