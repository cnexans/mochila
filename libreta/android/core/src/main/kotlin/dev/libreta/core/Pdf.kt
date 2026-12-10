package dev.libreta.core

import java.io.ByteArrayOutputStream
import java.io.File

// PDF import (docs/SPEC.md "PDF"), port of LibretaCore's PDFImporter / PDFTextExtractor over the core's own parser
// (PdfReader.kt). Same rules, same outputs (conformance/pdf/).

/** Limits of PDF import (docs/SPEC.md). */
object PdfLimits {
    const val MAX_BYTES = 500 * 1024 * 1024
    const val MAX_PAGES = 2000
}

/** What an import needs to know about a PDF. */
data class PdfInfo(val pageCount: Int, val title: String?, val pageSizes: List<Size>) {
    val json: JsonValue
        get() = jsonObj(
            "pageCount" to pageCount.json,
            "title" to (title?.json ?: JsonValue.Null),
            "pageSizes" to JsonValue.Arr(pageSizes.map { JsonValue.Arr(listOf(it.width.json, it.height.json)) }),
        )
}

data class PdfImportResult(val notebook: Notebook, val pages: List<Page>, val asset: Asset)

/** An opened PDF: the document and its pages (page tree leaves in order). */
class PdfFile internal constructor(
    internal val doc: PdfDocument,
    internal val pages: List<PdfObj.Dict>,
    /** The page tree's `/Count` (`pages` has them all when it is at most [PdfLimits.MAX_PAGES]). */
    val pageCount: Int = pages.size,
)

/** Rendering of PDF pages is platform work (`android.graphics.pdf.PdfRenderer` in the app); the core only asks for it. */
fun interface PdfThumbnailRenderer {
    /**
     * Page `index` rendered on white as JPEG (0.85), longest side `maxPixels`; null when it cannot be drawn. Called only
     * for pages within [PdfRenderBudget.canRender].
     */
    fun thumbnail(data: ByteArray, pageIndex: Int, maxPixels: Int): ByteArray?
}

object PdfImporter {
    const val NOT_A_PDF = "El archivo no es un PDF que se pueda abrir"
    const val ENCRYPTED = "El PDF está protegido con contraseña"
    const val TOO_LARGE = "El PDF supera el máximo de 500 MB"
    const val TOO_MANY_PAGES = "El PDF tiene más de 2000 páginas"
    const val NO_PAGES = "El PDF no tiene páginas"
    const val THUMBNAIL_MAX_PIXELS = 800

    /** Installed by the app; null on the JVM (imports then keep the default cover). */
    @Volatile
    var thumbnailRenderer: PdfThumbnailRenderer? = null

    /**
     * Opens PDF bytes; throws `invalid`: over 500 MB, not a PDF, protected by a password. As with CoreGraphics (the
     * policy of both cores, conformance/pdf `malformed-*`), the page count is the page tree's `/Count`, and a file with
     * at most 2000 pages one of which cannot be read is not a PDF that can be opened.
     */
    fun open(data: ByteArray): PdfFile {
        if (data.size > PdfLimits.MAX_BYTES) invalid(TOO_LARGE)
        return when (val o = PdfDocument.openChecked(data)) {
            is PdfDocument.Companion.Opened.Ok -> {
                val count = runCatching { o.doc.pageCount() }.getOrNull() ?: invalid(NOT_A_PDF)
                if (count > PdfLimits.MAX_PAGES) {
                    // Refused by `inspect`; text extraction reads what it can.
                    PdfFile(o.doc, runCatching { o.doc.readablePages(PdfLimits.MAX_PAGES + 1) }.getOrDefault(emptyList()), count)
                } else {
                    PdfFile(o.doc, runCatching { o.doc.pages(count) }.getOrNull() ?: invalid(NOT_A_PDF), count)
                }
            }
            PdfDocument.Companion.Opened.Locked -> invalid(ENCRYPTED)
            PdfDocument.Companion.Opened.Unreadable -> invalid(NOT_A_PDF)
        }
    }

    fun inspect(data: ByteArray): PdfInfo = inspect(open(data))

    fun inspect(file: PdfFile): PdfInfo {
        val count = file.pageCount
        if (count <= 0) invalid(NO_PAGES)
        if (count > PdfLimits.MAX_PAGES) invalid(TOO_MANY_PAGES)
        val sizes = file.pages.map { pageSize(file.doc, it) }
        val title = runCatching {
            val info = file.doc.dict(file.doc.trailer["Info"])
            (file.doc.resolve(info?.get("Title")) as? PdfObj.Str)?.let { usableTitle(PdfText.textString(it.bytes)) }
        }.getOrNull()
        return PdfInfo(count, title, sizes)
    }

    /** Crop box with the rotation applied, rounded to 0.01 pt, clamped to 1…14 400. */
    internal fun pageSize(doc: PdfDocument, page: PdfObj.Dict): Size {
        val box = cropBox(doc, page)
        val rotate = (doc.inherited(page, "Rotate") as? PdfObj.Num)?.value ?: 0.0
        val r = if (rotate.isFinite()) rotate.toLong() else 0L
        var rotation = (((r % 360) + 360) % 360).toInt()
        if (rotation % 90 != 0) rotation = 0
        val sideways = rotation == 90 || rotation == 270
        val bw = box[2] - box[0]
        val bh = box[3] - box[1]
        val w = if (sideways) bh else bw
        val h = if (sideways) bw else bh
        fun clamp(v: Double) = if (v.isFinite()) swiftMin(14_400.0, swiftMax(1.0, DisplayListJson.round2(v))) else 1.0
        return Size(clamp(w), clamp(h))
    }

    /** x0, y0, x1, y1 of the crop box as CoreGraphics gives it (the media box when there is none or it is empty). */
    internal fun cropBox(doc: PdfDocument, page: PdfObj.Dict): DoubleArray {
        fun rect(o: PdfObj?): DoubleArray? {
            val a = (o as? PdfObj.Arr)?.items?.map { (doc.resolve(it) as? PdfObj.Num)?.value } ?: return null
            // Exactly four numbers: `[0 0 612 7 2]` is no box to CoreGraphics (probed 2026-12-10).
            if (a.size != 4 || a.any { it == null || !it.isFinite() }) return null
            return doubleArrayOf(minOf(a[0]!!, a[2]!!), minOf(a[1]!!, a[3]!!), maxOf(a[0]!!, a[2]!!), maxOf(a[1]!!, a[3]!!))
        }
        // A box that is not one (`[0 0 612 7 2]`) is skipped: the nearest ancestor's counts (CoreGraphics).
        val media = rect(doc.inherited(page, "MediaBox") { rect(it) != null }) ?: doubleArrayOf(0.0, 0.0, 612.0, 792.0)
        val crop = rect(doc.inherited(page, "CropBox") { rect(it) != null }) ?: return media
        // Not clipped to the media box: CoreGraphics gives the crop box as written, even one partly or wholly outside
        // the media box (probed 2026-12-10, conformance malformed-crop-*).
        if (crop[2] <= crop[0] || crop[3] <= crop[1]) return media
        return crop
    }

