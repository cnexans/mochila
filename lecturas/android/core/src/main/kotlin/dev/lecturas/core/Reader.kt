package dev.lecturas.core

import dev.libreta.core.ExtractionLimits
import dev.libreta.core.JsonValue
import dev.libreta.core.PdfExtractionSession
import dev.libreta.core.PdfFile
import dev.libreta.core.PdfImporter
import dev.libreta.core.PdfLimits
import dev.libreta.core.PdfLink
import dev.libreta.core.PdfLinks
import dev.libreta.core.PdfOutline
import dev.libreta.core.PdfOutlineEntry
import dev.libreta.core.PdfPageLabelRange
import dev.libreta.core.PdfPageLabels
import dev.libreta.core.PdfTextExtractor
import dev.libreta.core.session
import java.io.File
import java.text.Normalizer

// Reader/PositionedText.swift, PDFBook.swift, HighlightAnchor.swift (builders) and InBookSearch.swift of LecturasCore.

/** A PDF page's text with one quad per UTF-16 unit (Swift `PositionedText`); null quads for inserted units. */
data class PositionedText(val text: String, val quads: List<List<Double>?>) {
    /** True when no unit has geometry (a scanned page). */
    val isEmpty: Boolean get() = quads.none { it != null }

    val json: JsonValue
        get() = obj(
            "text" to JsonValue.Str(text),
            "quads" to arr(quads.map { q -> q?.let { arr(it.map { v -> JsonValue.Num(v) }) } ?: JsonValue.Null }),
        )
}

/** Unicode `White_Space` (Swift `Unicode.Scalar.Properties.isWhitespace`). */
internal fun isUnicodeWhitespace(cp: Int): Boolean = when (cp) {
    in 0x09..0x0D, 0x20, 0x85, 0xA0, 0x1680, in 0x2000..0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000 -> true
    else -> false
}

/** Letters, numbers (any numeric type) and marks: the token characters of the in-book search. */
internal fun isTokenScalar(cp: Int): Boolean {
    if (Character.isAlphabetic(cp)) return true
    return when (Character.getType(cp)) {
        Character.DECIMAL_DIGIT_NUMBER.toInt(), Character.LETTER_NUMBER.toInt(), Character.OTHER_NUMBER.toInt(),
        Character.NON_SPACING_MARK.toInt(), Character.COMBINING_SPACING_MARK.toInt(), Character.ENCLOSING_MARK.toInt(),
        -> true
        else -> Character.getNumericValue(cp) != -1 && Character.getType(cp) == Character.OTHER_LETTER.toInt()
    }
}

/** Text selection and highlight geometry over positioned text (Swift `TextSelection`, D32). */
object TextSelection {
    const val MAX_SCALARS = HighlightAnchor.MAX_TEXT

    private class Box(q: List<Double>) {
        val minX = minOf(q[0], q[2], q[4], q[6])
        val maxX = maxOf(q[0], q[2], q[4], q[6])
        val minY = minOf(q[1], q[3], q[5], q[7])
        val maxY = maxOf(q[1], q[3], q[5], q[7])
        val area get() = (maxX - minX) * (maxY - minY)
        fun contains(x: Double, y: Double) = x >= minX && x <= maxX && y >= minY && y <= maxY
        fun distance(x: Double, y: Double): Pair<Double, Double> {
            val dx = if (x < minX) minX - x else if (x > maxX) x - maxX else 0.0
            val dy = if (y < minY) minY - y else if (y > maxY) y - maxY else 0.0
            return dy to dx
        }
    }

    /** The positioned text of a page (1-based) of a stored PDF book. */
    fun positionedText(library: Library, bookId: String, page: Int): PositionedText = PdfBook.open(library, bookId).use { book ->
        if (page < 1 || page > book.pageCount) throw Errors.invalid("La página $page no existe (el libro tiene ${book.pageCount})")
        book.positionedText(page)
    }

