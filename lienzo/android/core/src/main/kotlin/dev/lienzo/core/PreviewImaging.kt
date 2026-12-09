package dev.lienzo.core

/**
 * Pixels for link previews, supplied by the platform: decoding, scaling and encoding images, and rasterizing a PDF
 * page. Android uses `BitmapFactory` / `PdfRenderer` ([AndroidPreviewImaging], picked automatically); the JVM
 * tests use ImageIO + PDFBox (`JvmPreviewImaging` in :core's test fixtures). Everything else of a preview (sizes, PDF
 * title and first text line, crop box and rotation) is computed in common code, so it is identical everywhere.
 */
interface PreviewImagingBackend {
    /**
     * Decodes `data`, applies its EXIF `orientation` (1–8), scales it to exactly `width`×`height` (high quality) and
     * encodes it: JPEG (quality [PreviewImaging.JPEG_QUALITY]) when opaque, PNG when it has alpha. Null when it cannot
     * be decoded.
     */
    fun downscale(data: ByteArray, orientation: Int, width: Int, height: Int): EncodedImage?

    /**
     * Rasterizes page 1 of a PDF on white at exactly `width`×`height` (the page's crop box with its rotation applied
     * fills the image) and encodes it as JPEG (quality [PreviewImaging.JPEG_QUALITY]). Null when it cannot.
     */
    fun renderPdfFirstPage(data: ByteArray, width: Int, height: Int): ByteArray?
}

/** Bytes of an encoded image and their mime type (`image/jpeg` or `image/png`). */
class EncodedImage(val data: ByteArray, val mime: String)

/**
 * Image work of link previews (port of `PreviewImaging`): downscaling preview images and reading PDFs (title, first
 * text line, first page rendered as an image).
 *
 * Bytes produced here (downscaled images, rendered pages) differ between platforms: the conformance corpus pins their
 * mime type and pixel size, not their hash.
 */
object PreviewImaging {
    /** Longest side of a stored preview image or rendered PDF page. */
    const val MAX_PIXEL_SIZE = 1200
    /** JPEG quality of re-encoded previews. */
    const val JPEG_QUALITY = 0.85
    /**
     * Declared pixels (width × height, read from the image's header) a preview image or icon may have: a larger one is
     * never decoded (64 M, as [PdfBudget.MAX_IMAGE_PIXELS]). Port of Swift `maxSourcePixels`.
     */
    const val MAX_SOURCE_PIXELS = 64L shl 20

    /** True when an image of `width` × `height` declared pixels may be decoded for a preview ([MAX_SOURCE_PIXELS]). */
    fun fitsDecodeBudget(width: Int, height: Int): Boolean =
        width > 0 && height > 0 && width.toLong() * height.toLong() <= MAX_SOURCE_PIXELS

    /**
     * Platform pixels. Defaults to the Android implementation on Android, none elsewhere (tests install one); without
     * a backend, images larger than [MAX_PIXEL_SIZE] are not kept and PDFs get no page image.
     */
    @Volatile
    var backend: PreviewImagingBackend? = if (isAndroid()) AndroidPreviewImaging() else null

    /**
     * True on Android. [AndroidPreviewImaging] (compiled against android.jar) is only instantiated then, so the JVM
     * never loads it; referencing it directly (not by name) keeps it through R8.
     */
    private fun isAndroid(): Boolean = runCatching { Class.forName("android.graphics.pdf.PdfRenderer"); true }.getOrDefault(false)

    /**
     * Size that fits `max` on the longest side, keeping the aspect ratio (each side rounded half up, at least 1); null
     * when the image already fits.
     */
    fun fittedSize(width: Int, height: Int, max: Int = MAX_PIXEL_SIZE): Pair<Int, Int>? {
        if (width <= max && height <= max) return null
        val scale = max.toDouble() / maxOf(width, height).toDouble()
        return Pair(maxOf(1, roundHalfUp(width * scale)), maxOf(1, roundHalfUp(height * scale)))
    }