    val junkTitles = setOf(
        "untitled", "untitled document", "sin título", "sin titulo", "document", "documento", "title", "título", "titulo",
        "presentation", "powerpoint presentation", "presentación de powerpoint", "slide 1", "diapositiva 1", "none", "null",
        "unknown", "no title", "anonymous", "(anonymous)", "default",
    )
    val junkTitlePrefixes = listOf("microsoft word - ", "microsoft powerpoint - ", "microsoft excel - ", "untitled-", "untitled_")
    val documentExtensions = setOf(
        "doc", "docx", "dot", "dotx", "odt", "rtf", "txt", "tex", "dvi", "ps", "eps", "pdf", "qxd", "qxp", "qrk", "indd",
        "pmd", "p65", "ppt", "pptx", "key", "pages", "xls", "xlsx", "wpd", "md", "htm", "html", "fm", "cdr", "ai", "psd",
    )

    /** Foundation `CharacterSet.alphanumerics`: general categories L*, M*, N*. */
    private fun isAlphanumeric(cp: Int): Boolean = when (Character.getType(cp)) {
        Character.UPPERCASE_LETTER.toInt(), Character.LOWERCASE_LETTER.toInt(), Character.TITLECASE_LETTER.toInt(),
        Character.MODIFIER_LETTER.toInt(), Character.OTHER_LETTER.toInt(), Character.NON_SPACING_MARK.toInt(),
        Character.ENCLOSING_MARK.toInt(), Character.COMBINING_SPACING_MARK.toInt(), Character.DECIMAL_DIGIT_NUMBER.toInt(),
        Character.LETTER_NUMBER.toInt(), Character.OTHER_NUMBER.toInt(),
        -> true
        else -> false
    }

    /** The document-info `Title` sanitized when it is a real title; null for junk (LibretaCore `usableTitle`). */
    fun usableTitle(raw: String?): String? {
        if (raw == null) return null
        val title = Titles.sanitize(raw) ?: return null
        if (!title.codePoints().anyMatch { isAlphanumeric(it) }) return null
        val lower = title.lowercase(java.util.Locale.ROOT)
        if (lower in junkTitles || junkTitlePrefixes.any { lower.startsWith(it) }) return null
        val dot = lower.lastIndexOf('.')
        if (dot >= 0) {
            val ext = lower.substring(dot + 1)
            if (ext in documentExtensions) return null
            val chars = Unicode.graphemes(ext)
            if (!lower.contains(' ') && chars.size in 2..5 &&
                chars.all { Unicode.isAsciiCluster(it) && (Unicode.isLetterCluster(it) || Unicode.isNumberCluster(it)) } &&
                chars.any { Unicode.isLetterCluster(it) }
            ) return null
        }
        return title
    }

    /** Notebook title of an imported PDF: its usable title, else the file name without its extension, else «Sin título». */
    fun notebookTitle(info: PdfInfo, fileName: String): String {
        info.title?.let { return it }
        var name = fileName
        while (name.length > 1 && name.endsWith("/")) name = name.dropLast(1)
        var stem = if (name == "/") "/" else name.substringAfterLast('/')
        val dot = stem.lastIndexOf('.')
        if (dot > 0) stem = stem.substring(0, dot)
        return Titles.sanitize(stem) ?: Titles.UNTITLED_NOTEBOOK
    }
}

/** New notebook from a PDF (LibretaCore `importPDF`). One transaction. */
fun LibretaStore.importPdf(data: ByteArray, fileName: String, folderId: String? = null): PdfImportResult =
    MemoryBudget.guard("El PDF") { importPdfChecked(data, fileName, folderId) }

/** [importPdf] from a file; PDFs too large for this heap are refused with a Spanish error before reading them. */
fun LibretaStore.importPdf(file: File, fileName: String = file.name, folderId: String? = null): PdfImportResult {
    if (file.length() > PdfLimits.MAX_BYTES) invalid(PdfImporter.TOO_LARGE)
    return MemoryBudget.loadWhole(file, "El PDF") { importPdfChecked(it, fileName, folderId) }
}

private fun LibretaStore.importPdfChecked(data: ByteArray, fileName: String, folderId: String?): PdfImportResult {
    val file = PdfImporter.open(data)
    val info = PdfImporter.inspect(file)
    val texts = PdfTextExtractor.pageTexts(file)
    // Like PDFImporter.thumbnail: only a first page within the render budget is drawn.
    val renderer = PdfImporter.thumbnailRenderer
    val thumbnail = if (renderer != null && PdfRenderBudget.canRender(file, 0)) {
        runCatching { renderer.thumbnail(data, 0, PdfImporter.THUMBNAIL_MAX_PIXELS) }.getOrNull()
    } else {
        null
    }
    return write {
        val asset = storeAsset(data, "application/pdf", pageCount = info.pageCount)
        var cover = CoverSpec.default
        if (thumbnail != null) {
            runCatching { importImage(thumbnail) }.getOrNull()?.let { image ->
                cover = CoverSpec(CoverDesign.PHOTO, "#3A3A3C", false, image.id)
            }
        }
        val first = PaperSpec.custom(PaperTemplate.BLANK, PaperColor.WHITE, info.pageSizes[0].width, info.pageSizes[0].height)
        val n = createNotebook(PdfImporter.notebookTitle(info, fileName), folderId, cover, first)
        val firstPage = pages(n.id)[0]
        setBackground(PageBackground.Pdf(asset.id, 0), firstPage.id)
        val pages = arrayListOf(requirePage(firstPage.id))
        if (info.pageCount > 1) {
            val specs = (1 until info.pageCount).map { i ->
                PaperSpec.custom(PaperTemplate.BLANK, PaperColor.WHITE, info.pageSizes[i].width, info.pageSizes[i].height) to
                    (PageBackground.Pdf(asset.id, i) as PageBackground)
            }
            pages += insertPages(n.id, PagePosition.End, specs)
        }
        pages.forEachIndexed { i, p -> if (i < texts.size && texts[i].isNotEmpty()) setPageText(p.id, texts[i]) }
        PdfImportResult(requireNotebook(n.id), pages, asset)
    }
}

/** Inserts the pages of a PDF into a notebook at `position` (LibretaCore `insertPDFPages`). */
fun LibretaStore.insertPdfPages(data: ByteArray, notebookId: String, position: PagePosition): List<Page> {
    val file = PdfImporter.open(data)
    val info = PdfImporter.inspect(file)
    val texts = PdfTextExtractor.pageTexts(file)
    return write {
        requireNotebook(notebookId)
        val asset = storeAsset(data, "application/pdf", pageCount = info.pageCount)
        val specs = (0 until info.pageCount).map { i ->
            PaperSpec.custom(PaperTemplate.BLANK, PaperColor.WHITE, info.pageSizes[i].width, info.pageSizes[i].height) to
                (PageBackground.Pdf(asset.id, i) as PageBackground)
        }
        val pages = insertPages(notebookId, position, specs)
        pages.forEachIndexed { i, p -> if (i < texts.size && texts[i].isNotEmpty()) setPageText(p.id, texts[i]) }
        pages
    }
}