    /** The unit under a point (see the Swift doc); null without geometry. */
    fun index(t: PositionedText, x: Double, y: Double, nearest: Boolean = true): Int? {
        var best: Int? = null
        var bestArea = Double.POSITIVE_INFINITY
        t.quads.forEachIndexed { i, q ->
            if (q == null) return@forEachIndexed
            val b = Box(q)
            if (b.contains(x, y) && b.area < bestArea) { best = i; bestArea = b.area }
        }
        if (best != null || !nearest) return best
        // Text lines as boxes (units with geometry between line breaks), then the line, then its nearest unit.
        class Line(var minX: Double, var minY: Double, var maxX: Double, var maxY: Double, val first: Int, var last: Int) {
            fun distance(): Pair<Double, Double> {
                val dx = if (x < minX) minX - x else if (x > maxX) x - maxX else 0.0
                val dy = if (y < minY) minY - y else if (y > maxY) y - maxY else 0.0
                return dy to dx
            }
            val height get() = maxY - minY
        }
        val lines = ArrayList<Line>()
        var current: Line? = null
        val text = t.text
        for (i in text.indices) {
            if (text[i] == '\n') { current?.let { lines.add(it) }; current = null; continue }
            val q = t.quads.getOrNull(i) ?: continue
            val b = Box(q)
            val c = current
            if (c != null) {
                c.minX = minOf(c.minX, b.minX); c.maxX = maxOf(c.maxX, b.maxX)
                c.minY = minOf(c.minY, b.minY); c.maxY = maxOf(c.maxY, b.maxY)
                c.last = i
            } else {
                current = Line(b.minX, b.minY, b.maxX, b.maxY, i, i)
            }
        }
        current?.let { lines.add(it) }
        if (lines.isEmpty()) return null
        var chosen: Int? = null
        var rowK = -1
        var rowDx = Double.POSITIVE_INFINITY
        lines.forEachIndexed { k, l ->
            val d = l.distance()
            if (d.first == 0.0 && (rowK < 0 || d.second < rowDx)) { rowK = k; rowDx = d.second }
        }
        if (rowK >= 0) {
            val l = lines[rowK]
            // Lines of another column straight above or below the point, close by (Swift).
            var bestDy = Double.POSITIVE_INFINITY
            var blocker = -1
            lines.forEachIndexed { m, o ->
                if (m == rowK) return@forEachIndexed
                val d = o.distance()
                val overlaps = o.minX <= l.maxX && l.minX <= o.maxX
                if (d.second == 0.0 && !overlaps && d.first <= 1.5 * maxOf(l.height, o.height) && d.first < bestDy) { blocker = m; bestDy = d.first }
            }
            chosen = if (blocker >= 0) blocker else rowK
        }
        if (chosen == null) {
            var bestD = Double.POSITIVE_INFINITY
            lines.forEachIndexed { k, l ->
                val d = l.distance()
                val e = d.first * d.first + d.second * d.second
                if (e < bestD) { chosen = k; bestD = e }
            }
        }
        val k = chosen ?: return null
        var bd0 = Double.POSITIVE_INFINITY
        var bd1 = Double.POSITIVE_INFINITY
        for (i in lines[k].first..lines[k].last) {
            val q = t.quads[i] ?: continue
            val d = Box(q).distance(x, y)
            if (d.first < bd0 || (d.first == bd0 && d.second < bd1)) { best = i; bd0 = d.first; bd1 = d.second }
        }
        return best
    }

    fun isWord(cp: Int): Boolean = isWordScalar(cp)

    /** The scalar containing UTF-16 unit `i` (the high surrogate's scalar for a low surrogate). */
    internal fun scalar(i: Int, units: CharSequence): Int? {
        if (i < 0 || i >= units.length) return null
        val u = units[i]
        if (Character.isLowSurrogate(u) && i > 0 && Character.isHighSurrogate(units[i - 1])) return Character.toCodePoint(units[i - 1], u)
        if (Character.isHighSurrogate(u) && i + 1 < units.length && Character.isLowSurrogate(units[i + 1])) return Character.toCodePoint(u, units[i + 1])
        // Swift's `Unicode.Scalar(UInt16)` is nil for a lone surrogate.
        if (Character.isSurrogate(u)) return null
        return u.code
    }

    internal fun extendToWords(lo: Int, hi: Int, units: CharSequence): Pair<Int, Int> {
        fun word(i: Int) = scalar(i, units)?.let(::isWord) ?: false
        var a = lo
        var b = hi
        if (a < units.length && Character.isLowSurrogate(units[a]) && a > 0) a -= 1
        while (a > 0 && word(a) && word(a - 1)) { a -= 1; if (Character.isLowSurrogate(units[a]) && a > 0) a -= 1 }
        if (b > 0 && b < units.length && Character.isLowSurrogate(units[b])) b += 1
        while (b < units.length && b > 0 && word(b) && word(b - 1)) { b += 1; if (b < units.length && Character.isLowSurrogate(units[b])) b += 1 }
        return a to b
    }

    internal fun trim(lo: Int, hi: Int, units: CharSequence): Pair<Int, Int> {
        var a = lo
        var b = hi
        fun space(i: Int) = scalar(i, units)?.let(::isUnicodeWhitespace) ?: false
        while (a < b && space(a)) a += 1
        while (b > a && space(b - 1)) b -= 1
        return a to b
    }

    internal fun clamp(lo: Int, hi: Int, units: String, forward: Boolean): Pair<Int, Int> {
        val text = units.substring(lo, hi)
        val starts = ArrayList<Int>()
        var k = 0
        while (k < text.length) {
            starts.add(k)
            val cp = text.codePointAt(k)
            k += Character.charCount(cp)
        }
        if (starts.size <= MAX_SCALARS) return lo to hi
        if (forward) return lo to lo + starts[MAX_SCALARS]
        return lo + starts[starts.size - MAX_SCALARS] to hi
    }

