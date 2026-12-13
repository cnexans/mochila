package dev.libreta.core

import dev.libreta.core.pdf.generated.Core14MetricsData
import java.util.concurrent.atomic.AtomicBoolean

// A1, A2, A3, A7 and A8 of «Core additions for Lecturas» (docs/SPEC.md): extraction limits as parameters, a per-page
// extraction session, positioned text, document metadata and page facts. Port of LibretaCore's PDFExtractionSession,
// PDFPositionedText and PDFDocumentFacts over the core's own parser; same rules, same outputs (conformance/pdf/).
// Libreta's own import does not call them.

/**
 * Limits of a text extraction run (A1). [LIBRETA] are the constants Libreta has always used; [LECTURAS] are the limits
 * of Lecturas' indexer (2 s per page, 10 min per document, 64 Ki characters per page, 32 Mi per document).
 */
data class ExtractionLimits(
    /** Deadline of one page in a session ([PdfExtractionSession.text]). `pageTexts` ignores it. */
    val perPageMillis: Long,
    /** Deadline of a whole `pageTexts` run. A session never enforces it: the caller sums its pages' times. */
    val perDocumentMillis: Long,
    /** Unicode scalars kept per page (the text is cut there). */
    val perPageCharacters: Int,
    /** Unicode scalars of a whole `pageTexts` run (later pages give ""). A session never enforces it. */
    val perDocumentCharacters: Int,
) {
    companion object {
        val LIBRETA = ExtractionLimits(
            PdfTextExtractor.DEADLINE_MILLIS, PdfTextExtractor.DEADLINE_MILLIS,
            PdfTextExtractor.MAX_PAGE_CHARACTERS, PdfTextExtractor.MAX_DOCUMENT_CHARACTERS,
        )
        val LECTURAS = ExtractionLimits(2_000, 600_000, 65_536, 32 shl 20)
    }
}

/**
 * Text of one page at a time (A2), for indexers that work page by page, resume after a relaunch and extract single pages
 * on demand. State is per page (decoders cached by font object, each font's CMap budgeted on its own; the character cap
 * and the deadline apply to the page alone), so `text(i)` depends only on the file and `i`, whatever pages were read
 * before. Not thread-safe except [cancel].
 */
class PdfExtractionSession internal constructor(val file: PdfFile, val limits: ExtractionLimits) {
    private val flag = AtomicBoolean(false)
    private val state = PdfTextExtractor.DocumentState(Long.MAX_VALUE, flag).also {
        it.pageCharacterCap = limits.perPageCharacters
        it.perFontBudgets = true
    }

    /** True when the last call stopped at its per-page deadline (its text is what was read until then). */
    var lastPageTimedOut = false
        private set

    val pageCount: Int get() = file.pageCount

    private fun <T> run(pageIndex: Int, empty: T, body: (PdfObj.Dict) -> T): T {
        lastPageTimedOut = false
        if (flag.get() || pageIndex < 0 || pageIndex >= pageCount || pageIndex >= file.pages.size) return empty
        state.deadline = System.nanoTime() + limits.perPageMillis * 1_000_000
        state.expired = false
        state.characters = 0
        val out = try {
            body(file.pages[pageIndex])
        } catch (e: RuntimeException) {
            empty
        } catch (e: StackOverflowError) {
            empty
        }
        if (state.expired && !flag.get()) lastPageTimedOut = true
        return out
    }

    /** Text of page `pageIndex` (0-based): lines joined by `\n`, as `pageTexts`. "" out of range, over budget, cancelled. */
    fun text(pageIndex: Int): String = run(pageIndex, "") { PdfTextExtractor.pageText(file.doc, it, state) }

    /** Text with the quad of every UTF-16 unit (A3); `positioned(i).text == text(i)`. */
    fun positioned(pageIndex: Int): PositionedPageText =
        run(pageIndex, PositionedPageText.EMPTY) { PdfTextExtractor.positionedPageText(file.doc, it, state) }

    /** Stops the page being read (from any thread) and every later call. */
    fun cancel() = flag.set(true)

    val isCancelled: Boolean get() = flag.get()
}

/** A per-page extraction session over an open document (A2). */
fun PdfTextExtractor.session(file: PdfFile, limits: ExtractionLimits = ExtractionLimits.LIBRETA): PdfExtractionSession =
    PdfExtractionSession(file, limits)

/**
 * A page's text with the geometry of every UTF-16 unit (A3). `quads.size == text.length`; `quads[k]` is
 * `[x1,y1,x2,y2,x3,y3,x4,y4]`: the glyph box's lower-left, lower-right, upper-right and upper-left corners mapped to
 * displayed page space (points, crop-box origin, `/Rotate` applied, y down), rounded to 0.01; null for inserted units.
 */