/** PDF text strings (document info). */
internal object PdfText {
    private val pdfDocHigh = intArrayOf(
        0x2022, 0x2020, 0x2021, 0x2026, 0x2014, 0x2013, 0x0192, 0x2044, 0x2039, 0x203A, 0x2212, 0x2030, 0x201E, 0x201C, 0x201D, 0x2018,
        0x2019, 0x201A, 0x2122, 0xFB01, 0xFB02, 0x0141, 0x0152, 0x0160, 0x0178, 0x017D, 0x0131, 0x0142, 0x0153, 0x0161, 0x017E, 0xFFFD,
        0x20AC,
    )
    private val pdfDocLow = intArrayOf(0x02D8, 0x02C7, 0x02C6, 0x02D9, 0x02DD, 0x02DB, 0x02DA, 0x02DC)

    /** A PDF text string: UTF-16BE with a byte order mark, UTF-8 with one, else PDFDocEncoding. */
    fun textString(b: ByteArray): String {
        if (b.size >= 2 && (b[0].toInt() and 0xFF) == 0xFE && (b[1].toInt() and 0xFF) == 0xFF) return utf16(b, 2)
        if (b.size >= 3 && (b[0].toInt() and 0xFF) == 0xEF && (b[1].toInt() and 0xFF) == 0xBB && (b[2].toInt() and 0xFF) == 0xBF) {
            return String(b, 3, b.size - 3, Charsets.UTF_8)
        }
        val sb = StringBuilder(b.size)
        for (x in b) {
            val c = x.toInt() and 0xFF
            sb.append(
                when (c) {
                    in 0x18..0x1F -> pdfDocLow[c - 0x18].toChar()
                    in 0x80..0xA0 -> pdfDocHigh[c - 0x80].toChar()
                    0xAD -> '�'
                    else -> c.toChar()
                },
            )
        }
        return sb.toString()
    }

    /** UTF-16BE units from `from` (an odd trailing byte dropped); lone surrogates become U+FFFD. */
    fun utf16(b: ByteArray, from: Int = 0): String {
        val n = (b.size - from) / 2
        val units = CharArray(maxOf(0, n)) { (((b[from + 2 * it].toInt() and 0xFF) shl 8) or (b[from + 2 * it + 1].toInt() and 0xFF)).toChar() }
        return unitsString(units)
    }

    fun unitsString(units: CharArray): String {
        val sb = StringBuilder(units.size)
        var i = 0
        while (i < units.size) {
            val c = units[i]
            if (Character.isHighSurrogate(c) && i + 1 < units.size && Character.isLowSurrogate(units[i + 1])) {
                sb.append(c).append(units[i + 1]); i += 2; continue
            }
            sb.append(if (Character.isSurrogate(c)) '�' else c)
            i++
        }
        return sb.toString()
    }
}

/** Text of PDF pages for search: the rules of LibretaCore's `PDFTextExtractor` (see its doc comment). */
object PdfTextExtractor {
    const val MAX_PAGE_CHARACTERS = 65_536
    const val MAX_DOCUMENT_CHARACTERS = 8 shl 20
    const val MAX_TEXT_OPERATORS_PER_PAGE = 200_000
    const val DEADLINE_MILLIS = 30_000L

    /** Plain text of every page; throws `invalid` (as [PdfImporter.open]) when the data is not a PDF that opens. */
    fun pageTexts(data: ByteArray): List<String> = pageTexts(PdfImporter.open(data))

    fun pageTexts(file: PdfFile, deadlineMillis: Long = DEADLINE_MILLIS): List<String> {
        val state = DocumentState(System.nanoTime() + deadlineMillis * 1_000_000)
        val out = ArrayList<String>(file.pages.size)
        for (page in file.pages) {
            if (state.expired || state.characters >= MAX_DOCUMENT_CHARACTERS) {
                out.add("")
                continue
            }
            val text = runCatching { pageText(file.doc, page, state) }.getOrDefault("")
            state.characters += text.codePointCount(0, text.length)
            out.add(text)
        }
        return out
    }

    internal class DocumentState(private val deadline: Long) {
        val cmapBytes = intArrayOf(0)
        val cmapEntries = intArrayOf(0)
        var characters = 0
        val decoders = java.util.IdentityHashMap<PdfObj.Dict, FontDecoder>()
        var expired = false

        fun checkDeadline(): Boolean {
            if (!expired && System.nanoTime() > deadline) expired = true
            return expired
        }
    }

    internal const val MAX_STEPS = 4_000_000

    /** Operands kept on the content stream's stack (the oldest go first): operators only look at the top few. */
    internal const val MAX_OPERANDS = 4_096