    /** D32 range between two points (UTF-16 offsets); null without geometry or for an empty range. */
    fun range(text: PositionedText, fromX: Double, fromY: Double, toX: Double, toY: Double): IntRange? {
        val i = index(text, fromX, fromY) ?: return null
        val j = index(text, toX, toY) ?: return null
        val units = text.text
        val lo = minOf(i, j)
        val hi = maxOf(i, j) + 1
        var (a, b) = extendToWords(lo, minOf(units.length, hi), units)
        trim(a, b, units).let { a = it.first; b = it.second }
        if (a >= b) return null
        clamp(a, b, units, i <= j).let { a = it.first; b = it.second }
        return a until b
    }

    /** The word under a point (long-press selection); null on whitespace, punctuation or empty space. */
    fun word(text: PositionedText, x: Double, y: Double): IntRange? {
        val i = index(text, x, y, nearest = false) ?: return null
        val units = text.text
        val s = scalar(i, units) ?: return null
        if (!isWord(s)) return null
        val (a, b) = extendToWords(i, i + 1, units)
        return if (a < b) a until b else null
    }

    /** One quad per visual line of a range (see the Swift doc). */
    fun lineQuads(text: PositionedText, from: Int, to: Int): List<List<Double>> {
        val units = text.text
        val lo = maxOf(0, from)
        val hi = minOf(to, text.quads.size)
        if (lo >= hi) return emptyList()
        val groups = ArrayList<List<List<Double>>>()
        var current = ArrayList<List<Double>>()
        // Frame: o, u, n, h, c.
        var framed = false
        var ox = 0.0; var oy = 0.0; var fux = 0.0; var fuy = 0.0; var fnx = 0.0; var fny = 0.0; var fh = 0.0; var fcx = 0.0; var fcy = 0.0
        var lastStart = Double.NEGATIVE_INFINITY
        fun cx(q: List<Double>) = (q[0] + q[2] + q[4] + q[6]) / 4
        fun cy(q: List<Double>) = (q[1] + q[3] + q[5] + q[7]) / 4
        fun flush() {
            if (current.isNotEmpty()) groups.add(current)
            current = ArrayList()
            framed = false
        }
        for (i in lo until hi) {
            if (i < units.length && units[i].code == 10) { flush(); continue }
            val q = text.quads[i] ?: continue
            if (framed) {
                val perp = (cx(q) - fcx) * fnx + (cy(q) - fcy) * fny
                val along = (q[0] - ox) * fux + (q[1] - oy) * fuy
                if (Math.abs(perp) > 0.6 * fh || along < lastStart - fh) {
                    flush()
                } else {
                    current.add(q)
                    lastStart = along
                    continue
                }
            }
            var ux = q[2] - q[0]
            var uy = q[3] - q[1]
            val len = Math.sqrt(ux * ux + uy * uy)
            if (len < 0.01) { ux = 1.0; uy = 0.0 } else { ux /= len; uy /= len }
            val hx = q[6] - q[0]
            val hy = q[7] - q[1]
            val h = maxOf(0.01, Math.sqrt(hx * hx + hy * hy))
            framed = true
            ox = q[0]; oy = q[1]; fux = ux; fuy = uy; fnx = -uy; fny = ux; fh = h; fcx = cx(q); fcy = cy(q)
            current = arrayListOf(q)
            lastStart = 0.0
        }
        flush()
        return groups.map(::unionQuad)
    }

    internal fun unionQuad(quads: List<List<Double>>): List<Double> {
        val q0 = quads[0]
        var ux = q0[2] - q0[0]
        var uy = q0[3] - q0[1]
        val len = Math.sqrt(ux * ux + uy * uy)
        if (len < 0.01) { ux = 1.0; uy = 0.0 } else { ux /= len; uy /= len }
        val nx = -uy
        val ny = ux
        val ox = q0[0]
        val oy = q0[1]
        var minU = Double.POSITIVE_INFINITY
        var maxU = Double.NEGATIVE_INFINITY
        var minN = Double.POSITIVE_INFINITY
        var maxN = Double.NEGATIVE_INFINITY
        for (q in quads) {
            for (k in 0 until 4) {
                val dx = q[2 * k] - ox
                val dy = q[2 * k + 1] - oy
                val a = dx * ux + dy * uy
                val b = dx * nx + dy * ny
                minU = swiftMin(minU, a); maxU = swiftMax(maxU, a); minN = swiftMin(minN, b); maxN = swiftMax(maxN, b)
            }
        }
        val upperSign = ((q0[6] - ox) * nx + (q0[7] - oy) * ny) <= 0
        val lower = if (upperSign) maxN else minN
        val upper = if (upperSign) minN else maxN
        fun p(a: Double, b: Double) = listOf(round2(ox + a * ux + b * nx), round2(oy + a * uy + b * ny))
        return p(minU, lower) + p(maxU, lower) + p(maxU, upper) + p(minU, upper)
    }