class PositionedPageText(val text: String, val quads: List<DoubleArray?>) {
    /** `{"text", "quads": [[8 numbers] | null …]}` (conformance form). */
    val json: JsonValue
        get() = jsonObj(
            "text" to text.json,
            "quads" to JsonValue.Arr(quads.map { q -> q?.let { JsonValue.Arr(it.map { v -> v.json }) } ?: JsonValue.Null }),
        )

    override fun equals(other: Any?): Boolean = other is PositionedPageText && other.text == text &&
        other.quads.size == quads.size && quads.indices.all { i ->
            val a = quads[i]
            val b = other.quads[i]
            if (a == null || b == null) a == null && b == null else a.contentEquals(b)
        }

    override fun hashCode(): Int = text.hashCode()

    companion object {
        val EMPTY = PositionedPageText("", emptyList())
    }
}

/**
 * The geometry state of one page scan (A3 (a)): CTM with its `q`/`Q` stack, text and line matrices, leading, rise, the
 * signed `Tf` size and the current font's metrics, and the quads collected so far.
 */
internal class PageGeometry(private val display: AffineTransform) {
    var ctm = AffineTransform.identity
    var tm = AffineTransform.identity
    var tlm = AffineTransform.identity
    var leading = 0.0
    var rise = 0.0
    var fontSize = 0.0
    var metrics = GlyphMetrics.UNKNOWN
    private val stack = ArrayList<Triple<AffineTransform, Double, Double>>()

    /** Quads of `PageCollector.current`, one per UTF-16 unit. */
    val current = ArrayList<DoubleArray?>()

    /** Quads of `PageCollector.lines`. */
    val lines = ArrayList<List<DoubleArray?>>()

    fun save() {
        if (stack.size < MAX_STACK) stack.add(Triple(ctm, leading, rise))
    }

    fun restore() {
        val s = stack.removeLastOrNull() ?: return
        ctm = s.first; leading = s.second; rise = s.third
    }

    fun beginText() {
        tm = AffineTransform.identity
        tlm = AffineTransform.identity
    }

    fun moveLine(tx: Double, ty: Double) {
        tlm = AffineTransform.translation(tx, ty).concatenating(tlm)
        tm = tlm
    }

    fun setMatrix(m: AffineTransform) {
        tlm = m
        tm = m
    }

    fun nextLine() = moveLine(0.0, -leading)

    /** A `TJ` number: the pen moves back by n/1000 em (horizontally scaled; downward fonts move vertically). */
    fun adjust(n: Double, horizontalScale: Double) {
        tm = if (metrics.vertical) {
            AffineTransform.translation(0.0, -n / 1000 * fontSize).concatenating(tm)
        } else {
            AffineTransform.translation(-n / 1000 * fontSize * horizontalScale, 0.0).concatenating(tm)
        }
    }

    class Snapshot(
        val ctm: AffineTransform, val tm: AffineTransform, val tlm: AffineTransform, val leading: Double, val rise: Double,
        val fontSize: Double, val metrics: GlyphMetrics, val depth: Int,
    )

    fun snapshot() = Snapshot(ctm, tm, tlm, leading, rise, fontSize, metrics, stack.size)

    fun restoreSnapshot(s: Snapshot) {
        ctm = s.ctm; tm = s.tm; tlm = s.tlm; leading = s.leading; rise = s.rise; fontSize = s.fontSize; metrics = s.metrics
        while (stack.size > s.depth) stack.removeAt(stack.size - 1)
    }

