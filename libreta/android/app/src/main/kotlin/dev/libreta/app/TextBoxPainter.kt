package dev.libreta.app

import dev.libreta.core.HandwritingLayout
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Typeface
import android.text.Layout
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.StaticLayout
import android.text.TextPaint
import android.text.TextUtils
import android.text.style.AlignmentSpan
import android.text.style.ForegroundColorSpan
import android.text.style.LeadingMarginSpan
import android.text.style.MetricAffectingSpan
import android.text.style.ReplacementSpan
import android.text.style.StrikethroughSpan
import android.text.style.TabStopSpan
import android.util.LruCache
import dev.libreta.core.MathCache
import dev.libreta.core.MathSpan
import dev.libreta.core.MathSvg
import dev.libreta.core.MathTypesetter
import dev.libreta.core.Point
import dev.libreta.core.RGBAColor
import dev.libreta.core.TextAlign
import dev.libreta.core.TextData
import dev.libreta.core.TextFont
import dev.libreta.core.TextMode
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min

/**
 * Text boxes on a `Canvas` in page points (the Android counterpart of the Apple apps' CoreText drawer, same rules):
 * Markdown — headings, bold, italic, strike, inline code and fenced code blocks, bullet / ordered / task lists, quotes,
 * tables (cells separated by tabs), links (their text), thematic breaks — or plain text. Formulas are drawn from the
 * element's `math` cache as vector paths ([MathSvg.items]): inline ones on the baseline, display ones centered on their
 * own line; a formula missing from the cache (a TeX error) is written as its source in red. Text drawn into a
 * `PdfDocument` page stays selectable.
 *
 * Layout runs at [K]× the point size (StaticLayout measures in whole pixels) and is drawn scaled by 1/[K].
 */
object TextBoxPainter {
    private const val K = 4f
    val errorColor = 0xFFD0312D.toInt()

    private val layouts = LruCache<TextData, StaticLayout>(256)

    /** Height of the laid-out text in points (at least the frame's). */
    fun height(data: TextData): Double = max(data.frame.h, contentHeight(data))

    /** Height the text needs in points (+2 like the Apple drawer). */
    fun contentHeight(data: TextData): Double {
        if (data.frame.w <= 0) return 0.0
        return ceil(layout(data).height / K.toDouble()) + 2
    }

    fun draw(canvas: Canvas, data: TextData) {
        if (data.frame.w <= 0) return
        val layout = layout(data)
        canvas.save()
        canvas.translate(data.frame.x.toFloat(), data.frame.y.toFloat())
        canvas.scale(1 / K, 1 / K)
        layout.draw(canvas)
        canvas.restore()
    }

    /** UTF-16 offset in the box's Markdown source nearest to a page point (approximate: plain-text position). */
    fun layout(data: TextData): StaticLayout {
        layouts.get(data)?.let { return it }
        val missingMessage = BooleanArray(1)
        val built = if (data.mode == TextMode.PLAIN) plain(data) else markdown(data, missingMessage)
        val paint = TextPaint(Paint.ANTI_ALIAS_FLAG or Paint.SUBPIXEL_TEXT_FLAG or Paint.LINEAR_TEXT_FLAG)
        paint.textSize = (data.size * K).toFloat()
        paint.color = argb(data.color)
        paint.typeface = Fonts.typeface(data.font)
        val width = max(1, (data.frame.w * K).toInt())
        val layout = StaticLayout.Builder.obtain(built, 0, built.length, paint, width)
            .setAlignment(alignment(data.align))
            .setIncludePad(false)
            .setJustificationMode(if (data.align == TextAlign.JUSTIFY) Layout.JUSTIFICATION_MODE_INTER_WORD else Layout.JUSTIFICATION_MODE_NONE)
            .build()
        // A TeX error whose message is not known yet (laid out on the main thread) is laid out again next time.
        if (!missingMessage[0]) layouts.put(data, layout)
        return layout
    }

    /** Width the text needs on one line per paragraph (points; converted handwriting boxes). */
    fun naturalWidth(data: TextData): Double {
        val wide = data.copy(frame = data.frame.copy(w = 4000.0))
        val l = layout(wide)
        var w = 0f
        for (i in 0 until l.lineCount) w = max(w, l.getLineWidth(i))
        return ceil(w / K.toDouble())
    }

    /** Distance from the top of the box to its first baseline (points). */
    fun firstBaselineOffset(data: TextData): Double {
        val l = layout(data)
        return if (l.lineCount == 0) data.size else l.getLineBaseline(0) / K.toDouble()
    }