    internal fun pageText(doc: PdfDocument, page: PdfObj.Dict, state: DocumentState): String {
        if (!PdfBudget.pageFits(doc, page).first) return ""
        val c = PageCollector(state)
        val fonts = doc.dict(doc.dict(doc.inherited(page, "Resources"))?.get("Font"))
        val lx = PdfLexer(contents(doc, page), contentStream = true)
        // CoreGraphics' operand stack (CGPDFScanner, probed 2026-12-10, conformance pdf/mutants.json): operands stay
        // on it until an operator pops them (leftovers carry over to later operators, across BT/ET, and unknown
        // operators or stray delimiters change nothing). Popping a number that is not one leaves it there; popping a
        // string, name or array takes the top object even when it is something else. Bounded (oldest dropped).
        val stack = ArrayDeque<PdfObj>()
        fun popNumber(): Double? {
            val top = stack.lastOrNull() as? PdfObj.Num ?: return null
            stack.removeLast()
            return top.value
        }
        fun popObject(): PdfObj? = stack.removeLastOrNull()
        var inlineImageBase = -1
        var steps = 0
        scan@ while (!lx.atEnd && steps < MAX_STEPS) {
            steps++
            val o = lx.next(refs = false) ?: break
            if (o !is PdfObj.Op) {
                stack.addLast(o)
                if (stack.size > MAX_OPERANDS) stack.removeFirst()
                continue
            }
            when (o.name) {
                "Tf" -> {
                    if (!c.step()) break@scan
                    val size = popNumber() ?: 0.0
                    c.fontSize = if (size.isFinite()) Math.abs(size) else 0.0
                    (popObject() as? PdfObj.Name)?.let { c.setFont(doc, fonts, it.name) }
                }
                "Tj" -> {
                    if (!c.step()) break@scan
                    c.placeObject(0.0, 1.0)
                    c.show(popObject())
                }
                "'", "\"" -> {
                    if (!c.step()) break@scan
                    c.objectStart = false
                    c.newline(); c.lineY = null; c.show(popObject())
                }
                "BT" -> {
                    if (!c.step()) break@scan
                    // An empty object in between (BT … ET BT) keeps the line of the one before.
                    if (!c.objectStart) c.previousY = c.lineY
                    c.objectStart = true
                    c.lineY = 0.0
                    c.scaleY = 1.0
                }
                "TJ" -> {
                    if (!c.step()) break@scan
                    c.placeObject(0.0, 1.0)
                    (popObject() as? PdfObj.Arr)?.let { array ->
                        for (item in array.items) {
                            when (item) {
                                is PdfObj.Str -> c.current.append(c.decode(item.bytes))
                                is PdfObj.Num -> if (item.value < -200) c.current.append(' ')
                                else -> {}
                            }
                        }
                    }
                }
                "Td", "TD" -> {
                    if (!c.step()) break@scan
                    val ty = popNumber()
                    if (ty != null && ty.isFinite()) {
                        if (!c.placeObject(ty, 1.0) && Math.abs(ty) > c.tolerance(1.0)) c.newline()
                        c.lineY = c.lineY?.let { it + ty * c.scaleY }
                    }
                }
                "T*" -> {
                    if (!c.step()) break@scan
                    c.objectStart = false
                    c.newline()
                    c.lineY = null
                }
                "Tm" -> {
                    if (!c.step()) break@scan
                    val f = popNumber()
                    val e = f?.let { popNumber() }
                    val d = e?.let { popNumber() }
                    val cc = d?.let { popNumber() }
                    if (f != null && e != null && d != null && cc != null && f.isFinite() && d.isFinite() && cc.isFinite()) {
                        val scale = Math.sqrt(cc * cc + d * d)
                        val y = c.lineY
                        if (!c.placeObject(f, scale) && (y == null || Math.abs(y - f) > c.tolerance(scale))) c.newline()
                        c.lineY = f
                        c.scaleY = d
                    }
                }
                // An inline image's dictionary never reaches the operand stack.
                "BI" -> inlineImageBase = stack.size
                "ID" -> {
                    while (inlineImageBase >= 0 && stack.size > inlineImageBase) stack.removeLast()
                    inlineImageBase = -1
                    lx.skipInlineImage()
                }
            }
        }
        c.newline()
        return c.text
    }

    /** The page's content streams decoded and joined (at most [PdfBudget.MAX_CONTENT_TEXT_BYTES]). */
    internal fun contents(doc: PdfDocument, page: PdfObj.Dict): ByteArray {
        val out = ByteArrayOutputStream()
        fun take(s: PdfObj.Stream, separator: Boolean) {
            val room = PdfBudget.MAX_CONTENT_TEXT_BYTES - out.size()
            if (room <= 0) return
            val bytes = doc.streamBytes(s, PdfBudget.MAX_CONTENT_BYTES.coerceAtMost(Int.MAX_VALUE), room) ?: return
            out.write(bytes)
            if (separator && out.size() < PdfBudget.MAX_CONTENT_TEXT_BYTES) out.write(10)
        }
        when (val c = doc.resolve(page["Contents"])) {
            is PdfObj.Stream -> take(c, false)
            is PdfObj.Arr -> {
                // Every part must be a stream, or the page has no content (CoreGraphics).
                val parts = c.items.map { doc.resolve(it) as? PdfObj.Stream ?: return ByteArray(0) }
                for (part in parts) take(part, true)
            }
            else -> {}
        }
        return out.toByteArray()
    }

    internal class PageCollector(private val state: DocumentState) {
        val lines = ArrayList<String>()
        var characters = 0
        var current = StringBuilder()
        var decoder: FontDecoder? = null
        var lineY: Double? = null
        var scaleY = 1.0
        var fontSize = 0.0
        var operators = 0
        var full = false

        fun tolerance(scale: Double): Double = swiftMax(0.01, 0.5 * fontSize * Math.abs(scale))

        /** A `BT` was read and nothing placed or showed text since. */
        var objectStart = false

        /** `lineY` when that `BT` was read: the line a new text object may continue. */
        var previousY: Double? = null

        /**
         * The first placement of a text object at `y` (Swift `placeObject`): true when judged against the line before
         * its `BT` (a new line, or the line continued after a space); false otherwise (the usual rules apply).
         */
        fun placeObject(y: Double, scale: Double): Boolean {
            if (!objectStart) return false
            objectStart = false
            val prev = previousY ?: return false
            if (Math.abs(y - prev) > tolerance(scale)) {
                newline()
            } else if (current.isNotEmpty()) {
                val last = current.codePointBefore(current.length)
                if (!isSpace(last)) current.append(' ')
            }
            return true
        }

        val text: String
            get() {
                val joined = lines.joinToString("\n")
                val count = joined.codePointCount(0, joined.length)
                if (count <= MAX_PAGE_CHARACTERS) return joined
                return joined.substring(0, joined.offsetByCodePoints(0, MAX_PAGE_CHARACTERS))
            }

        fun step(): Boolean {
            operators++
            if (full || operators > MAX_TEXT_OPERATORS_PER_PAGE || (operators % 256 == 0 && state.checkDeadline()) || state.expired) {
                return false
            }
            return true
        }

        fun newline() {
            val raw = current.toString()
            current = StringBuilder()
            if (full) return
            val line = clean(raw)
            if (line.isEmpty()) return
            lines.add(line)
            characters += line.codePointCount(0, line.length) + 1
            if (characters > MAX_PAGE_CHARACTERS) full = true
        }

        fun show(o: PdfObj?) {
            val s = o as? PdfObj.Str ?: return
            current.append(decode(s.bytes))
        }

        fun setFont(doc: PdfDocument, fonts: PdfObj.Dict?, name: String) {
            val font = doc.dict(fonts?.get(name))
            if (font == null) { decoder = null; return }
            state.decoders[font]?.let { decoder = it; return }
            val d = FontDecoder.forFont(doc, font, state.cmapBytes, state.cmapEntries)
            state.decoders[font] = d
            decoder = d
        }

        fun decode(bytes: ByteArray): String = (decoder ?: FontDecoder.SIMPLE).decode(bytes)
    }

    // MARK: Cleaning

    fun isSpace(v: Int): Boolean = v in 0x09..0x0D || v == 0x20 || v == 0x85 || v == 0xA0 || v == 0x1680 || v in 0x2000..0x200A ||
        v == 0x2028 || v == 0x2029 || v == 0x202F || v == 0x205F || v == 0x3000

    fun isDropped(v: Int): Boolean = v in 0x00..0x1F || v in 0x7F..0x9F || v == 0x200B || v == 0xFEFF || v == 0xFFFD

    private val ligatures = mapOf(0xFB00 to "ff", 0xFB01 to "fi", 0xFB02 to "fl", 0xFB03 to "ffi", 0xFB04 to "ffl", 0xFB05 to "st", 0xFB06 to "st")