    /** The text of a range (UTF-16 offsets, clamped). */
    fun substring(s: String, from: Int, to: Int): String {
        val lo = maxOf(0, minOf(from, s.length))
        val hi = maxOf(lo, minOf(to, s.length))
        return s.substring(lo, hi)
    }

    /** D32 selection rules on any text (`a` = drag start's unit, `b` = current one). */
    fun range(text: String, a: Int, b: Int): IntRange? {
        if (text.isEmpty()) return null
        val i = maxOf(0, minOf(a, text.length - 1))
        val j = maxOf(0, minOf(b, text.length - 1))
        val lo = minOf(i, j)
        val hi = maxOf(i, j) + 1
        var (x, y) = extendToWords(lo, hi, text)
        trim(x, y, text).let { x = it.first; y = it.second }
        if (x >= y) return null
        clamp(x, y, text, i <= j).let { x = it.first; y = it.second }
        return x until y
    }

    data class EpubSelection(val start: EpubPoint, val end: EpubPoint, val range: IntRange)

    /** EPUB selection (D32) between two text-map points; null when a point does not resolve or the range is empty. */
    fun epubRange(document: SanitizedDocument, from: EpubPoint, to: EpubPoint): EpubSelection? {
        val map = document.textMap
        val a = map.offset(from) ?: return null
        val b = map.offset(to) ?: return null
        val bb = if (b > a) b - 1 else b
        val r = range(map.text, a, bb) ?: return null
        return EpubSelection(map.point(r.first), map.point(r.last + 1, end = true), r)
    }
}

/** Swift `min` / `max` on doubles (NaN handling as Swift: the first argument when unordered). */
private fun swiftMin(a: Double, b: Double) = if (b < a) b else a
private fun swiftMax(a: Double, b: Double) = if (b > a) b else a

/** Builders and EPUB re-anchoring of [HighlightAnchor] (Swift `HighlightAnchor.pdf/epub`, `reanchored(in:)`). */
object HighlightAnchors {
    /** A text highlight of `[from, to)` on PDF page `page`; null for an empty range. */
    fun pdf(page: Int, text: PositionedText, from: Int, to: Int): HighlightAnchor? {
        val lo = maxOf(0, from)
        val hi = minOf(text.text.length, to)
        if (lo >= hi) return null
        val (p, s) = HighlightAnchor.context(text.text, lo, hi)
        return HighlightAnchor.PdfText(page, lo, hi, TextSelection.substring(text.text, lo, hi), p, s, TextSelection.lineQuads(text, lo, hi))
    }

    /** `reanchored(pageText:)` with the positioned text: a moved highlight also gets new quads. */
    fun reanchored(anchor: HighlightAnchor, text: PositionedText): Pair<HighlightAnchor, Boolean> {
        val (a, changed) = anchor.reanchored(text.text)
        if (!changed || a !is HighlightAnchor.PdfText) return a to changed
        return a.copy(quads = TextSelection.lineQuads(text, a.start, a.end)) to true
    }

    /** A text highlight of the body range `[from, to)` of spine item `spine`; null for an empty range. */
    fun epub(spine: Int, document: SanitizedDocument, from: Int, to: Int): HighlightAnchor? {
        val text = document.textMap.text
        val lo = maxOf(0, from)
        val hi = minOf(text.length, to)
        if (lo >= hi) return null
        val (p, s) = HighlightAnchor.context(text, lo, hi)
        return HighlightAnchor.Epub(
            spine, document.textMap.point(lo), document.textMap.point(hi, end = true), TextSelection.substring(text, lo, hi), p, s,
        )
    }

    /** EPUB re-anchoring (D26). */
    fun reanchored(anchor: HighlightAnchor, document: SanitizedDocument): Pair<HighlightAnchor, Boolean> {
        if (anchor !is HighlightAnchor.Epub) return anchor to false
        val map = document.textMap
        val a = map.offset(anchor.start) ?: -1
        val b = map.offset(anchor.end) ?: -1
        val r = HighlightAnchor.relocate(map.text, a, b, anchor.exact, anchor.prefix, anchor.suffix) ?: return anchor to false
        return anchor.copy(start = map.point(r.first), end = map.point(r.last + 1, end = true)) to true
    }