    /**
     * Laid-out characters of a text box (page points), for the handwriting gestures over typed text. Only for boxes
     * whose shown text is their source (plain text, or Markdown without markup), as on Mac and iPad.
     */
    fun characterBoxes(data: TextData): List<HandwritingLayout.CharBox>? {
        if (data.frame.w <= 0) return null
        val l = layout(data)
        val text = l.text.toString()
        if (text != data.markdown) return null
        val out = ArrayList<HandwritingLayout.CharBox>()
        var i = 0
        while (i < text.length) {
            val end = if (Character.isHighSurrogate(text[i]) && i + 1 < text.length) i + 2 else i + 1
            if (text[i] != '\n') {
                val line = l.getLineForOffset(i)
                val x0 = l.getPrimaryHorizontal(i)
                val x1 = if (end < text.length && l.getLineForOffset(end) == line) l.getPrimaryHorizontal(end) else l.getLineRight(line)
                val top = l.getLineTop(line) / K.toDouble()
                val bottom = l.getLineBottom(line) / K.toDouble()
                out += HandwritingLayout.CharBox(
                    i, end,
                    dev.libreta.core.Rect(data.frame.x + min(x0, x1) / K, data.frame.y + top, kotlin.math.abs(x1 - x0) / K.toDouble(), bottom - top),
                    text[i] == ' ',
                )
            }
            i = end
        }
        return out
    }

    /** A cover label (CoverRenderer): wrapped, centered lines within the frame, the last one ellipsized. */
    fun drawLabel(canvas: Canvas, text: String, frame: dev.libreta.core.Rect, size: Double, color: RGBAColor, weight: Int) {
        if (frame.w <= 0 || size <= 0) return
        val paint = TextPaint(Paint.ANTI_ALIAS_FLAG or Paint.SUBPIXEL_TEXT_FLAG or Paint.LINEAR_TEXT_FLAG)
        paint.textSize = (size * K).toFloat()
        paint.color = argb(color)
        paint.typeface = Typeface.create(Typeface.DEFAULT, if (weight >= 600) 700 else 400, false)
        val width = max(1, (frame.w * K).toInt())
        val lineHeight = paint.fontMetrics.let { it.descent - it.ascent }
        val maxLines = max(1, ((frame.h + size * 0.3) * K / lineHeight).toInt())
        val layout = StaticLayout.Builder.obtain(text, 0, text.length, paint, width)
            .setAlignment(Layout.Alignment.ALIGN_CENTER)
            .setIncludePad(false)
            .setMaxLines(maxLines)
            .setEllipsize(TextUtils.TruncateAt.END)
            .build()
        canvas.save()
        canvas.translate(frame.x.toFloat(), frame.y.toFloat())
        canvas.scale(1 / K, 1 / K)
        layout.draw(canvas)
        canvas.restore()
    }

    fun argb(hex: String): Int = argb(RGBAColor.parse(hex) ?: RGBAColor.black)

    fun rgba(argb: Int) = RGBAColor((argb shr 16) and 0xFF, (argb shr 8) and 0xFF, argb and 0xFF, argb ushr 24)

    fun argb(c: RGBAColor): Int = (c.a shl 24) or (c.r shl 16) or (c.g shl 8) or c.b

    private fun alignment(a: TextAlign) = when (a) {
        TextAlign.CENTER -> Layout.Alignment.ALIGN_CENTER
        TextAlign.RIGHT -> Layout.Alignment.ALIGN_OPPOSITE
        else -> Layout.Alignment.ALIGN_NORMAL
    }

    /**
     * A TeX error message split into prose and the TeX it quotes (`true`): a backslash with the ASCII letters after it
     * («\frac»), or with the one character after it («\{»). The Apple drawers' `errorMessageRuns`.
     */
    fun errorMessageRuns(message: String): List<Pair<String, Boolean>> {
        val out = ArrayList<Pair<String, Boolean>>()
        val prose = StringBuilder()
        var i = 0
        fun asciiLetter(c: Char) = c in 'a'..'z' || c in 'A'..'Z'
        while (i < message.length) {
            if (message[i] != '\\') { prose.append(message[i]); i++; continue }
            var j = i + 1
            if (j < message.length) {
                if (asciiLetter(message[j])) { while (j < message.length && asciiLetter(message[j])) j++ }
                else j += if (Character.isHighSurrogate(message[j]) && j + 1 < message.length) 2 else 1
            }
            if (prose.isNotEmpty()) { out += prose.toString() to false; prose.clear() }
            out += message.substring(i, j) to true
            i = j
        }
        if (prose.isNotEmpty()) out += prose.toString() to false
        return out
    }