    /** A line cleaned for search (LibretaCore `PDFTextExtractor.clean`). */
    fun clean(s: String): String {
        val out = StringBuilder(s.length)
        var pendingSpace = false
        var i = 0
        while (i < s.length) {
            val u = s.codePointAt(i)
            i += Character.charCount(u)
            if (isSpace(u)) { pendingSpace = out.isNotEmpty(); continue }
            if (isDropped(u)) continue
            if (pendingSpace) { out.append(' '); pendingSpace = false }
            val lig = ligatures[u]
            if (lig != null) out.append(lig) else out.appendCodePoint(u)
        }
        return out.toString()
    }

    internal val cp1252High = intArrayOf(
        0x20AC, 0x81, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x8D, 0x017D, 0x8F,
        0x90, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x9D, 0x017E, 0x0178,
    )

    fun cp1252(bytes: ByteArray): String {
        val sb = StringBuilder(bytes.size)
        for (x in bytes) {
            val b = x.toInt() and 0xFF
            sb.appendCodePoint(if (b in 0x80..0x9F) cp1252High[b - 0x80] else b)
        }
        return sb.toString()
    }

    /** Base encodings of simple fonts without ToUnicode. */
    enum class SimpleEncoding {
        WIN_ANSI, MAC_ROMAN, STANDARD;

        fun text(b: Int): String = when (this) {
            WIN_ANSI -> String(Character.toChars(if (b in 0x80..0x9F) cp1252High[b - 0x80] else b))
            MAC_ROMAN -> String(Character.toChars(if (b >= 0x80) macRomanHigh[b - 0x80] else b))
            STANDARD -> when {
                b == 0x27 -> "’"
                b == 0x60 -> "‘"
                b < 0x80 -> b.toChar().toString()
                else -> standardHigh[b]?.let { glyphText(it) } ?: ""
            }
        }

        companion object {
            fun named(name: String): SimpleEncoding = when (name) {
                "MacRomanEncoding" -> MAC_ROMAN
                "StandardEncoding" -> STANDARD
                else -> WIN_ANSI
            }

            fun defaultFor(subtype: String?): SimpleEncoding = if (subtype == "TrueType") WIN_ANSI else STANDARD
        }
    }

    internal val standardHigh: Map<Int, String> = mapOf(
        0xA1 to "exclamdown", 0xA2 to "cent", 0xA3 to "sterling", 0xA4 to "fraction", 0xA5 to "yen", 0xA6 to "florin", 0xA7 to "section",
        0xA8 to "currency", 0xA9 to "quotesingle", 0xAA to "quotedblleft", 0xAB to "guillemotleft", 0xAC to "guilsinglleft",
        0xAD to "guilsinglright", 0xAE to "fi", 0xAF to "fl", 0xB1 to "endash", 0xB2 to "dagger", 0xB3 to "daggerdbl",
        0xB4 to "periodcentered", 0xB6 to "paragraph", 0xB7 to "bullet", 0xB8 to "quotesinglbase", 0xB9 to "quotedblbase",
        0xBA to "quotedblright", 0xBB to "guillemotright", 0xBC to "ellipsis", 0xBD to "perthousand", 0xBF to "questiondown",
        0xC1 to "grave", 0xC2 to "acute", 0xC3 to "circumflex", 0xC4 to "tilde", 0xC5 to "macron", 0xC6 to "breve", 0xC7 to "dotaccent",
        0xC8 to "dieresis", 0xCA to "ring", 0xCB to "cedilla", 0xCD to "hungarumlaut", 0xCE to "ogonek", 0xCF to "caron",
        0xD0 to "emdash", 0xE1 to "AE", 0xE3 to "ordfeminine", 0xE8 to "Lslash", 0xE9 to "Oslash", 0xEA to "OE", 0xEB to "ordmasculine",
        0xF1 to "ae", 0xF5 to "dotlessi", 0xF8 to "lslash", 0xF9 to "oslash", 0xFA to "oe", 0xFB to "germandbls",
    )

    internal val macRomanHigh = intArrayOf(
        0x00C4, 0x00C5, 0x00C7, 0x00C9, 0x00D1, 0x00D6, 0x00DC, 0x00E1, 0x00E0, 0x00E2, 0x00E4, 0x00E3, 0x00E5, 0x00E7, 0x00E9, 0x00E8,
        0x00EA, 0x00EB, 0x00ED, 0x00EC, 0x00EE, 0x00EF, 0x00F1, 0x00F3, 0x00F2, 0x00F4, 0x00F6, 0x00F5, 0x00FA, 0x00F9, 0x00FB, 0x00FC,
        0x2020, 0x00B0, 0x00A2, 0x00A3, 0x00A7, 0x2022, 0x00B6, 0x00DF, 0x00AE, 0x00A9, 0x2122, 0x00B4, 0x00A8, 0x2260, 0x00C6, 0x00D8,
        0x221E, 0x00B1, 0x2264, 0x2265, 0x00A5, 0x00B5, 0x2202, 0x2211, 0x220F, 0x03C0, 0x222B, 0x00AA, 0x00BA, 0x03A9, 0x00E6, 0x00F8,
        0x00BF, 0x00A1, 0x00AC, 0x221A, 0x0192, 0x2248, 0x2206, 0x00AB, 0x00BB, 0x2026, 0x00A0, 0x00C0, 0x00C3, 0x00D5, 0x0152, 0x0153,
        0x2013, 0x2014, 0x201C, 0x201D, 0x2018, 0x2019, 0x00F7, 0x25CA, 0x00FF, 0x0178, 0x2044, 0x20AC, 0x2039, 0x203A, 0xFB01, 0xFB02,
        0x2021, 0x00B7, 0x201A, 0x201E, 0x2030, 0x00C2, 0x00CA, 0x00C1, 0x00CB, 0x00C8, 0x00CD, 0x00CE, 0x00CF, 0x00CC, 0x00D3, 0x00D4,
        0xF8FF, 0x00D2, 0x00DA, 0x00DB, 0x00D9, 0x0131, 0x02C6, 0x02DC, 0x00AF, 0x02D8, 0x02D9, 0x02DA, 0x00B8, 0x02DD, 0x02DB, 0x02C7,
    )

    /** Text of a glyph name (LibretaCore `glyphText`). */
    fun glyphText(name: String, depth: Int = 0): String {
        glyphNames[name]?.let { return it }
        val chars = Unicode.graphemes(name)
        fun hexScalars(h: List<String>, group: Int): String? {
            if (h.isEmpty() || group <= 0 || h.size % group != 0) return null
            if (!h.all { it.length == 1 && (it[0] in '0'..'9' || it[0] in 'a'..'f' || it[0] in 'A'..'F') }) return null
            val sb = StringBuilder()
            var i = 0
            while (i < h.size) {
                val v = h.subList(i, i + group).joinToString("").toLong(16)
                if (v > 0x10FFFF || v in 0xD800..0xDFFF) return null
                sb.appendCodePoint(v.toInt())
                i += group
            }
            return sb.toString()
        }
        if (name.startsWith("uni")) hexScalars(chars.drop(3), 4)?.let { return it }
        if (name.startsWith("u") && chars.size in 5..7) hexScalars(chars.drop(1), chars.size - 1)?.let { return it }
        if (depth >= 2) return ""
        val dot = name.indexOf('.')
        if (dot > 0) return glyphText(name.substring(0, dot), depth + 1)
        if (name.contains('_')) return name.split('_').filter { it.isNotEmpty() }.joinToString("") { glyphText(it, depth + 1) }
        return ""
    }