    /** The body range of an EPUB anchor in a document, null when its points do not resolve. */
    fun bodyRange(anchor: HighlightAnchor, document: SanitizedDocument): IntRange? {
        if (anchor !is HighlightAnchor.Epub) return null
        val a = document.textMap.offset(anchor.start) ?: return null
        val b = document.textMap.offset(anchor.end) ?: return null
        return if (a < b) a until b else null
    }
}

/** A link on a PDF page for the reader (A5; Swift `ReaderLink`). */
data class ReaderLink(val rect: List<Double>, val target: Target) {
    sealed class Target {
        data class Page(val page: Int, val x: Double?, val y: Double?) : Target()
        data class Uri(val uri: String) : Target()
        object Unsupported : Target()
    }

    val json: JsonValue
        get() {
            val o = linkedMapOf<String, JsonValue>("rect" to arr(rect.map { JsonValue.Num(it) }))
            when (target) {
                is Target.Page -> {
                    o["page"] = num(target.page)
                    o["point"] = target.x?.let { x -> arr(listOf(JsonValue.Num(x), JsonValue.Num(target.y ?: 0.0))) } ?: JsonValue.Null
                }
                is Target.Uri -> o["uri"] = JsonValue.Str(target.uri)
                Target.Unsupported -> o["unsupported"] = JsonValue.Bool(true)
            }
            return JsonValue.Obj(o)
        }
}

/**
 * An open PDF book for the reader (Swift `PDFBook`): one parsed document and one extraction session (Lecturas'
 * limits). Positioned pages are cached (the last 12). Not thread-safe.
 */
class PdfBook(val file: PdfFile) : AutoCloseable {
    val session: PdfExtractionSession = PdfTextExtractor.session(file, ExtractionLimits.LECTURAS)
    val pageCount: Int get() = file.pageCount

    private val cache = HashMap<Int, PositionedText>()
    private val order = ArrayList<Int>()
    private var outlineCache: List<OutlineEntry>? = null
    private var labelsCache: List<PdfPageLabelRange>? = null

    /** Opens a PDF file with Lecturas' limits (2 GiB, 10 000 pages) and the heap limit ([openFile]). */
    constructor(path: File) : this(openFile(path))

    override fun close() {
        session.cancel()
        file.close()
    }

    /**
     * The positioned text of page `page` (1-based); empty out of range. Every reading method is synchronized: the app's
     * reader and its in-book search share one open book (one copy of the file in memory, A9).
     */
    @Synchronized
    fun positionedText(page: Int): PositionedText {
        cache[page]?.let { hit ->
            order.remove(page); order.add(page)
            return hit
        }
        val p = session.positioned(page - 1)
        val t = PositionedText(p.text, p.quads.map { q -> q?.toList() })
        cache[page] = t
        order.add(page)
        if (order.size > CACHE_SIZE) cache.remove(order.removeAt(0))
        return t
    }

    /** The plain text of a page (the same string `positionedText` has). */
    @Synchronized
    fun text(page: Int): String = cache[page]?.text ?: session.text(page - 1)

    /** Page size in displayed space (points, `/Rotate` applied); (0, 0) out of range. */
    @Synchronized
    fun pageSize(page: Int): Pair<Double, Double> {
        if (page < 1) return 0.0 to 0.0
        val s = PdfImporter.pageSize(file, page - 1) ?: return 0.0 to 0.0
        return s.width to s.height
    }

    /** The outline (A4) with PDF targets (1-based pages). */
    @Synchronized
    fun outline(): List<OutlineEntry> {
        outlineCache?.let { return it }
        fun map(e: PdfOutlineEntry): OutlineEntry = OutlineEntry(
            e.title, e.pageIndex?.let { OutlineTarget.Pdf(it + 1, e.point?.get(0), e.point?.get(1)) }, e.level, e.children.map(::map),
        )
        val o = PdfOutline.read(file).map(::map)
        outlineCache = o
        return o
    }

    /** The links of a page (A5). */
    @Synchronized
    fun links(page: Int): List<ReaderLink> = PdfLinks.read(file, page - 1).map { l ->
        val t = when (val x = l.target) {
            is PdfLink.Target.Page -> ReaderLink.Target.Page(x.destination.pageIndex + 1, x.destination.point?.get(0), x.destination.point?.get(1))
            is PdfLink.Target.Uri -> ReaderLink.Target.Uri(x.uri)
            PdfLink.Target.Unsupported -> ReaderLink.Target.Unsupported
        }
        ReaderLink(l.rect, t)
    }

    /** The page label ranges (A6), empty when the book has none. */
    @Synchronized
    fun pageLabelRanges(): List<PdfPageLabelRange> {
        labelsCache?.let { return it }
        val r = PdfPageLabels.read(file)
        labelsCache = r
        return r
    }

    fun cancel() = session.cancel()