    private fun roundHalfUp(x: Double): Int = Math.floor(x + 0.5).toInt()

    /** Result of [downscale]. */
    class Downscaled(val data: ByteArray, val mime: String, val width: Int, val height: Int)

    /**
     * Re-encodes an image whose longest side exceeds [MAX_PIXEL_SIZE] at the fitted size (EXIF orientation applied):
     * JPEG (quality 0.85) when opaque, PNG when it has alpha. Null when it cannot be decoded or declares more than
     * [MAX_SOURCE_PIXELS].
     */
    fun downscale(data: ByteArray): Downscaled? {
        val size = AssetInspector.imageSize(data) ?: return null
        if (!fitsDecodeBudget(size.first, size.second)) return null
        val target = fittedSize(size.first, size.second) ?: return null
        val out = runCatching { backend?.downscale(data, AssetInspector.exifOrientation(data), target.first, target.second) }.getOrNull()
            ?: return null
        return Downscaled(out.data, out.mime, target.first, target.second)
    }

    /** Document-info titles that are leftovers of the authoring tool, not the document's title (lowercased). */
    val JUNK_PDF_TITLES: Set<String> = setOf(
        "untitled", "untitled document", "sin título", "sin titulo", "document", "documento", "title", "título", "titulo",
        "presentation", "powerpoint presentation", "presentación de powerpoint", "slide 1", "diapositiva 1", "none", "null",
        "unknown", "no title", "anonymous", "(anonymous)", "default",
    )
    /** Prefixes of tool-generated titles (lowercased): `Microsoft Word - informe.docx`. */
    val JUNK_PDF_TITLE_PREFIXES = listOf("microsoft word - ", "microsoft powerpoint - ", "microsoft excel - ", "untitled-", "untitled_")
    /** Extensions of authoring files: a title ending in one is a file name (`rfeet.qrk`, `Informe final.docx`). */
    val DOCUMENT_EXTENSIONS: Set<String> = setOf(
        "doc", "docx", "dot", "dotx", "odt", "rtf", "txt", "tex", "dvi", "ps", "eps", "pdf", "qxd", "qxp", "qrk", "indd",
        "pmd", "p65", "ppt", "pptx", "key", "pages", "xls", "xlsx", "wpd", "md", "htm", "html", "fm", "cdr", "ai", "psd",
    )

    /**
     * The document-info `Title` when it is a real title; null for junk: no letter or digit, [JUNK_PDF_TITLES],
     * [JUNK_PDF_TITLE_PREFIXES], a name ending in `.<DOCUMENT_EXTENSIONS>`, or a single word ending in `.<ext>` (2–5
     * letters or digits, at least one letter). Port of Swift `PreviewImaging.usablePDFTitle`.
     */
    fun usablePDFTitle(title: String?): String? {
        if (title == null) return null
        var i = 0
        var alnum = false
        while (i < title.length) {
            val cp = title.codePointAt(i)
            if (isFoundationAlphanumeric(cp)) { alnum = true; break }
            i += Character.charCount(cp)
        }
        if (!alnum) return null
        val lower = swiftLowercase(title)
        if (lower in JUNK_PDF_TITLES || JUNK_PDF_TITLE_PREFIXES.any { lower.startsWith(it) }) return null
        val dot = lower.lastIndexOf('.')
        if (dot >= 0) {
            val ext = lower.substring(dot + 1)
            if (ext in DOCUMENT_EXTENSIONS) return null
            if (!lower.contains(' ') && ext.length in 2..5 && ext.all { it in 'a'..'z' || it in 'A'..'Z' || it in '0'..'9' } &&
                ext.any { it in 'a'..'z' || it in 'A'..'Z' }
            ) return null
        }
        return title
    }