    /** Places the glyph of one code (A3 (a)–(d)) and moves the pen. Returns one quad per UTF-16 unit of `text`. */
    fun glyph(code: Long, length: Int, text: String, charSpacing: Double, wordSpacing: Double, horizontalScale: Double): List<DoubleArray?> {
        val m = metrics
        val w0 = m.width(code)
        val quads = ArrayList<DoubleArray?>(text.length)
        if (text.isNotEmpty()) {
            val trm = AffineTransform(fontSize * horizontalScale, 0.0, 0.0, fontSize, 0.0, rise)
                .concatenating(tm).concatenating(ctm).concatenating(display)
            val scalars = text.codePoints().toArray()
            val n = scalars.size.toDouble()
            for ((k, s) in scalars.withIndex()) {
                val t0 = k / n
                val t1 = (k + 1) / n
                val corners: Array<DoubleArray> = if (m.vertical) {
                    // x ∈ [−w0/2000, w0/2000], y ∈ [v − 1, v], scalars from the top down.
                    val half = w0 / 2000
                    val top = m.verticalOrigin - t0
                    val bottom = m.verticalOrigin - t1
                    arrayOf(doubleArrayOf(-half, bottom), doubleArrayOf(half, bottom), doubleArrayOf(half, top), doubleArrayOf(-half, top))
                } else {
                    val x0 = w0 / 1000 * t0
                    val x1 = w0 / 1000 * t1
                    arrayOf(
                        doubleArrayOf(x0, m.descent), doubleArrayOf(x1, m.descent), doubleArrayOf(x1, m.ascent), doubleArrayOf(x0, m.ascent),
                    )
                }
                val q = DoubleArray(8)
                var ok = true
                for ((c, xy) in corners.withIndex()) {
                    val p = trm.apply(Point(xy[0], xy[1]))
                    val px = PdfTextExtractor.quadNumber(p.x)
                    val py = PdfTextExtractor.quadNumber(p.y)
                    if (px == null || py == null) { ok = false; break }
                    q[2 * c] = px
                    q[2 * c + 1] = py
                }
                val quad = if (ok) q else null
                repeat(Character.charCount(s)) { quads.add(quad) }
            }
        }
        val spacing = charSpacing + (if (length == 1 && code == 32L) wordSpacing else 0.0)
        tm = if (m.vertical) {
            AffineTransform.translation(0.0, m.verticalAdvance(code) / 1000 * fontSize + spacing).concatenating(tm)
        } else {
            AffineTransform.translation((w0 / 1000 * fontSize + spacing) * horizontalScale, 0.0).concatenating(tm)
        }
        return quads
    }

    /** The page's text with its quads: lines joined by «\n» (null quads), cut like the text. */
    fun result(text: String): PositionedPageText {
        val quads = ArrayList<DoubleArray?>()
        for ((i, l) in lines.withIndex()) {
            if (i > 0) quads.add(null)
            quads.addAll(l)
        }
        val n = text.length
        while (quads.size > n) quads.removeAt(quads.size - 1)
        while (quads.size < n) quads.add(null)
        return PositionedPageText(text, quads)
    }

    companion object {
        const val MAX_STACK = 1024
    }
}

/** Advance widths and box heights of one font for positioned text (A3 (b), (c)); Swift `GlyphMetrics`. */
internal class GlyphMetrics {
    /** Codes → w0 (thousandths of text space, Type 3 already through `/FontMatrix`). */
    val widths = HashMap<Long, Double>()
    var missingWidth: Double? = null
    var fallback = 500.0
    var core14: Core14Font? = null
    var encoding = PdfTextExtractor.SimpleEncoding.STANDARD
    var builtinEncoding = false
    val differenceNames = HashMap<Int, String>()
    var ascent = 0.8
    var descent = -0.2
    var vertical = false
    var verticalOrigin = 0.88
    var defaultVerticalAdvance = -1000.0
    val verticalAdvances = HashMap<Long, Double>()
    /** Bytes per code of a composite font without a usable ToUnicode CMap. */
    val compositeCodeBytes = 2

    fun width(code: Long): Double {
        widths[code]?.let { return it }
        val c = core14
        if (c != null && code in 0..255) {
            val name = glyphName(code.toInt())
            if (name != null) c.widths[name]?.let { return it.toDouble() }
        }
        return missingWidth ?: fallback
    }

    fun verticalAdvance(code: Long): Double = verticalAdvances[code] ?: defaultVerticalAdvance

    /** The glyph name of a byte code for the core 14 tables (Swift `glyphName`). */
    fun glyphName(b: Int): String? {
        differenceNames[b]?.let { return it }
        if (builtinEncoding) return core14?.builtin?.get(b)
        val text: String = when (encoding) {
            PdfTextExtractor.SimpleEncoding.STANDARD -> {
                if (b >= 0x80) return PdfTextExtractor.standardHigh[b]
                if (b == 0x27) return "quoteright"
                if (b == 0x60) return "quoteleft"
                b.toChar().toString()
            }
            else -> encoding.text(b)
        }
        return core14?.name(text)
    }