    companion object {
        const val CACHE_SIZE = 12
        /** Lecturas' PDF limits (Swift `Importer.pdfLimits`): 2 GiB, 10 000 pages. */
        val PDF_LIMITS = PdfLimits(2L shl 30, 10_000)

        /**
         * Kept for callers that still need a whole PDF in memory (none in the core: LibretaCore A9 reads books at
         * random); the message they give.
         */
        const val TOO_BIG_FOR_DEVICE = "El PDF es demasiado grande para este dispositivo"

        /** The heap this process may use (tests replace it). */
        internal var maxHeapBytes: () -> Long = { Runtime.getRuntime().maxMemory() }

        /**
         * The largest PDF a caller may load whole into memory: a third of the heap. The core never does (A9); this
         * stays for app code that hands whole files to platform APIs.
         */
        fun heapLimitBytes(): Long = maxHeapBytes() / 3

        /**
         * [PdfImporter.open] with Lecturas' limits. The file is read at random through LibretaCore's `PdfSource.file`
         * (A9), so a book of any size up to the limits opens whatever the heap (round 2 review: 300 MB books on a
         * 576 MB heap are searched and highlighted).
         */
        fun openFile(path: File): PdfFile = PdfImporter.open(path, PDF_LIMITS)

        /** A stored PDF book of a library (`not_found` for unknown ids, `invalid` for EPUBs). */
        fun open(library: Library, bookId: String): PdfBook {
            val book = library.requireBook(bookId)
            if (book.format != BookFormat.PDF) throw Errors.invalid("«${book.title}» no es un PDF")
            return PdfBook(library.location.bookFile(book.fileName))
        }
    }
}

// MARK: In-book search

/** One hit of the in-book search with its geometry (Swift `InBookHit`). */
data class InBookHit(
    val unit: Int,
    val text: String,
    val matches: List<IntRange>,
    var range: IntRange?,
    var quads: List<List<Double>>,
    var start: EpubPoint?,
    var end: EpubPoint?,
    var label: String?,
    val phrase: Boolean,
) {
    val json: JsonValue
        get() {
            fun r(x: IntRange) = arr(listOf(num(x.first), num(x.last + 1)))
            val o = linkedMapOf<String, JsonValue>(
                "unit" to num(unit), "text" to JsonValue.Str(text), "phrase" to JsonValue.Bool(phrase), "matches" to arr(matches.map(::r)),
            )
            o["range"] = range?.let(::r) ?: JsonValue.Null
            if (quads.isNotEmpty() || start == null) o["quads"] = arr(quads.map { q -> arr(q.map { JsonValue.Num(it) }) })
            val s = start
            val e = end
            if (s != null && e != null) { o["start"] = s.json; o["end"] = e.json }
            label?.let { o["label"] = JsonValue.Str(it) }
            return JsonValue.Obj(o)
        }
}

/** Matching of query terms inside a text (Swift `TermMatcher`). */
object TermMatcher {
    data class Token(val range: IntRange, val text: String)

    fun tokens(s: String): List<Token> {
        val out = ArrayList<Token>()
        var start: Int? = null
        val cur = StringBuilder()
        var k = 0
        while (k < s.length) {
            val cp = s.codePointAt(k)
            val n = Character.charCount(cp)
            if (isTokenScalar(cp)) {
                if (start == null) start = k
                cur.appendCodePoint(cp)
            } else if (start != null) {
                out.add(Token(start until k, cur.toString())); start = null; cur.setLength(0)
            }
            k += n
        }
        if (start != null) out.add(Token(start until k, cur.toString()))
        return out
    }

    fun fold(s: String): String {
        if (s.all { it.code < 0x80 }) {
            val b = StringBuilder(s.length)
            for (c in s) b.append(if (c in 'A'..'Z') c + 32 else c)
            return b.toString()
        }
        val out = StringBuilder()
        val d = Normalizer.normalize(s, Normalizer.Form.NFD)
        var k = 0
        while (k < d.length) {
            val cp = d.codePointAt(k)
            if (Character.getType(cp) != Character.NON_SPACING_MARK.toInt()) out.appendCodePoint(cp)
            k += Character.charCount(cp)
        }
        return TextKey.lower(Normalizer.normalize(out.toString(), Normalizer.Form.NFC))
    }

    private class Term(val folded: String, val prefix: Boolean, val enye: Boolean)

    private fun prepare(terms: List<String>): List<Term> = terms.map { t ->
        val enye = SearchQueryBuilder.hasEnye(t)
        Term(if (enye) TextKey.key(t) else fold(t), TextKey.scalarCount(t) >= 3, enye)
    }

    private class Folded(val text: String) {
        val plain: String by lazy { fold(text) }
        val key: String by lazy { TextKey.key(text) }
    }

    private fun matches(token: Folded, t: Term): Boolean {
        val f = if (t.enye) token.key else token.plain
        return if (t.prefix) f.startsWith(t.folded) else f == t.folded
    }