    /**
     * The document-info `Title` when it is a real title for the PDF at `url` ([usablePDFTitle]) and not just the file
     * name of `url` without its extension (compared case-insensitively after collapsing whitespace). Port of Swift
     * `usablePDFTitle(_:url:)`.
     */
    fun usablePDFTitle(title: String?, url: String?): String? {
        val t = usablePDFTitle(title) ?: return null
        val name = url?.let { LinkPreviewer.fileName(it) } ?: return t
        val dot = name.lastIndexOf('.')
        val stem = if (dot > 0) name.substring(0, dot) else name
        val a = swiftLowercase(HtmlText.collapse(stem))
        val b = swiftLowercase(HtmlText.collapse(t))
        return if (a.isNotEmpty() && a == b) null else t
    }

    /** What a PDF contributes to a preview. */
    class PdfInfo(
        /** `Title` of the document information dictionary (collapsed; null when empty). */
        val title: String?,
        /** First line of text of page 1 with a letter or digit (collapsed, ≤ 300 scalars). */
        val firstLine: String?,
        /** Page 1 rendered on white, longest side [MAX_PIXEL_SIZE], JPEG. */
        val image: ByteArray?,
        val width: Int,
        val height: Int,
        /**
         * True when page 1 may be rendered: what drawing it decodes fits [PdfBudget] and it draws at most
         * [PdfBudget.MAX_RENDER_OPERATORS] operators. ([image] is null when it was not asked for, or the render failed.)
         */
        val renderable: Boolean = false,
        /** Size page 1 renders at (longest side [MAX_PIXEL_SIZE]); 0 when it has no usable crop box. */
        internal val renderWidth: Int = 0,
        internal val renderHeight: Int = 0,
    ) {
        /** This info with page 1's rendered image. */
        internal fun withImage(image: ByteArray) = PdfInfo(title, firstLine, image, renderWidth, renderHeight, renderable, renderWidth, renderHeight)
    }

    /**
     * Reads a PDF; null when it is not one (or cannot be opened). Never throws. Decoding is bounded by [PdfBudget], so a
     * decompression bomb costs at most a few dozen MB, and a page drawing more than [PdfBudget.MAX_RENDER_OPERATORS]
     * operators is not rendered. `render = false` reads only the title and first line ([PdfInfo.renderable] still says
     * whether [renderFirstPage] may follow).
     */
    fun pdf(data: ByteArray, render: Boolean = true): PdfInfo? = runCatching { readPdf(data, render) }.getOrNull()

    private fun readPdf(data: ByteArray, render: Boolean): PdfInfo? {
        val facts = PdfInspector.read(data) ?: return null
        val box = facts.cropBox
        val bw = box[2] - box[0]
        val bh = box[3] - box[1]
        if (bw <= 0 || bh <= 0) return PdfInfo(facts.title, facts.firstLine, null, 0, 0)
        val sideways = facts.rotation == 90 || facts.rotation == 270
        val pw = if (sideways) bh else bw
        val ph = if (sideways) bw else bh
        val scale = MAX_PIXEL_SIZE / maxOf(pw, ph)
        val w = maxOf(1, roundHalfUp(pw * scale))
        val h = maxOf(1, roundHalfUp(ph * scale))
        // Never handed to the renderer when drawing page 1 would decode more than PdfBudget allows (or draw too much).
        val info = PdfInfo(facts.title, facts.firstLine, null, 0, 0, facts.renderable, w, h)
        if (!render || !facts.renderable) return info
        return renderFirstPage(data, info)?.let { info.withImage(it) } ?: info
    }

    /** Page 1 rendered at the size [pdf] computed; call it only when [PdfInfo.renderable]. Null when it cannot be. */
    internal fun renderFirstPage(data: ByteArray, info: PdfInfo): ByteArray? {
        if (!info.renderable || info.renderWidth <= 0 || info.renderHeight <= 0) return null
        return runCatching { backend?.renderPdfFirstPage(data, info.renderWidth, info.renderHeight) }.getOrNull()
    }
}