    // MARK: Building the styled text

    private data class Style(
        val font: TextFont,
        val size: Double,
        val color: Int,
        val bold: Boolean = false,
        val italic: Boolean = false,
        val mono: Boolean = false,
        val strike: Boolean = false,
        val alignment: TextAlign? = null,
        val indent: Double = 0.0,
        val hang: Double = 0.0,
    )

    /** Font, size and style of a run (the paint's own values are replaced, so runs never inherit by accident). */
    internal class RunStyle(val typeface: Typeface, val sizePx: Float) : MetricAffectingSpan() {
        override fun updateMeasureState(p: TextPaint) = apply(p)
        override fun updateDrawState(p: TextPaint) = apply(p)
        private fun apply(p: TextPaint) {
            p.typeface = typeface
            p.textSize = sizePx
        }
    }

    /** Room for a typeset formula on the line; draws its cached SVG paths there. */
    internal class MathRun(val math: MathCache, val color: RGBAColor) : ReplacementSpan() {
        override fun getSize(paint: Paint, text: CharSequence?, start: Int, end: Int, fm: Paint.FontMetricsInt?): Int {
            if (fm != null) {
                val ascent = -ceil(math.height * K).toInt()
                val descent = ceil(max(0.0, math.depth) * K).toInt()
                fm.ascent = minOf(fm.ascent, ascent)
                fm.top = minOf(fm.top, ascent)
                fm.descent = maxOf(fm.descent, descent)
                fm.bottom = maxOf(fm.bottom, descent)
            }
            return ceil(math.width * K).toInt()
        }

        override fun draw(canvas: Canvas, text: CharSequence?, start: Int, end: Int, x: Float, top: Int, y: Int, bottom: Int, paint: Paint) {
            canvas.save()
            canvas.scale(K, K)
            // Back in points here (the layout runs at K×).
            val origin = Point((x / K).toDouble(), (y / K).toDouble() - math.height)
            DisplayListPainter.drawItems(canvas, MathSvg.items(math, origin, color), null, PaintContext.vector)
            canvas.restore()
        }
    }

    private fun builder(): SpannableStringBuilder = SpannableStringBuilder()