    internal val glyphNames: Map<String, String> = mapOf(
        "A" to "A", "AE" to "Æ", "Aacute" to "Á", "Acircumflex" to "Â", "Adieresis" to "Ä",
        "Agrave" to "À", "Aring" to "Å", "Atilde" to "Ã", "B" to "B", "C" to "C", "Ccedilla" to "Ç", "D" to "D",
        "Delta" to "∆", "E" to "E", "Eacute" to "É", "Ecircumflex" to "Ê", "Edieresis" to "Ë",
        "Egrave" to "È", "Eth" to "Ð", "Euro" to "€", "F" to "F", "G" to "G", "H" to "H", "I" to "I",
        "Iacute" to "Í", "Icircumflex" to "Î", "Idieresis" to "Ï", "Igrave" to "Ì", "J" to "J", "K" to "K",
        "L" to "L", "Lslash" to "Ł", "M" to "M", "N" to "N", "Ntilde" to "Ñ", "O" to "O", "OE" to "Œ",
        "Oacute" to "Ó", "Ocircumflex" to "Ô", "Odieresis" to "Ö", "Ograve" to "Ò", "Ohm" to "Ω",
        "Omega" to "Ω", "Oslash" to "Ø", "Otilde" to "Õ", "P" to "P", "Q" to "Q", "R" to "R", "S" to "S",
        "Scaron" to "Š", "T" to "T", "Thorn" to "Þ", "U" to "U", "Uacute" to "Ú", "Ucircumflex" to "Û",
        "Udieresis" to "Ü", "Ugrave" to "Ù", "V" to "V", "W" to "W", "X" to "X", "Y" to "Y", "Yacute" to "Ý",
        "Ydieresis" to "Ÿ", "Z" to "Z", "Zcaron" to "Ž", "a" to "a", "aacute" to "á", "acircumflex" to "â",
        "acute" to "´", "adieresis" to "ä", "ae" to "æ", "agrave" to "à", "ampersand" to "&",
        "approxequal" to "≈", "aring" to "å", "asciicircum" to "^", "asciitilde" to "~", "asterisk" to "*",
        "at" to "@", "atilde" to "ã", "b" to "b", "backslash" to "\\", "bar" to "|", "braceleft" to "{", "braceright" to "}",
        "bracketleft" to "[", "bracketright" to "]", "breve" to "˘", "brokenbar" to "¦", "bullet" to "•",
        "c" to "c", "caron" to "ˇ", "ccedilla" to "ç", "cedilla" to "¸", "cent" to "¢",
        "circumflex" to "ˆ", "colon" to ":", "comma" to ",", "copyright" to "©", "currency" to "¤", "d" to "d",
        "dagger" to "†", "daggerdbl" to "‡", "degree" to "°", "dieresis" to "¨", "divide" to "÷",
        "dollar" to "$", "dotaccent" to "˙", "dotlessi" to "ı", "e" to "e", "eacute" to "é",
        "ecircumflex" to "ê", "edieresis" to "ë", "egrave" to "è", "eight" to "8", "ellipsis" to "…",
        "emdash" to "—", "endash" to "–", "equal" to "=", "eth" to "ð", "exclam" to "!",
        "exclamdown" to "¡", "f" to "f", "ff" to "ﬀ", "ffi" to "ﬃ", "ffl" to "ﬄ", "fi" to "ﬁ",
        "five" to "5", "fl" to "ﬂ", "florin" to "ƒ", "four" to "4", "fraction" to "⁄", "g" to "g",
        "germandbls" to "ß", "grave" to "`", "greater" to ">", "greaterequal" to "≥", "guillemotleft" to "«",
        "guillemotright" to "»", "guilsinglleft" to "‹", "guilsinglright" to "›", "h" to "h",
        "hungarumlaut" to "˝", "hyphen" to "-", "i" to "i", "iacute" to "í", "icircumflex" to "î",
        "idieresis" to "ï", "igrave" to "ì", "infinity" to "∞", "integral" to "∫", "j" to "j", "k" to "k",
        "l" to "l", "less" to "<", "lessequal" to "≤", "logicalnot" to "¬", "lozenge" to "◊",
        "lslash" to "ł", "m" to "m", "macron" to "¯", "minus" to "−", "mu" to "µ", "mu1" to "µ",
        "multiply" to "×", "n" to "n", "nbspace" to " ", "nine" to "9", "nonbreakingspace" to " ",
        "notequal" to "≠", "ntilde" to "ñ", "numbersign" to "#", "o" to "o", "oacute" to "ó",
        "ocircumflex" to "ô", "odieresis" to "ö", "oe" to "œ", "ogonek" to "˛", "ograve" to "ò",
        "one" to "1", "onehalf" to "½", "onequarter" to "¼", "onesuperior" to "¹", "ordfeminine" to "ª",
        "ordmasculine" to "º", "oslash" to "ø", "otilde" to "õ", "p" to "p", "paragraph" to "¶",
        "parenleft" to "(", "parenright" to ")", "partialdiff" to "∂", "percent" to "%", "period" to ".",
        "periodcentered" to "·", "perthousand" to "‰", "pi" to "π", "plus" to "+", "plusminus" to "±",
        "product" to "∏", "q" to "q", "question" to "?", "questiondown" to "¿", "quotedbl" to "\"",
        "quotedblbase" to "„", "quotedblleft" to "“", "quotedblright" to "”", "quoteleft" to "‘",
        "quoteright" to "’", "quotesinglbase" to "‚", "quotesingle" to "'", "r" to "r", "radical" to "√",
        "registered" to "®", "ring" to "˚", "s" to "s", "scaron" to "š", "section" to "§",
        "semicolon" to ";", "seven" to "7", "sfthyphen" to "­", "six" to "6", "slash" to "/", "space" to " ",
        "sterling" to "£", "summation" to "∑", "t" to "t", "thorn" to "þ", "three" to "3",
        "threequarters" to "¾", "threesuperior" to "³", "tilde" to "˜", "trademark" to "™", "two" to "2",
        "twosuperior" to "²", "u" to "u", "uacute" to "ú", "ucircumflex" to "û", "udieresis" to "ü",
        "ugrave" to "ù", "underscore" to "_", "uni00A0" to " ", "v" to "v", "w" to "w", "x" to "x", "y" to "y",
        "yacute" to "ý", "ydieresis" to "ÿ", "yen" to "¥", "z" to "z", "zcaron" to "ž", "zero" to "0",
    )