    companion object {
        val UNKNOWN = GlyphMetrics()
        const val MAX_ENTRIES = 65_536
        private const val MAX_CODE = 0xFFFF_FFFFL

        private fun name(doc: PdfDocument, dict: PdfObj.Dict, key: String): String? =
            (doc.resolve(dict[key]) as? PdfObj.Name)?.name?.let { PdfTextExtractor.FontDecoder.nameText(it) }

        /** CoreGraphics `GetNumber`: an integer or a real, finite. */
        private fun number(doc: PdfDocument, o: PdfObj?): Double? = (doc.resolve(o) as? PdfObj.Num)?.value?.takeIf { it.isFinite() }

        /** CoreGraphics `GetInteger`: integers only. */
        private fun integer(doc: PdfDocument, o: PdfObj?): Long? {
            val n = doc.resolve(o) as? PdfObj.Num ?: return null
            if (n.real || !n.value.isFinite() || n.value != Math.floor(n.value)) return null
            return n.value.toLong()
        }

        private fun array(doc: PdfDocument, o: PdfObj?): List<PdfObj>? = (doc.resolve(o) as? PdfObj.Arr)?.items

        /** CoreGraphics `GetDictionary`: a dictionary (not a stream's). */
        private fun dictionary(doc: PdfDocument, o: PdfObj?): PdfObj.Dict? = doc.resolve(o) as? PdfObj.Dict

        /** Reads the metrics of a font dictionary. Never fails: what cannot be read keeps the fallbacks. */
        fun read(doc: PdfDocument, font: PdfObj.Dict): GlyphMetrics = runCatching { readUnchecked(doc, font) }.getOrElse { GlyphMetrics() }

        private fun readUnchecked(doc: PdfDocument, font: PdfObj.Dict): GlyphMetrics {
            val m = GlyphMetrics()
            val subtype = name(doc, font, "Subtype")
            if (subtype == "Type0") {
                val enc = name(doc, font, "Encoding")
                if (enc != null) {
                    m.vertical = enc.endsWith("-V")
                } else {
                    val cmap = doc.resolve(font["Encoding"]) as? PdfObj.Stream
                    if (cmap != null) m.vertical = integer(doc, cmap.dict["WMode"]) == 1L
                }
                val cid = array(doc, font["DescendantFonts"])?.firstOrNull()?.let { dictionary(doc, it) }
                if (cid == null) {
                    m.missingWidth = 1000.0
                    return m
                }
                m.missingWidth = number(doc, cid["DW"]) ?: 1000.0
                array(doc, cid["W"])?.let { m.readCIDWidths(doc, it) }
                if (m.vertical) {
                    val dw2 = array(doc, cid["DW2"])
                    val v = dw2?.getOrNull(0)?.let { number(doc, it) }
                    val w1 = dw2?.getOrNull(1)?.let { number(doc, it) }
                    if (v != null && w1 != null) {
                        m.verticalOrigin = v / 1000
                        m.defaultVerticalAdvance = w1
                    }
                    array(doc, cid["W2"])?.let { m.readVerticalWidths(doc, it) }
                }
                dictionary(doc, cid["FontDescriptor"])?.let { m.readBox(doc, it) }
                return m
            }
            val firstChar = integer(doc, font["FirstChar"])
            val widthsArray = array(doc, font["Widths"])
            val hasWidths = firstChar != null && widthsArray != null
            val descriptor = dictionary(doc, font["FontDescriptor"])
            if (descriptor != null) number(doc, descriptor["MissingWidth"])?.let { m.missingWidth = it }
            var scale = 1.0
            if (subtype == "Type3") {
                // Glyph space → text space through /FontMatrix; widths in thousandths after it.
                val fm = array(doc, font["FontMatrix"])
                val a = fm?.getOrNull(0)?.let { number(doc, it) }
                val d = fm?.getOrNull(3)?.let { number(doc, it) }
                if (fm != null && fm.size == 6 && a != null && d != null) {
                    scale = a * 1000
                    val bbox = array(doc, font["FontBBox"])
                    val lly = bbox?.getOrNull(1)?.let { number(doc, it) }
                    val ury = bbox?.getOrNull(3)?.let { number(doc, it) }
                    if (bbox != null && bbox.size == 4 && lly != null && ury != null) {
                        val asc = ury * d
                        val desc = lly * d
                        if (asc > desc && Math.abs(asc) <= 2 && Math.abs(desc) <= 2) { m.ascent = asc; m.descent = desc }
                    }
                }
                m.missingWidth = m.missingWidth?.let { it * scale }
            } else {
                m.readBox(doc, descriptor)
            }
            if (hasWidths && firstChar!! in 0..255) {
                for (k in 0 until minOf(widthsArray!!.size, 256)) {
                    val code = firstChar + k
                    if (code !in 0..255) continue
                    val v = number(doc, widthsArray[k]) ?: continue
                    val w = v * scale
                    if (w.isFinite()) m.widths[code] = w
                }
            } else if (!hasWidths && subtype != "Type3") {
                val base = name(doc, font, "BaseFont")
                val c = base?.let { Core14Font.named(it) }
                if (c != null) {
                    m.core14 = c
                    m.readEncodingNames(doc, font, subtype, c.builtin.isNotEmpty())
                }
            }
            return m
        }
    }