    private fun append(out: SpannableStringBuilder, text: String, s: Style) {
        if (text.isEmpty()) return
        val start = out.length
        out.append(text)
        val end = out.length
        val font = if (s.mono) TextFont.MONO else s.font
        out.setSpan(RunStyle(Fonts.typeface(font, s.bold, s.italic), (s.size * K).toFloat()), start, end, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        out.setSpan(ForegroundColorSpan(s.color), start, end, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        if (s.strike) out.setSpan(StrikethroughSpan(), start, end, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
    }

    private fun plain(data: TextData): SpannableStringBuilder {
        val out = builder()
        append(out, data.markdown, Style(data.font, data.size, argb(data.color)))
        return out
    }

    private fun markdown(data: TextData, missingMessage: BooleanArray = BooleanArray(1)): SpannableStringBuilder {
        val color = RGBAColor.parse(data.color) ?: RGBAColor.black
        val base = Style(data.font, data.size, argb(color))
        val out = builder()
        val text = data.markdown.replace("\r\n", "\n").replace('\r', '\n')

        // Display formulas become their own paragraphs (placeholder lines U+E002 <n>).
        val displays = ArrayList<MathSpan>()
        val source = StringBuilder()
        var cursor = 0
        for (span in MathTypesetter.spans(text)) {
            if (!span.display) continue
            source.append(text, cursor, span.from).append("\n").append(displays.size).append('\n')
            displays += span
            cursor = span.to
        }
        source.append(text.substring(cursor))

        var first = true
        var paragraphStart = 0
        var paragraphStyle: Style = base
        fun endParagraph() {
            if (first) return
            applyParagraph(out, paragraphStart, out.length, paragraphStyle, data)
        }
        fun newParagraph(style: Style) {
            if (!first) {
                applyParagraph(out, paragraphStart, out.length, paragraphStyle, data)
                append(out, "\n", base)
            }
            first = false
            paragraphStart = out.length
            paragraphStyle = style
        }
        fun appendMath(tex: String, display: Boolean, style: Style) {
            val m = data.math.firstOrNull { it.tex == tex && it.display == display }
            if (m == null) {
                // A TeX error (docs/SPEC.md "Math"): the source in red with MathJax's message.
                append(out, if (display) "$$$tex$$" else "$$tex$", style.copy(color = errorColor, mono = true, strike = false))
                val message = MathErrors.message(tex, display)
                if (message == null) missingMessage[0] = !MathErrors.known(tex, display)
                else {
                    // MathJax's message in red, upright, with the TeX it quotes («\foo») in the source's monospace, as
                    // the Apple drawer (review round 6: in italic sans the backslash read as a bar, «|foo»).
                    val prose = style.copy(color = errorColor, italic = false, strike = false)
                    for ((piece, quoted) in errorMessageRuns(" ($message)")) append(out, piece, prose.copy(mono = quoted))
                }
                return
            }
            // The cache is typeset at the box's size: a formula takes its run's size (a formula in a heading is
            // heading-sized), the cached SVG rescaled as the Apple drawer does (review round 5).
            val sized = if (style.size == data.size) m else MathSvg.rescaled(m, style.size) ?: m
            val start = out.length
            out.append("￼")
            out.setSpan(MathRun(sized, rgba(style.color)), start, out.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        }

        var inFence = false
        var fence = ""
        for (line in source.split('\n')) {
            val trimmed = line.trim(' ', '\t')
            if (trimmed.startsWith("```") || trimmed.startsWith("~~~")) {
                val marker = trimmed.take(3)
                if (!inFence) { inFence = true; fence = marker; continue }
                if (marker == fence) { inFence = false; continue }
            }
            if (inFence) {
                val s = base.copy(mono = true, size = base.size * 0.92, alignment = TextAlign.LEFT)
                newParagraph(s)
                append(out, line, s)
                continue
            }
            if (trimmed.startsWith("")) {
                val n = trimmed.drop(1).toIntOrNull()
                if (n != null && n < displays.size) {
                    val s = base.copy(alignment = TextAlign.CENTER)
                    newParagraph(s)
                    appendMath(displays[n].tex, true, s)
                    continue
                }
            }
            if (trimmed.isEmpty()) {
                if (!first && !out.endsWith("\n\n")) {
                    newParagraph(base)
                }
                continue
            }
            if (isTableSeparator(trimmed)) continue
            var s = base
            var body = trimmed
            if (isThematicBreak(trimmed)) {
                val r = base.copy(color = (base.color and 0x00FFFFFF) or (110 shl 24), alignment = TextAlign.CENTER)
                newParagraph(r)
                append(out, "—".repeat(12), r)
                continue
            }
            var quoted = false
            while (body.startsWith(">")) { body = body.drop(1).trimStart(' '); quoted = true }
            if (quoted) {
                val a = ((base.color ushr 24) * 0.65).toInt()
                s = s.copy(color = (s.color and 0x00FFFFFF) or (a shl 24), indent = s.indent + s.size, italic = true)
            }
            val hashes = body.takeWhile { it == '#' }.length
            var bullet: String? = null
            if (hashes in 1..6 && body.getOrNull(hashes) == ' ') {
                body = body.drop(hashes).trimStart(' ').trimEnd('#')
                s = s.copy(bold = true, size = base.size * listOf(1.6, 1.35, 1.15, 1.05, 1.0, 0.95)[hashes - 1])
            } else {
                val marker = listMarker(body)
                if (marker != null) {
                    body = body.drop(marker.first)
                    bullet = marker.second ?: "•"
                    if (body.startsWith("[ ] ")) { bullet = "☐"; body = body.drop(4) }
                    else if (body.startsWith("[x] ") || body.startsWith("[X] ")) { bullet = "☑"; body = body.drop(4) }
                    s = s.copy(indent = s.indent + s.size * 1.4, hang = s.size * 1.4)
                }
            }
            newParagraph(s)
            if (bullet != null) append(out, "$bullet\t", s)
            if (body.startsWith("|") || body.contains(" | ")) {
                val cells = body.split('|').map { it.trim(' ', '\t') }.toMutableList()
                if (cells.firstOrNull() == "") cells.removeAt(0)
                if (cells.lastOrNull() == "") cells.removeAt(cells.size - 1)
                body = cells.joinToString("\t")
            }
            appendInline(body, s, out) { t, d, st -> appendMath(t, d, st) }
        }
        endParagraph()
        return out
    }

    private fun applyParagraph(out: SpannableStringBuilder, start: Int, end: Int, s: Style, data: TextData) {
        if (end <= start) return
        val flags = Spanned.SPAN_PARAGRAPH
        val endIncl = minOf(out.length, end)
        s.alignment?.let { a ->
            if (a != data.align) out.setSpan(AlignmentSpan.Standard(alignment(a)), start, endIncl, flags.takeIf { endIncl == out.length || out[endIncl - 1] == '\n' } ?: Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        }
        if (s.indent > 0) {
            val rest = (s.indent * K).toInt()
            val firstLine = ((s.indent - s.hang) * K).toInt()
            out.setSpan(LeadingMarginSpan.Standard(firstLine, rest), start, endIncl, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
            if (s.hang > 0) out.setSpan(TabStopSpan.Standard(rest), start, endIncl, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        }
    }

    /**
     * Inline Markdown: `\x` escapes, code spans, `**`/`__` bold, `*`/`_` italic, `~~` strike, links and images (their
     * text), inline formulas. Emphasis opens and closes on top of the paragraph's style (bold = the paragraph's bold or
     * an open `**`), so `**b**` inside a heading or a bold run stays bold, as in CommonMark.
     */
    private fun appendInline(text: String, base: Style, out: SpannableStringBuilder, math: (String, Boolean, Style) -> Unit) {
        val spans = MathTypesetter.spans(text).filter { !it.display }
        var style = base
        var strong = false
        var emphasis = false
        var struck = false
        fun restyle() {
            style = base.copy(bold = base.bold || strong, italic = base.italic || emphasis, strike = base.strike || struck)
        }
        val buffer = StringBuilder()
        fun flush() {
            if (buffer.isEmpty()) return
            append(out, buffer.toString(), style)
            buffer.setLength(0)
        }
        fun at(k: Int): Char? = if (k in text.indices) text[k] else null
        var i = 0
        var spanIndex = 0
        while (i < text.length) {
            if (spanIndex < spans.size && spans[spanIndex].from == i) {
                flush()
                math(spans[spanIndex].tex, false, style)
                i = spans[spanIndex].to
                spanIndex++
                continue
            }
            while (spanIndex < spans.size && spans[spanIndex].from < i) spanIndex++
            val c = text[i]
            if (c == '\\' && at(i + 1)?.let { it.code < 128 && "!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~".contains(it) } == true) {
                buffer.append(text[i + 1]); i += 2; continue
            }
            if (c == '`') {
                val close = text.indexOf('`', i + 1)
                if (close > i) {
                    flush()
                    append(out, text.substring(i + 1, close), style.copy(mono = true))
                    i = close + 1
                    continue
                }
            }
            if ((c == '*' || c == '_') && at(i + 1) == c) { flush(); strong = !strong; restyle(); i += 2; continue }
            if (c == '~' && at(i + 1) == '~') { flush(); struck = !struck; restyle(); i += 2; continue }
            if (c == '*' || (c == '_' && isBoundary(at(i - 1)) != isBoundary(at(i + 1)))) {
                flush(); emphasis = !emphasis; restyle(); i += 1; continue
            }
            if (c == '!' && at(i + 1) == '[') { i += 1; continue }
            if (c == '[') {
                val close = text.indexOf(']', i + 1)
                if (close > i && at(close + 1) == '(') {
                    val paren = text.indexOf(')', close + 1)
                    if (paren > close) {
                        buffer.append(text, i + 1, close)
                        i = paren + 1
                        continue
                    }
                }
            }
            buffer.append(c)
            i++
        }
        flush()
    }

    private fun isBoundary(c: Char?): Boolean = c == null || !c.isLetterOrDigit()

    private fun listMarker(s: String): Pair<Int, String?>? {
        if (s.startsWith("- ") || s.startsWith("* ") || s.startsWith("+ ")) return 2 to null
        val digits = s.takeWhile { it in '0'..'9' }
        if (digits.isNotEmpty() && digits.length <= 9) {
            val rest = s.drop(digits.length)
            if (rest.startsWith(". ") || rest.startsWith(") ")) return (digits.length + 2) to "$digits."
        }
        return null
    }

    private fun isTableSeparator(t: String): Boolean {
        if (!t.contains('-') || !(t.contains('|') || t.startsWith(":"))) return false
        return t.all { it in "|-: " }
    }

    private fun isThematicBreak(t: String): Boolean {
        val compact = t.filter { it != ' ' }
        if (compact.length < 3) return false
        val f = compact.first()
        if (f !in "-*_") return false
        return compact.all { it == f }
    }
}