    /** Maps the codes of one font to text (LibretaCore `PDFTextExtractor.FontDecoder`). */
    class FontDecoder internal constructor() {
        private val map = HashMap<Long, String>()
        var codeBytes = 1
            private set
        private var undecodable = false
        private var hasMap = false
        var cut = false
            private set
        internal var base = SimpleEncoding.WIN_ANSI
        private val differences = HashMap<Int, String>()

        companion object {
            val SIMPLE = FontDecoder()

            internal fun forFont(doc: PdfDocument, font: PdfObj.Dict, cmapBytes: IntArray, cmapEntries: IntArray): FontDecoder {
                val d = FontDecoder()
                val subtype = (doc.resolve(font["Subtype"]) as? PdfObj.Name)?.name?.let(::nameText)
                val isComposite = subtype == "Type0"
                val stream = doc.resolve(font["ToUnicode"]) as? PdfObj.Stream
                val worst = stream?.let { PdfBudget.worstCase(doc, it) }
                if (stream != null && cmapBytes[0] < PdfBudget.MAX_CMAP_TOTAL_BYTES && cmapEntries[0] < PdfBudget.MAX_CMAP_TOTAL_ENTRIES &&
                    worst != null && worst <= PdfBudget.MAX_TO_UNICODE_BYTES
                ) {
                    val data = doc.streamBytes(stream, PdfBudget.MAX_TO_UNICODE_BYTES, PdfBudget.MAX_CMAP_TEXT_BYTES)
                    if (data != null) {
                        cmapBytes[0] += data.size
                        val limit = minOf(PdfBudget.MAX_CMAP_ENTRIES, PdfBudget.MAX_CMAP_TOTAL_ENTRIES - cmapEntries[0])
                        cmapEntries[0] += d.parseCMap(String(data, Charsets.UTF_8), isComposite, limit)
                    } else if (isComposite) {
                        d.undecodable = true
                    }
                } else if (isComposite) {
                    d.undecodable = true
                }
                if (!d.hasMap && !isComposite) d.readEncoding(doc, font, subtype)
                return d
            }

            /** Names are bytes; CoreGraphics hands them out as C strings read as UTF-8. */
            internal fun nameText(latin1: String): String = String(latin1.toByteArray(Charsets.ISO_8859_1), Charsets.UTF_8)

            /** A simple encoding by name (conformance `pdf.decodeSimple`). */
            fun simple(encoding: SimpleEncoding, differences: Map<Int, String> = emptyMap()): FontDecoder {
                val d = FontDecoder()
                d.base = encoding
                d.differences.putAll(differences)
                return d
            }
        }

        private fun readEncoding(doc: PdfDocument, font: PdfObj.Dict, subtype: String?) {
            base = SimpleEncoding.defaultFor(subtype)
            when (val enc = doc.resolve(font["Encoding"])) {
                is PdfObj.Name -> base = SimpleEncoding.named(nameText(enc.name))
                is PdfObj.Dict -> {
                    (doc.resolve(enc["BaseEncoding"]) as? PdfObj.Name)?.let { base = SimpleEncoding.named(nameText(it.name)) }
                    val array = doc.resolve(enc["Differences"]) as? PdfObj.Arr ?: return
                    var code = -1L
                    for (item in array.items.take(1024)) {
                        when (val v = doc.resolve(item)) {
                            is PdfObj.Num -> if (v.value == Math.floor(v.value) && Math.abs(v.value) < 9.0e18) code = v.value.toLong()
                            is PdfObj.Name -> {
                                if (code in 0..255) differences[code.toInt()] = glyphText(nameText(v.name))
                                if (code >= 0) code++
                            }
                            else -> {}
                        }
                    }
                }
                else -> {}
            }
        }

        /** Parses a `ToUnicode` CMap; returns the entries created (at most `maxEntries`). */
        fun parseCMap(text: String, composite: Boolean, maxEntries: Int = PdfBudget.MAX_CMAP_ENTRIES): Int {
            codeBytes = if (composite) 2 else 1
            hasMap = true
            var entries = 0
            var stopped = false
            fun take(n: Long): Boolean {
                if (n > maxEntries - entries) { stopped = true; return false }
                entries += n.toInt()
                return true
            }
            val tokens = ArrayList<String>()
            var i = 0
            val n = text.length
            fun ws(cp: Int) = Unicode.isWhiteSpace(cp)
            while (i < n) {
                val ch = text.codePointAt(i)
                when {
                    ch == '<'.code -> {
                        val end = text.indexOf('>', i)
                        if (end < 0) { tokens.add(text.substring(i)); i = n } else { tokens.add(text.substring(i, end + 1)); i = end + 1 }
                    }
                    ch == '['.code || ch == ']'.code -> { tokens.add(ch.toChar().toString()); i++ }
                    ws(ch) -> i += Character.charCount(ch)
                    else -> {
                        var j = i
                        while (j < n) {
                            val c = text.codePointAt(j)
                            if (ws(c) || c == '<'.code || c == '['.code || c == ']'.code) break
                            j += Character.charCount(c)
                        }
                        tokens.add(text.substring(i, j)); i = j
                    }
                }
            }
            fun hexVal(c: Char): Int = when (c) {
                in '0'..'9' -> c - '0'
                in 'a'..'f' -> c - 'a' + 10
                in 'A'..'F' -> c - 'A' + 10
                else -> -1
            }
            fun hex(t: String): ByteArray? {
                if (t.length < 2 || !t.startsWith("<") || !t.endsWith(">")) return null
                val digits = StringBuilder()
                var k = 1
                while (k < t.length - 1) {
                    val c = t.codePointAt(k)
                    if (!ws(c)) digits.appendCodePoint(c)
                    k += Character.charCount(c)
                }
                if (digits.length % 2 != 0) return null
                val out = ByteArray(digits.length / 2)
                for (q in out.indices) {
                    val a = digits[2 * q]
                    val b = digits[2 * q + 1]
                    // Swift's UInt8(_:radix:) also takes a sign: "+F" is 15, "-0" is 0.
                    val v = when {
                        a == '+' && hexVal(b) >= 0 -> hexVal(b)
                        a == '-' && b == '0' -> 0
                        hexVal(a) >= 0 && hexVal(b) >= 0 -> hexVal(a) * 16 + hexVal(b)
                        else -> return null
                    }
                    out[q] = v.toByte()
                }
                return out
            }
            fun code(b: ByteArray): Long = b.fold(0L) { acc, x -> ((acc shl 8) or (x.toLong() and 0xFF)) and 0xFFFF_FFFFL }
            fun utf16Units(b: ByteArray): CharArray = CharArray(if (b.size >= 2) b.size / 2 else 0) {
                (((b[2 * it].toInt() and 0xFF) shl 8) or (b[2 * it + 1].toInt() and 0xFF)).toChar()
            }
            var k = 0
            var section = ""
            var sawCodespace = false
            parsing@ while (k < tokens.size) {
                val t = tokens[k]
                when (t) {
                    "begincodespacerange", "beginbfchar", "beginbfrange" -> { section = t; k++; continue@parsing }
                    "endcodespacerange", "endbfchar", "endbfrange" -> { section = ""; k++; continue@parsing }
                }
                when (section) {
                    "begincodespacerange" -> {
                        if (composite && !sawCodespace) {
                            val lo = hex(t)
                            if (lo != null && lo.isNotEmpty()) { codeBytes = minOf(4, lo.size); sawCodespace = true }
                        }
                        k += 2
                    }
                    "beginbfchar" -> {
                        if (k + 1 < tokens.size) {
                            val src = hex(tokens[k])
                            val dst = hex(tokens[k + 1])
                            if (src != null && dst != null) {
                                if (!take(1)) break@parsing
                                map[code(src)] = PdfText.unitsString(utf16Units(dst))
                            }
                        }
                        k += 2
                    }
                    "beginbfrange" -> {
                        val lo = if (k + 2 < tokens.size) hex(tokens[k]) else null
                        val hi = if (k + 2 < tokens.size) hex(tokens[k + 1]) else null
                        if (lo == null || hi == null) { k++; continue@parsing }
                        val a = code(lo)
                        val b = code(hi)
                        if (tokens[k + 2] == "[") {
                            var m = k + 3
                            var c = a
                            var past = false
                            while (m < tokens.size && tokens[m] != "]") {
                                val dst = hex(tokens[m])
                                if (dst != null && c <= b && !past) {
                                    if (!take(1)) break@parsing
                                    map[c] = PdfText.unitsString(utf16Units(dst))
                                }
                                if (c == 0xFFFF_FFFFL) past = true else c++
                                m++
                            }
                            k = m + 1
                        } else {
                            val dst = hex(tokens[k + 2])
                            if (dst != null && b >= a && b - a < 65_536) {
                                val units = utf16Units(dst)
                                if (units.isNotEmpty()) {
                                    if (!take(b - a + 1)) break@parsing
                                    var c = a
                                    while (c <= b) {
                                        map[c] = PdfText.unitsString(units)
                                        units[units.size - 1] = ((units[units.size - 1].code + 1) and 0xFFFF).toChar()
                                        c++
                                    }
                                }
                            }
                            k += 3
                        }
                    }
                    else -> k++
                }
            }
            cut = stopped
            return entries
        }