    /** `A`/`D` from a font descriptor when both exist, A > D and |A|, |D| ≤ 2 (in em); else 0.8 / −0.2. */
    private fun readBox(doc: PdfDocument, descriptor: PdfObj.Dict?) {
        if (descriptor == null) return
        val a = number(doc, descriptor["Ascent"]) ?: return
        val d = number(doc, descriptor["Descent"]) ?: return
        val asc = a / 1000
        val desc = d / 1000
        if (asc > desc && Math.abs(asc) <= 2 && Math.abs(desc) <= 2) { ascent = asc; descent = desc }
    }

    private fun readEncodingNames(doc: PdfDocument, font: PdfObj.Dict, subtype: String?, builtinDefault: Boolean) {
        encoding = PdfTextExtractor.SimpleEncoding.defaultFor(subtype)
        builtinEncoding = builtinDefault
        val n = name(doc, font, "Encoding")
        if (n != null) {
            encoding = PdfTextExtractor.SimpleEncoding.named(n)
            builtinEncoding = false
            return
        }
        val dict = dictionary(doc, font["Encoding"]) ?: return
        name(doc, dict, "BaseEncoding")?.let {
            encoding = PdfTextExtractor.SimpleEncoding.named(it)
            builtinEncoding = false
        }
        val items = array(doc, dict["Differences"]) ?: return
        var code = -1L
        for (i in 0 until minOf(items.size, 1024)) {
            val o = doc.resolve(items[i])
            val int = integer(doc, o)
            if (int != null) {
                code = int
            } else if (o is PdfObj.Name) {
                if (code in 0..255) differenceNames[code.toInt()] = PdfTextExtractor.FontDecoder.nameText(o.name)
                if (code >= 0) code++
            }
        }
    }

    /** `/W` of a CID font: `c [w …]` and `c₁ c₂ w`, at most [MAX_ENTRIES] codes and as many array items. */
    private fun readCIDWidths(doc: PdfDocument, w: List<PdfObj>) {
        val count = minOf(w.size, MAX_ENTRIES)
        var i = 0
        while (i < count) {
            val first = integer(doc, w[i])?.takeIf { it in 0..MAX_CODE } ?: return
            val list = if (i + 1 < count) array(doc, w[i + 1]) else null
            if (list != null) {
                for (k in list.indices) {
                    if (widths.size >= MAX_ENTRIES || first + k > MAX_CODE) return
                    number(doc, list[k])?.let { widths[first + k] = it }
                }
                i += 2
                continue
            }
            if (i + 2 >= count) return
            val last = integer(doc, w[i + 1])?.takeIf { it >= first && it <= MAX_CODE } ?: return
            val v = number(doc, w[i + 2]) ?: return
            if (last - first >= MAX_ENTRIES - widths.size) return
            for (c in first..last) widths[c] = v
            i += 3
        }
    }

    /** `/W2` of a vertical CID font: `c [w1y v1x v1y …]` and `c₁ c₂ w1y v1x v1y`; only w1y (the advance) is kept. */
    private fun readVerticalWidths(doc: PdfDocument, w: List<PdfObj>) {
        val count = minOf(w.size, MAX_ENTRIES)
        var i = 0
        while (i < count) {
            val first = integer(doc, w[i])?.takeIf { it in 0..MAX_CODE } ?: return
            val list = if (i + 1 < count) array(doc, w[i + 1]) else null
            if (list != null) {
                for (k in 0 until list.size / 3) {
                    if (verticalAdvances.size >= MAX_ENTRIES || first + k > MAX_CODE) return
                    number(doc, list[3 * k])?.let { verticalAdvances[first + k] = it }
                }
                i += 2
                continue
            }
            if (i + 4 >= count) return
            val last = integer(doc, w[i + 1])?.takeIf { it >= first && it <= MAX_CODE } ?: return
            val v = number(doc, w[i + 2]) ?: return
            if (last - first >= MAX_ENTRIES - verticalAdvances.size) return
            for (c in first..last) verticalAdvances[c] = v
            i += 5
        }
    }
}

/** One of the 14 standard fonts: widths by glyph name and, for Symbol and ZapfDingbats, the built-in encoding. */
internal class Core14Font private constructor(val name: String, packedWidths: String, packedCodes: String) {
    val widths: Map<String, Int>
    val builtin: Map<Int, String>
    private val byText: Map<String, String>