    fun phraseRanges(text: String, terms: List<String>): List<IntRange> {
        if (terms.size < 2) return emptyList()
        val ts = prepare(terms)
        val tok = tokens(text)
        val folded = tok.map { Folded(it.text) }
        val out = ArrayList<IntRange>()
        var i = 0
        while (i + ts.size <= tok.size) {
            if (ts.indices.all { matches(folded[i + it], ts[it]) }) {
                out.add(tok[i].range.first..tok[i + ts.size - 1].range.last)
                i += ts.size
            } else {
                i += 1
            }
        }
        return out
    }

    fun allTermRanges(text: String, terms: List<String>): List<IntRange> {
        val ts = prepare(terms)
        val tok = tokens(text)
        val found = BooleanArray(ts.size)
        val out = ArrayList<IntRange>()
        for (t in tok) {
            var any = false
            val f = Folded(t.text)
            ts.forEachIndexed { k, term -> if (matches(f, term)) { found[k] = true; any = true } }
            if (any) out.add(t.range)
        }
        return if (found.all { it }) out else emptyList()
    }

    /** The snippet of a match and the match range inside it (see the Swift doc). Ranges are `[from, to)`. */
    fun snippet(text: String, from: Int, to: Int): Pair<String, IntRange> {
        val units = text
        val first = maxOf(0, minOf(from, units.length))
        val rLo = first
        val rHi = maxOf(first, minOf(to, units.length))
        fun tokenChar(i: Int): Boolean = TextSelection.scalar(i, units)?.let(::isTokenScalar) ?: false
        var a = maxOf(0, rLo - 60)
        var b = minOf(units.length, rHi + 100)
        if (a > 0 && tokenChar(a - 1) && tokenChar(a)) while (a < rLo && tokenChar(a)) a += 1
        if (b < units.length && tokenChar(b - 1) && tokenChar(b)) while (b > rHi && tokenChar(b - 1)) b -= 1
        if (a > 0 && a < rLo && Character.isLowSurrogate(units[a])) a += 1
        if (b > rHi && b < units.length && Character.isLowSurrogate(units[b])) b -= 1
        fun isSpace(u: Char): Boolean = !Character.isSurrogate(u) && TextKey.isSpaceOrControl(u.code)
        val out = StringBuilder()
        var lo = 0
        var hi = 0
        var pending = false
        for (k in a until b) {
            val u = units[k]
            val inside = k in rLo until rHi
            if (isSpace(u) && !inside) { pending = true; continue }
            if (pending) { if (out.isNotEmpty()) out.append(' '); pending = false }
            if (k == rLo) lo = out.length
            out.append(if (isSpace(u)) ' ' else u)
            if (k + 1 == rHi) hi = out.length
        }
        if (a > 0) { out.insert(0, '…'); lo += 1; hi += 1 }
        if (b < units.length) out.append('…')
        return out.toString() to (lo until maxOf(lo, hi))
    }
}