        fun decode(bytes: ByteArray): String {
            if (undecodable) return ""
            if (!hasMap) {
                if (differences.isEmpty() && base == SimpleEncoding.WIN_ANSI) return cp1252(bytes)
                val sb = StringBuilder()
                for (x in bytes) {
                    val b = x.toInt() and 0xFF
                    sb.append(differences[b] ?: base.text(b))
                }
                return sb.toString()
            }
            val sb = StringBuilder()
            var i = 0
            while (i + codeBytes <= bytes.size) {
                var c = 0L
                for (k in i until i + codeBytes) c = ((c shl 8) or (bytes[k].toLong() and 0xFF)) and 0xFFFF_FFFFL
                map[c]?.let { sb.append(it) }
                i += codeBytes
            }
            return sb.toString()
        }
    }
}

/**
 * Whether a PDF page may be drawn (LibretaCore `PDFBudget.canRender`): what drawing it decodes fits
 * ([PdfBudget.pageFits]) and it draws at most [PdfBudget.MAX_RENDER_OPERATORS] operators of
 * [PdfBudget.RENDER_OPERATORS], a Form XObject counted each time it is drawn. Renderers (the app's page view, PDF
 * thumbnails, export) skip a page that does not fit instead of hanging on it. Counted over the first
 * [PdfBudget.MAX_CONTENT_TEXT_BYTES] of decoded content per stream (CoreGraphics counts all of it: a page past that is
 * judged on its first 16 MiB).
 */
object PdfRenderBudget {
    private const val OVER = PdfBudget.MAX_RENDER_OPERATORS + 1

    fun canRender(data: ByteArray, pageIndex: Int): Boolean =
        runCatching { canRender(PdfImporter.open(data), pageIndex) }.getOrDefault(false)

    fun canRender(file: PdfFile, pageIndex: Int): Boolean {
        val page = file.pages.getOrNull(pageIndex) ?: return false
        val render = runCatching { PdfBudget.pageFits(file.doc, page).second }.getOrDefault(false)
        if (!render) return false
        return runCatching { Counter(file.doc).page(page) <= PdfBudget.MAX_RENDER_OPERATORS }.getOrDefault(false)
    }

    /** Operators drawing one page; Form XObject costs shared within the page, forms being counted tracked for cycles. */
    private class Counter(private val doc: PdfDocument) {
        private val known = java.util.IdentityHashMap<PdfObj.Stream, Int>()
        private val active = java.util.Collections.newSetFromMap(java.util.IdentityHashMap<PdfObj.Stream, Boolean>())

        fun page(page: PdfObj.Dict): Int =
            count(PdfTextExtractor.contents(doc, page), doc.dict(doc.inherited(page, "Resources")), 0)

        private fun count(bytes: ByteArray, resources: PdfObj.Dict?, depth: Int): Int {
            var total = 0
            fun add(n: Int) {
                total = if (total > Int.MAX_VALUE - n) Int.MAX_VALUE else total + n
            }
            val lx = PdfLexer(bytes, contentStream = true)
            var last: PdfObj? = null
            var steps = 0
            while (!lx.atEnd) {
                if (++steps > PdfTextExtractor.MAX_STEPS) return OVER
                val o = lx.next(refs = false) ?: break
                if (o !is PdfObj.Op) {
                    last = o
                    continue
                }
                when (o.name) {
                    "Do" -> {
                        add(1)
                        (last as? PdfObj.Name)?.let { add(formCost(it.name, resources, depth)) }
                    }
                    "ID" -> lx.skipInlineImage()
                    else -> if (o.name in PdfBudget.RENDER_OPERATORS) add(1)
                }
                last = null
                if (total > PdfBudget.MAX_RENDER_OPERATORS) return OVER
            }
            return minOf(total, OVER)
        }

        /** `Do name`: the operators of a Form XObject (images and unknown names cost nothing more). */
        private fun formCost(name: String, resources: PdfObj.Dict?, depth: Int): Int {
            val xobjects = doc.dict(resources?.get("XObject")) ?: return 0
            val form = doc.resolve(xobjects[name]) as? PdfObj.Stream ?: return 0
            if ((doc.resolve(form.dict["Subtype"]) as? PdfObj.Name)?.name != "Form") return 0
            known[form]?.let { return it }
            if (depth >= PdfBudget.MAX_RESOURCE_DEPTH || form in active) return OVER
            active.add(form)
            try {
                val bytes = doc.streamBytes(form, PdfBudget.MAX_CONTENT_BYTES, PdfBudget.MAX_CONTENT_TEXT_BYTES) ?: return OVER
                // A form without resources of its own uses its parent's.
                val cost = count(bytes, doc.dict(form.dict["Resources"]) ?: resources, depth + 1)
                known[form] = cost
                return cost
            } finally {
                active.remove(form)
            }
        }
    }
}