    init {
        val w = HashMap<String, Int>()
        for (row in packedWidths.split(';')) {
            val eq = row.indexOf('=')
            if (eq < 0) continue
            row.substring(eq + 1).toIntOrNull()?.let { w[row.substring(0, eq)] = it }
        }
        widths = w
        val b = HashMap<Int, String>()
        for (row in packedCodes.split(';')) {
            val eq = row.indexOf('=')
            if (eq < 0) continue
            val c = row.substring(0, eq).toIntOrNull()?.takeIf { it in 0..255 } ?: continue
            b[c] = row.substring(eq + 1)
        }
        builtin = b
        // Text → glyph name: among the names of `glyphNames` that give the text, the first (code-unit order) this font has.
        val t = HashMap<String, String>()
        for ((glyph, text) in PdfTextExtractor.glyphNames.entries.sortedBy { it.key }) {
            if (w.containsKey(glyph) && !t.containsKey(text)) t[text] = glyph
        }
        byText = t
    }

    fun name(text: String): String? = byText[text]

    companion object {
        private val all: Map<String, Core14Font> by lazy {
            Core14MetricsData.fonts.associate { (n, w, c) -> n to Core14Font(n, w, c) }
        }

        /** The core 14 font a `/BaseFont` names (a subset prefix «ABCDEF+» removed), null for any other font. */
        fun named(baseFont: String): Core14Font? {
            var n = baseFont
            if (n.length > 7 && n[6] == '+' && n.substring(0, 6).all { it in 'A'..'Z' }) n = n.substring(7)
            return all[n]
        }
    }
}

/**
 * Document metadata (A7): the Info dictionary's strings, the catalog's `/Lang` and its `/Metadata` stream (XMP). Strings
 * are decoded as PDF text strings (PDFDocEncoding or UTF-16), cut to [MAX_STRING_SCALARS]; callers clean and judge them.
 */
data class PdfMetadata(
    val title: String? = null,
    val author: String? = null,
    val subject: String? = null,
    val keywords: String? = null,
    val creator: String? = null,
    val producer: String? = null,
    /** Non-standard `/Publisher` and `/ISBN` keys some tools write. */
    val publisher: String? = null,
    val isbn: String? = null,
    /** Catalog `/Lang` (a BCP 47 tag as the file has it). */
    val language: String? = null,
    /** The catalog's `/Metadata` stream decoded (XMP packet bytes); null when absent, undecodable or over 4 MiB. */
    val xmp: ByteArray? = null,
) {
    val json: JsonValue
        get() = jsonObj(
            "title" to JsonValue.str(title), "author" to JsonValue.str(author), "subject" to JsonValue.str(subject),
            "keywords" to JsonValue.str(keywords), "creator" to JsonValue.str(creator), "producer" to JsonValue.str(producer),
            "publisher" to JsonValue.str(publisher), "isbn" to JsonValue.str(isbn), "language" to JsonValue.str(language),
            "xmpBytes" to (xmp?.size?.json ?: JsonValue.Null),
        )

    override fun equals(other: Any?): Boolean = other is PdfMetadata && json == other.json &&
        (xmp == null) == (other.xmp == null) && (xmp == null || xmp.contentEquals(other.xmp))

    override fun hashCode(): Int = json.hashCode()

    companion object {
        const val MAX_XMP_BYTES = 4 shl 20
        const val MAX_STRING_SCALARS = 4096

        /**
         * Reads the metadata of an open document. Never throws: missing or malformed entries are null. The XMP stream
         * is decoded only when its worst-case size fits [PdfBudget.MAX_CONTENT_BYTES].
         */
        fun read(file: PdfFile): PdfMetadata = runCatching { readUnchecked(file.doc) }.getOrElse { PdfMetadata() }

        private fun readUnchecked(doc: PdfDocument): PdfMetadata {
            fun string(dict: PdfObj.Dict?, key: String): String? {
                val s = doc.resolve(dict?.get(key)) as? PdfObj.Str ?: return null
                val text = PdfText.textString(s.bytes)
                if (text.codePointCount(0, text.length) <= MAX_STRING_SCALARS) return text
                return text.substring(0, text.offsetByCodePoints(0, MAX_STRING_SCALARS))
            }
            val info = doc.resolve(doc.trailer["Info"]) as? PdfObj.Dict
            val catalog = doc.catalog()
            var xmp: ByteArray? = null
            val stream = doc.resolve(catalog?.get("Metadata")) as? PdfObj.Stream
            if (stream != null) {
                val worst = PdfBudget.worstCase(doc, stream)
                if (worst != null && worst <= PdfBudget.MAX_CONTENT_BYTES) {
                    val data = runCatching { doc.streamBytes(stream) }.getOrNull()
                    if (data != null && data.size <= MAX_XMP_BYTES) xmp = data
                }
            }
            return PdfMetadata(
                title = string(info, "Title"), author = string(info, "Author"), subject = string(info, "Subject"),
                keywords = string(info, "Keywords"), creator = string(info, "Creator"), producer = string(info, "Producer"),
                publisher = string(info, "Publisher"), isbn = string(info, "ISBN"), language = string(catalog, "Lang"), xmp = xmp,
            )
        }
    }
}