object InBookSearch {
    /** Hits of `query` in one book (see the Swift doc of `InBookSearch.run`). */
    fun run(
        library: Library, bookId: String, query: String, limit: Int = 500, geometry: Boolean = true,
        progress: (Int, Int) -> Unit = { _, _ -> }, isCancelled: () -> Boolean = { false },
        openPdf: PdfBook? = null,
        indexedOnly: Boolean = false,
    ): List<InBookHit> {
        val book = library.requireBook(bookId)
        val terms = SearchQueryBuilder.terms(query)
        if (!SearchQueryBuilder.searchesText(terms)) return emptyList()
        // Kotlin only: a reader passes the book it already has open, so a large PDF is not held twice (A9). A PDF this
        // device cannot open (larger than the heap allows, R15) is searched in its indexed text only (`indexedOnly`):
        // hits carry pages and snippets, no geometry.
        val isPdf = book.format == BookFormat.PDF
        val ownPdf = isPdf && openPdf == null && !indexedOnly
        val pdf = if (isPdf) openPdf ?: (if (indexedOnly) null else PdfBook.open(library, bookId)) else null
        val epub = if (book.format == BookFormat.EPUB) EpubBook.open(library, bookId) else null
        try {
            val units: List<Int> = pdf?.let { if (it.pageCount > 0) (1..it.pageCount).toList() else emptyList() }
                ?: if (isPdf) (if (book.pageCount > 0) (1..book.pageCount).toList() else emptyList())
                else (0 until (epub?.spine?.size ?: 0)).toList()
            val indexedUnits = HashSet<Int>()
            val stored = HashMap<Int, String>()
            var phraseUnits: Set<Int> = emptySet()
            var allUnits: Set<Int> = emptySet()
            library.read {
                for (r in library.db.query("SELECT unit FROM page_text WHERE book_id = ?", bookId)) {
                    r.long("unit")?.let { indexedUnits.add(it.toInt()) }
                }
                fun select(q: String?): Set<Int> {
                    if (q == null) return emptySet()
                    val out = HashSet<Int>()
                    for (r in library.db.query(
                        "SELECT pt.unit AS unit, pt.text AS text FROM text_fts JOIN page_text pt ON pt.rowid = text_fts.rowid\n" +
                            "WHERE text_fts MATCH ? AND pt.book_id = ?",
                        q, bookId,
                    )) {
                        val u = r.long("unit")?.toInt() ?: continue
                        out.add(u)
                        stored[u] = r.string("text") ?: ""
                    }
                    return out
                }
                phraseUnits = select(SearchQueryBuilder.phrase(terms))
                allUnits = select(SearchQueryBuilder.allTerms(terms))
            }
            val pending = if (isPdf && pdf == null) emptyList() else units.filter { it !in indexedUnits }
            val texts = HashMap<Int, String>()
            for ((k, u) in pending.withIndex()) {
                if (isCancelled()) break
                progress(k, pending.size)
                texts[u] = pdf?.text(u) ?: epub?.document(u)?.unitText ?: ""
            }
            if (pending.isNotEmpty()) progress(pending.size, pending.size)
            fun text(u: Int): String? = stored[u] ?: texts[u]
            data class Raw(val unit: Int, val from: Int, val to: Int, val phrase: Boolean)
            val phraseHits = ArrayList<Raw>()
            val withPhrase = HashSet<Int>()
            if (terms.size >= 2) {
                for (u in units) {
                    if (u in indexedUnits && u !in phraseUnits) continue
                    val t = text(u) ?: continue
                    val p = TermMatcher.phraseRanges(t, terms)
                    if (p.isNotEmpty()) { phraseHits.addAll(p.map { Raw(u, it.first, it.last + 1, true) }); withPhrase.add(u) }
                }
            }
            val termHits = ArrayList<Raw>()
            for (u in units) {
                if (!(phraseHits.size + termHits.size < limit && u !in withPhrase)) continue
                val t = text(u) ?: continue
                if (!(u !in indexedUnits || u in allUnits || u in phraseUnits)) continue
                termHits.addAll(TermMatcher.allTermRanges(t, terms).map { Raw(u, it.first, it.last + 1, false) })
            }
            val outline = epub?.outline() ?: emptyList()
            val out = ArrayList<InBookHit>()
            for (h in (phraseHits + termHits).take(maxOf(0, limit))) {
                if (isCancelled()) break
                val u = h.unit
                val t = text(u) ?: ""
                val (snip, m) = TermMatcher.snippet(t, h.from, h.to)
                val hit = InBookHit(u, snip, listOf(m), h.from until h.to, emptyList(), null, null, null, h.phrase)
                if (isPdf) {
                    hit.label = ReaderFormat.pageLabel(u, book.pageLabels)
                    if (geometry && pdf != null) {
                        val pt = pdf.positionedText(u)
                        hit.range = place(TextSelection.substring(t, h.from, h.to), h.from, h.to, pt.text)
                        hit.range?.let { pr -> hit.quads = TextSelection.lineQuads(pt, pr.first, pr.last + 1) }
                    }
                } else if (epub != null) {
                    val d = epub.document(u)
                    if (geometry) {
                        hit.range = place(TextSelection.substring(t, h.from, h.to), h.from, h.to, d.unitText)
                        val body = hit.range?.let { d.bodyRange(it.first, it.last + 1) }
                        if (body != null) {
                            hit.start = d.textMap.point(body.first)
                            hit.end = d.textMap.point(body.last + 1, end = true)
                        }
                    }
                    val g = hit.range?.let { d.bodyRange(it.first, it.last + 1) }?.first ?: 0
                    BookOutline.chapter(outline, epub.locator(u, g))?.let { hit.label = ReaderFormat.chapterLabel(it.title).second }
                }
                out.add(hit)
            }
            return out
        } finally {
            if (ownPdf) pdf?.close()
            epub?.close()
        }
    }

    /** D2's defensive mapping: `[from, to)` when `text` has `exact` there; else the nearest occurrence; else null. */
    fun place(exact: String, from: Int, to: Int, text: String): IntRange? {
        if (exact.isEmpty()) return null
        if (from >= 0 && to <= text.length && from <= to && text.substring(from, to) == exact) return from until to
        var best: Int? = null
        var k = 0
        while (k + exact.length <= text.length) {
            if (text.regionMatches(k, exact, 0, exact.length)) {
                if (best == null || Math.abs(k - from) < Math.abs(best - from)) best = k
            }
            k += 1
        }
        return best?.let { it until it + exact.length }
    }
}