/** What a page holds (A8), for deciding whether a first page is a cover. */
data class PdfPageFacts(
    /** Unicode scalars of general category L* or N* in the page text. */
    val letters: Int,
    /** Images drawn: image XObjects through `Do` and inline images, also inside Form XObjects. */
    val images: Int,
    /** Area of the largest image ∩ crop box ÷ crop box's area; 0…1, rounded to 0.0001. */
    val largestImageCoverage: Double,
) {
    val json: JsonValue
        get() = jsonObj("letters" to letters.json, "images" to images.json, "largestImageCoverage" to largestImageCoverage.json)

    companion object {
        /** Operators read per page (content and forms together) before the scan stops. */
        const val MAX_OPERATORS = 200_000

        /** Facts of page `pageIndex` (0-based) with a fresh session's text. */
        fun facts(file: PdfFile, pageIndex: Int, limits: ExtractionLimits = ExtractionLimits.LIBRETA): PdfPageFacts =
            facts(file, pageIndex, PdfTextExtractor.session(file, limits).text(pageIndex), limits)

        /** Facts when the page's text is already known (an indexer's session). */
        fun facts(file: PdfFile, pageIndex: Int, text: String, limits: ExtractionLimits = ExtractionLimits.LIBRETA): PdfPageFacts {
            var letters = 0
            text.codePoints().forEach { cp ->
                when (Character.getType(cp)) {
                    Character.UPPERCASE_LETTER.toInt(), Character.LOWERCASE_LETTER.toInt(), Character.TITLECASE_LETTER.toInt(),
                    Character.MODIFIER_LETTER.toInt(), Character.OTHER_LETTER.toInt(), Character.DECIMAL_DIGIT_NUMBER.toInt(),
                    Character.LETTER_NUMBER.toInt(), Character.OTHER_NUMBER.toInt(),
                    -> letters++
                }
            }
            if (pageIndex < 0 || pageIndex >= file.pageCount || pageIndex >= file.pages.size) return PdfPageFacts(letters, 0, 0.0)
            val doc = file.doc
            val page = file.pages[pageIndex]
            val scan = ImageScan(doc, System.nanoTime() + limits.perPageMillis * 1_000_000)
            runCatching { scan.run(page) }
            val crop = PdfImporter.cropBox(doc, page)
            val cropArea = (crop[2] - crop[0]) * (crop[3] - crop[1])
            var best = 0.0
            if (cropArea > 0) {
                for (r in scan.placements) {
                    val x0 = maxOf(r[0], crop[0])
                    val y0 = maxOf(r[1], crop[1])
                    val x1 = minOf(r[2], crop[2])
                    val y1 = minOf(r[3], crop[3])
                    if (x1 <= x0 || y1 <= y0) continue
                    best = maxOf(best, (x1 - x0) * (y1 - y0) / cropArea)
                }
            }
            best = DisplayListJson.roundHalfAway(minOf(1.0, best) * 10_000) / 10_000
            return PdfPageFacts(letters, scan.placements.size, best)
        }
    }

    /** Scans a page for image placements with the CTM (`q`, `Q`, `cm`, form `/Matrix`). */
    private class ImageScan(val doc: PdfDocument, val deadline: Long) {
        var ctm = AffineTransform.identity
        val stack = ArrayList<AffineTransform>()
        /** x0, y0, x1, y1 of each placement in user space. */
        val placements = ArrayList<DoubleArray>()
        var operators = 0
        var stopped = false
        val activeForms: MutableSet<PdfObj.Stream> = java.util.Collections.newSetFromMap(java.util.IdentityHashMap())
        var budget = 0L

        fun step(): Boolean {
            operators++
            if (stopped || operators > MAX_OPERATORS || (operators % 256 == 0 && System.nanoTime() > deadline)) {
                stopped = true
                return false
            }
            return true
        }

        fun place() {
            val corners = listOf(Point(0.0, 0.0), Point(1.0, 0.0), Point(1.0, 1.0), Point(0.0, 1.0)).map { ctm.apply(it) }
            val x0 = corners.minOf { it.x }
            val x1 = corners.maxOf { it.x }
            val y0 = corners.minOf { it.y }
            val y1 = corners.maxOf { it.y }
            if ((x1 - x0).isFinite() && (y1 - y0).isFinite()) placements.add(doubleArrayOf(x0, y0, x1, y1))
        }

        fun run(page: PdfObj.Dict) {
            val own = PdfBudget.textContentBytes(doc, page) ?: return
            budget = PdfBudget.MAX_CONTENT_BYTES - own
            scan(PdfTextExtractor.contents(doc, page), doc.dict(doc.inherited(page, "Resources")))
        }

        /** One content stream; false once the scan stopped. */
        fun scan(bytes: ByteArray, resources: PdfObj.Dict?): Boolean {
            val lx = PdfLexer(bytes, contentStream = true)
            val operands = ArrayDeque<PdfObj>()
            fun popNumber(): Double? {
                val top = operands.lastOrNull() as? PdfObj.Num ?: return null
                operands.removeLast()
                return top.value
            }
            var inlineImageBase = -1
            var steps = 0
            loop@ while (!lx.atEnd && steps < PdfTextExtractor.MAX_STEPS) {
                steps++
                val o = lx.next(refs = false) ?: break
                if (o !is PdfObj.Op) {
                    operands.addLast(o)
                    if (operands.size > PdfTextExtractor.MAX_OPERANDS) operands.removeFirst()
                    continue
                }
                when (o.name) {
                    "q" -> {
                        if (!step()) return false
                        if (stack.size < 1024) stack.add(ctm)
                    }
                    "Q" -> {
                        if (!step()) return false
                        stack.removeLastOrNull()?.let { ctm = it }
                    }
                    "cm" -> {
                        if (!step()) return false
                        val v = DoubleArray(6)
                        for (k in 5 downTo 0) v[k] = popNumber() ?: continue@loop
                        ctm = AffineTransform(v[0], v[1], v[2], v[3], v[4], v[5]).concatenating(ctm)
                    }
                    "Do" -> {
                        if (!step()) return false
                        val name = operands.removeLastOrNull() as? PdfObj.Name ?: continue@loop
                        if (!drawXObject(name.name, resources)) return false
                    }
                    "BI" -> inlineImageBase = operands.size
                    "ID" -> {
                        while (inlineImageBase >= 0 && operands.size > inlineImageBase) operands.removeLast()
                        inlineImageBase = -1
                        lx.skipInlineImage()
                        // CoreGraphics reports an inline image (`BI … ID … EI`) as one `EI` operator.
                        if (!step()) return false
                        place()
                    }
                }
            }
            return true
        }

        fun drawXObject(name: String, resources: PdfObj.Dict?): Boolean {
            val stream = doc.resolve(doc.dict(resources?.get("XObject"))?.get(name)) as? PdfObj.Stream ?: return true
            when ((doc.resolve(stream.dict["Subtype"]) as? PdfObj.Name)?.name) {
                "Image" -> { place(); return true }
                "Form" -> {}
                else -> return true
            }
            if (activeForms.size >= PdfBudget.MAX_RESOURCE_DEPTH || stream in activeForms) return true
            val worst = PdfBudget.worstCase(doc, stream) ?: return true
            if (worst > budget) return true
            budget -= worst
            var matrix = AffineTransform.identity
            val m = doc.resolve(stream.dict["Matrix"]) as? PdfObj.Arr
            if (m != null && m.items.size == 6) {
                val v = m.items.mapNotNull { (doc.resolve(it) as? PdfObj.Num)?.value }
                if (v.size == 6) matrix = AffineTransform(v[0], v[1], v[2], v[3], v[4], v[5])
            }
            val formResources = (doc.resolve(stream.dict["Resources"]) as? PdfObj.Dict) ?: resources
            val bytes = doc.streamBytes(stream, PdfBudget.MAX_CONTENT_BYTES, PdfBudget.MAX_CONTENT_TEXT_BYTES) ?: return true
            val savedCtm = ctm
            val savedDepth = stack.size
            ctm = matrix.concatenating(ctm)
            activeForms.add(stream)
            val going = scan(bytes, formResources)
            activeForms.remove(stream)
            ctm = savedCtm
            while (stack.size > savedDepth) stack.removeAt(stack.size - 1)
            return going
        }
    }
}
