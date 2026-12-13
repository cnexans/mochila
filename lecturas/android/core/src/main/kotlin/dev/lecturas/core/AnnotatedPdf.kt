@file:OptIn(LibretaInternalApi::class)

package dev.lecturas.core

import dev.libreta.core.CanonicalJson
import dev.libreta.core.Element
import dev.libreta.core.ElementContent
import dev.libreta.core.InkGeometry
import dev.libreta.core.JsonValue
import dev.libreta.core.LibretaInternalApi
import dev.libreta.core.PathCommand
import dev.libreta.core.FillRule
import dev.libreta.core.PdfComposer
import dev.libreta.core.PdfDictionary
import dev.libreta.core.PdfObject
import dev.libreta.core.PdfObjectIndex
import dev.libreta.core.PdfObjectWriter
import dev.libreta.core.Point
import dev.libreta.core.RGBAColor
import dev.libreta.core.StrokeBlob
import dev.libreta.core.StrokePoint
import dev.libreta.core.StrokeStyle
import dev.libreta.core.VectorPath
import dev.libreta.core.elements
import dev.libreta.core.page
import java.io.ByteArrayOutputStream
import java.io.File
import java.security.MessageDigest
import java.time.Instant
import java.time.ZoneOffset

// Notes/AnnotatedPDF.swift of LecturasCore: «PDF con anotaciones» (docs/SPEC.md «Annotated PDF export», D43), on
// LibretaCore Kotlin's A10 (PdfObjectIndex, PdfObjectWriter). The incremental update is byte-identical to Swift's for the
// same library state (pinned by conformance/notes/pdf/). Files A10 does not verify, and encrypted ones, are redrawn:
// Swift with CoreGraphics; here every original page is stacked by LibretaCore's PdfComposer under an overlay page whose
// content stream draws the same annotations as vectors (not byte-pinned, like Swift's redraw).

/** An annotated PDF written by [AnnotatedPdf.write] (Swift `ExportedPackage` with `incremental`). */
data class AnnotatedExport(val file: File, val bytes: Long, val sha256: String, val items: Int, val incremental: Boolean)

object AnnotatedPdf {
    const val HIGHLIGHT_ALPHA = 0.45

    /** The marker's stored alpha (0x59). */
    const val MARKER_ALPHA = 0.35

    /** Ink notes' `/Stamp`: the canvas drawn at half size next to the icon. */
    const val STAMP_SCALE = 0.5

    const val NO_PRINTING_MESSAGE = "Este PDF no permite imprimirse, así que no se exporta con anotaciones"

    /** Displayed page space (points, origin top-left, y down, `/Rotate` applied) → PDF user space. */
    class PageSpace(cropBox: List<Double>, rotate: Int) {
        val x0: Double
        val y0: Double
        val x1: Double
        val y1: Double
        val rotate: Int = ((rotate % 360) + 360) % 360

        init {
            val b = if (cropBox.size == 4) cropBox else listOf(0.0, 0.0, 612.0, 792.0)
            x0 = minOf(b[0], b[2]); x1 = maxOf(b[0], b[2]); y0 = minOf(b[1], b[3]); y1 = maxOf(b[1], b[3])
        }

        val width: Double get() = if (rotate == 90 || rotate == 270) y1 - y0 else x1 - x0
        val height: Double get() = if (rotate == 90 || rotate == 270) x1 - x0 else y1 - y0

        fun user(dx: Double, dy: Double): Pair<Double, Double> = when (rotate) {
            90 -> (x0 + dy) to (y0 + dx)
            180 -> (x1 - dx) to (y0 + dy)
            270 -> (x1 - dy) to (y1 - dx)
            else -> (x0 + dx) to (y1 - dy)
        }

        /** The user-space bounds of a displayed rect. */
        fun userRect(x: Double, y: Double, w: Double, h: Double): List<Double> {
            val pts = listOf(user(x, y), user(x + w, y), user(x, y + h), user(x + w, y + h))
            return listOf(pts.minOf { it.first }, pts.minOf { it.second }, pts.maxOf { it.first }, pts.maxOf { it.second })
        }
    }

    /** `D:YYYYMMDDHHmmSSZ` in UTC (the text of the PDF string). */
    fun date(ms: Long): String {
        val t = Instant.ofEpochMilli(Math.floorDiv(ms, 1000L) * 1000).atOffset(ZoneOffset.UTC)
        return String.format(java.util.Locale.ROOT, "D:%04d%02d%02d%02d%02d%02dZ", t.year, t.monthValue, t.dayOfMonth, t.hour, t.minute, t.second)
    }

    /**
     * Writes `file`; `includeSheets` adds the sheets that lie on a page (`--sheets`, D43). `invalid` «El libro no tiene
     * anotaciones para exportar» when there is nothing to write. The original in `books/` is never modified.
     */
    fun write(library: Library, bookId: String, file: File, includeSheets: Boolean = false): AnnotatedExport {
        val book = library.requireBook(bookId)
        if (book.format != BookFormat.PDF) throw Errors.invalid("Solo los PDF se exportan con anotaciones")
        val source = library.location.bookFile(book.fileName)
        val content = Content.collect(library, book, includeSheets)
        if (content.count == 0) throw Errors.invalid("El libro no tiene anotaciones para exportar")
        val index = runCatching { PdfObjectIndex.read(dev.libreta.core.PdfSource.file(source)) }.getOrNull()
        val out: ByteArray
        var incremental = false
        if (index != null && index.verified && !index.hasEncryption && index.pages.size == book.pageCount) {
            val original = try {
                source.readBytes()
            } catch (e: java.io.IOException) {
                throw Errors.ioError("No se puede leer «${book.fileName}»: ${SystemErrorText.spanish(e)}")
            }
            out = incrementalUpdate(original, index, content)
            incremental = true
        } else {
            out = redraw(library, book, content)
        }
        writeAtomically(out, file)
        return AnnotatedExport(file, out.size.toLong(), Hashing.sha256(out), content.count, incremental)
    }

    internal fun writeAtomically(data: ByteArray, file: File) {
        file.absoluteFile.parentFile?.mkdirs()
        val tmp = File(file.absoluteFile.parentFile, ".${file.name}.tmp")
        try {
            tmp.writeBytes(data)
            if (!tmp.renameTo(file)) throw java.io.IOException("rename")
        } catch (e: java.io.IOException) {
            tmp.delete()
            throw Errors.ioError("No se puede escribir ${file.name}: ${SystemErrorText.spanish(e)}")
        }
    }

    // MARK: What is exported

    class SheetOnPage(val sheet: Sheet, val scale: Double, val elements: List<Element>)

    class Content {
        val highlights = HashMap<Int, MutableList<Highlight>>()
        val markers = HashMap<Int, MutableList<MarkerStroke>>()
        val stickies = HashMap<Int, MutableList<StickyNote>>()
        val sheets = HashMap<Int, MutableList<SheetOnPage>>()
        val json = ArrayList<JsonValue>()

        val count: Int get() = highlights.values.sumOf { it.size } + markers.values.sumOf { it.size } + stickies.values.sumOf { it.size } + sheets.values.sumOf { it.size }

        val pages: List<Int> get() = (highlights.keys + markers.keys + stickies.keys + sheets.keys).toSortedSet().toList()

        companion object {
            fun collect(library: Library, book: Book, includeSheets: Boolean): Content {
                val c = Content()
                for (h in library.highlights(book.id)) {
                    when (val a = h.anchor) {
                        is HighlightAnchor.PdfText -> if (a.quads.isNotEmpty()) {
                            c.highlights.getOrPut(a.page) { ArrayList() }.add(h); c.json.add(h.json)
                        }
                        is HighlightAnchor.PdfRect -> { c.highlights.getOrPut(a.page) { ArrayList() }.add(h); c.json.add(h.json) }
                        else -> {}
                    }
                }
                for (m in library.markerStrokes(book.id)) {
                    if (m.anchor.objectValue?.get("kind")?.stringValue != "pdf") continue
                    val page = m.anchor.objectValue?.get("page")?.intValue ?: continue
                    c.markers.getOrPut(page) { ArrayList() }.add(m); c.json.add(m.json)
                }
                for (n in library.stickyNotes(book.id)) {
                    if (n.anchor.objectValue?.get("kind")?.stringValue != "pdf") continue
                    val page = n.anchor.objectValue?.get("page")?.intValue ?: continue
                    c.stickies.getOrPut(page) { ArrayList() }.add(n); c.json.add(n.json)
                }
                if (includeSheets) {
                    val store = library.notesStore()
                    val sizes = HashMap<Int, Pair<Double, Double>>()
                    PdfBook.open(library, book.id).use { pdf ->
                        for (s in library.sheets(book.id)) {
                            val ref = s.ref?.objectValue ?: continue
                            if (ref["kind"]?.stringValue != "pdf") continue
                            val page = ref["page"]?.intValue ?: continue
                            if (page < 1 || page > book.pageCount) continue
                            val p = store.page(s.pageId) ?: continue
                            val size = sizes.getOrPut(page) { pdf.pageSize(page) }
                            val (fitted, pageScale) = NotesNotebook.sheetSize(size.first, size.second)
                            val scale = if (p.paper.width == 612.0 && p.paper.height == 792.0) {
                                maxOf(612.0 / size.first, 792.0 / size.second)
                            } else {
                                if (Math.abs(p.paper.width - fitted.width) > 0.5 || Math.abs(p.paper.height - fitted.height) > 0.5) continue
                                pageScale
                            }
                            val els = store.elements(s.pageId).filter { it.content !is ElementContent.Image }
                            if (els.isEmpty()) continue
                            c.sheets.getOrPut(page) { ArrayList() }.add(SheetOnPage(s, scale, els))
                            c.json.add(
                                obj(
                                    "sheet" to JsonValue.Str(s.pageId), "hash" to JsonValue.Str(NotesSheets.contentHash(p.paper, p.background, els)),
                                    "dx" to JsonValue.Num(s.calcoDX), "dy" to JsonValue.Num(s.calcoDY),
                                ),
                            )
                        }
                    }
                }
                return c
            }
        }
    }

    // MARK: PDF values

    private fun rgb(hex: String): DoubleArray {
        val c = RGBAColor.parse(hex) ?: RGBAColor(0, 0, 0)
        return doubleArrayOf(c.r / 255.0, c.g / 255.0, c.b / 255.0, c.a / 255.0)
    }

    private fun colorArray(hex: String): PdfObject {
        val c = rgb(hex)
        return PdfObject.Arr(listOf(PdfObject.number(c[0]), PdfObject.number(c[1]), PdfObject.number(c[2])))
    }

    private fun num(v: Double): String = PdfObjectWriter.number(v)

    /** Text as a PDF string: literal ASCII when printable, else UTF-16BE with a BOM. */
    internal fun text(s: String): PdfObject {
        if (s.codePoints().allMatch { it in 0x20..0x7E }) return PdfObject.Str(s.toByteArray(Charsets.US_ASCII), false)
        return PdfObject.Str(byteArrayOf(0xFE.toByte(), 0xFF.toByte()) + s.toByteArray(Charsets.UTF_16BE), false)
    }

    private fun dateObject(ms: Long): PdfObject = PdfObject.Str(date(ms).toByteArray(Charsets.US_ASCII), false)

    /** Fill operators for an outline mapped through `map`. */
    private fun pathOperators(path: VectorPath, map: (Point) -> Pair<Double, Double>): String {
        val out = StringBuilder()
        var current = Point(0.0, 0.0)
        fun p(q: Point): String { val (x, y) = map(q); return "${num(x)} ${num(y)}" }
        for (c in path.commands) {
            when (c) {
                is PathCommand.Move -> { out.append("${p(c.p)} m\n"); current = c.p }
                is PathCommand.Line -> { out.append("${p(c.p)} l\n"); current = c.p }
                is PathCommand.Quad -> {
                    val k = c.control
                    val a = c.to
                    val c1 = Point(current.x + 2.0 / 3 * (k.x - current.x), current.y + 2.0 / 3 * (k.y - current.y))
                    val c2 = Point(a.x + 2.0 / 3 * (k.x - a.x), a.y + 2.0 / 3 * (k.y - a.y))
                    out.append("${p(c1)} ${p(c2)} ${p(a)} c\n"); current = a
                }
                is PathCommand.Cubic -> { out.append("${p(c.control1)} ${p(c.control2)} ${p(c.to)} c\n"); current = c.to }
                PathCommand.Close -> out.append("h\n")
            }
        }
        out.append(if (path.fillRule == FillRule.EVEN_ODD) "f*\n" else "f\n")
        return out.toString()
    }

    /** One appearance: a form XObject whose `/BBox` is the annotation's `/Rect`, drawn in user space. */
    class Appearance(val bbox: List<Double>, val states: List<Double>, val multiply: Boolean, val content: String)

    private class Drawn(val ops: String, val minX: Double, val minY: Double, val maxX: Double, val maxY: Double)

    /** The draw operators of a stroke (outline from LibretaCore) mapped through `map`, alpha through `/G<i>` of `states`. */
    private fun strokeOperators(points: List<StrokePoint>, style: StrokeStyle, seed: Long, states: MutableList<Double>, map: (Point) -> Pair<Double, Double>): Drawn? {
        val outline = InkGeometry.outline(points, style, seed)
        if (outline.paths.isEmpty()) return null
        val c = outline.paint.color
        val alpha = roundHalfAway(c.a / 255.0 * outline.paint.opacity * 100) / 100
        var i = states.indexOf(alpha).let { if (it < 0) states.size else it }
        if (i == states.size) states.add(alpha)
        if (alpha >= 1) i = -1
        val ops = StringBuilder("q\n")
        if (i >= 0) ops.append("/G$i gs\n")
        ops.append("${num(c.r / 255.0)} ${num(c.g / 255.0)} ${num(c.b / 255.0)} rg\n")
        for (path in outline.paths) ops.append(pathOperators(path, map))
        ops.append("Q\n")
        val b = outline.bounds
        val corners = listOf(map(Point(b.x, b.y)), map(Point(b.x + b.w, b.y)), map(Point(b.x, b.y + b.h)), map(Point(b.x + b.w, b.y + b.h)))
        return Drawn(ops.toString(), corners.minOf { it.first }, corners.minOf { it.second }, corners.maxOf { it.first }, corners.maxOf { it.second })
    }

    // MARK: Annotation dictionaries

    class NewAnnotation(val dict: PdfDictionary, val appearance: Appearance?)

    private fun rectArray(r: List<Double>) = PdfObject.Arr(r.map { PdfObject.number(it) })

    private fun base(subtype: String, rect: List<Double>, id: String, createdAt: Long, updatedAt: Long): PdfDictionary = PdfDictionary(
        "Type" to PdfObject.Name("Annot"), "Subtype" to PdfObject.Name(subtype), "Rect" to rectArray(rect), "F" to PdfObject.Integer(4),
        "NM" to text(id), "T" to text("Lecturas"), "M" to dateObject(updatedAt), "CreationDate" to dateObject(createdAt),
    )

    private fun canvasHeight(n: StickyNote): Double {
        val ys = n.strokes.flatMap { s -> runCatching { StrokeBlob.decode(s.stroke).points }.getOrDefault(emptyList()).map { it.y } }
        return StickyLayout.canvasHeight(ys.maxOrNull())
    }

    internal fun annotations(page: Int, s: PageSpace, content: Content): List<NewAnnotation> {
        val out = ArrayList<NewAnnotation>()
        // Marker strokes (under the rest, as in the reader).
        for (m in content.markers[page] ?: emptyList()) {
            val style = StrokeStyle.fromJson(m.style)
            val points = StrokeBlob.decode(m.stroke).points
            val states = ArrayList<Double>()
            val draw = strokeOperators(points, style, InkGeometry.seed(m.id), states) { s.user(it.x, it.y) } ?: continue
            val rect = listOf(draw.minX, draw.minY, draw.maxX, draw.maxY)
            val d = base("Ink", rect, m.id, m.createdAt, m.updatedAt)
            d["InkList"] = PdfObject.Arr(listOf(PdfObject.Arr(points.flatMap { p -> val (x, y) = s.user(p.x, p.y); listOf(PdfObject.number(x), PdfObject.number(y)) })))
            d["BS"] = PdfObject.Dict(PdfDictionary("W" to PdfObject.number(style.width)))
            d["C"] = colorArray(style.color.take(7))
            d["CA"] = PdfObject.number(MARKER_ALPHA)
            out.add(NewAnnotation(d, Appearance(rect, states, true, draw.ops)))
        }
        for (h in content.highlights[page] ?: emptyList()) {
            val hex = h.color.highlightHex
            when (val a = h.anchor) {
                is HighlightAnchor.PdfText -> {
                    val qp = ArrayList<PdfObject>()
                    val xs = ArrayList<Double>()
                    val ys = ArrayList<Double>()
                    for (q in a.quads) {
                        val p1 = s.user(q[0], q[1]); val p2 = s.user(q[2], q[3]); val p3 = s.user(q[4], q[5]); val p4 = s.user(q[6], q[7])
                        // Ours: LL, LR, UR, UL. Acrobat: UL, UR, LL, LR.
                        for (p in listOf(p4, p3, p1, p2)) { qp += PdfObject.number(p.first); qp += PdfObject.number(p.second); xs += p.first; ys += p.second }
                    }
                    val d = base("Highlight", listOf(xs.min(), ys.min(), xs.max(), ys.max()), h.id, h.createdAt, h.updatedAt)
                    d["QuadPoints"] = PdfObject.Arr(qp)
                    d["C"] = colorArray(hex)
                    d["CA"] = PdfObject.number(HIGHLIGHT_ALPHA)
                    if (h.note.isNotEmpty()) d["Contents"] = text(h.note)
                    out.add(NewAnnotation(d, null))
                }
                is HighlightAnchor.PdfRect -> {
                    val r = a.rect
                    val d = base("Square", s.userRect(r[0], r[1], r[2], r[3]), h.id, h.createdAt, h.updatedAt)
                    d["C"] = colorArray(hex)
                    d["IC"] = colorArray(hex)
                    d["CA"] = PdfObject.number(HIGHLIGHT_ALPHA)
                    d["BS"] = PdfObject.Dict(PdfDictionary("W" to PdfObject.Integer(0)))
                    if (h.note.isNotEmpty()) d["Contents"] = text(h.note)
                    out.add(NewAnnotation(d, null))
                }
                else -> {}
            }
        }
        // Sheets on their page.
        for (sp in content.sheets[page] ?: emptyList()) {
            val f = sp.scale
            val map: (Point) -> Pair<Double, Double> = { s.user(it.x / f + sp.sheet.calcoDX, it.y / f + sp.sheet.calcoDY) }
            val states = ArrayList<Double>()
            val ops = StringBuilder()
            val ink = ArrayList<PdfObject>()
            var minX = Double.POSITIVE_INFINITY
            var minY = Double.POSITIVE_INFINITY
            var maxX = Double.NEGATIVE_INFINITY
            var maxY = Double.NEGATIVE_INFINITY
            for (e in sp.elements) {
                when (val c = e.content) {
                    is ElementContent.Stroke -> {
                        val points = e.strokePoints()
                        val draw = strokeOperators(points, c.style, InkGeometry.grainSeed(e), states, map) ?: continue
                        ops.append(draw.ops)
                        minX = minOf(minX, draw.minX); minY = minOf(minY, draw.minY); maxX = maxOf(maxX, draw.maxX); maxY = maxOf(maxY, draw.maxY)
                        ink.add(PdfObject.Arr(points.flatMap { p -> val (x, y) = map(Point(p.x, p.y)); listOf(PdfObject.number(x), PdfObject.number(y)) }))
                    }
                    is ElementContent.Text -> {
                        val t = c.data
                        val fr = t.frame
                        val rect = s.userRect(fr.x / f + sp.sheet.calcoDX, fr.y / f + sp.sheet.calcoDY, fr.w / f, fr.h / f)
                        val d = base("FreeText", rect, e.id, e.createdAt, e.updatedAt)
                        val col = rgb(t.color)
                        d["Contents"] = text(t.markdown)
                        d["DA"] = text("/Helv ${num(t.size / f)} Tf ${num(col[0])} ${num(col[1])} ${num(col[2])} rg")
                        d["Subj"] = text("Hoja de notas")
                        d["BS"] = PdfObject.Dict(PdfDictionary("W" to PdfObject.Integer(0)))
                        out.add(NewAnnotation(d, null))
                    }
                    is ElementContent.Image -> {}
                }
            }
            if (ink.isNotEmpty()) {
                val rect = listOf(minX, minY, maxX, maxY)
                val d = base("Ink", rect, sp.sheet.pageId, sp.sheet.createdAt, sp.elements.maxOfOrNull { it.updatedAt } ?: sp.sheet.createdAt)
                d["InkList"] = PdfObject.Arr(ink)
                d["Subj"] = text("Hoja de notas")
                d["C"] = colorArray("#1C1C1E")
                out.add(NewAnnotation(d, Appearance(rect, states, false, ops.toString())))
            }
        }
        // Sticky notes (on top).
        val notes = content.stickies[page] ?: emptyList()
        val centers = StickyLayout.iconCenters(notes, s.width, s.height)
        for (n in notes) {
            val c = centers[n.id] ?: continue
            val half = StickyLayout.ICON_SIZE / 2
            val iconRect = s.userRect(c.x - half, c.y - half, StickyLayout.ICON_SIZE, StickyLayout.ICON_SIZE)
            val d = base("Text", iconRect, n.id, n.createdAt, n.updatedAt)
            d["Name"] = PdfObject.Name("Comment")
            d["C"] = colorArray(n.color.stickyIconHex)
            d["Contents"] = text(if (n.text.isEmpty() && n.strokes.isNotEmpty()) "(nota manuscrita)" else n.text)
            d["Open"] = PdfObject.Bool(false)
            out.add(NewAnnotation(d, null))
            if (n.strokes.isEmpty()) continue
            // The ink as a /Stamp: the canvas at half size beside the icon (towards the page's centre), kept on the page.
            val w = StickyLayout.CANVAS_WIDTH * STAMP_SCALE
            val h = canvasHeight(n) * STAMP_SCALE
            var x = if (c.x <= s.width / 2) c.x + half + 4 else c.x - half - 4 - w
            var y = c.y - half
            x = minOf(maxOf(x, 0.0), maxOf(0.0, s.width - w)); y = minOf(maxOf(y, 0.0), maxOf(0.0, s.height - h))
            val map: (Point) -> Pair<Double, Double> = { s.user(x + it.x * STAMP_SCALE, y + it.y * STAMP_SCALE) }
            val states = ArrayList<Double>()
            val ops = StringBuilder()
            for (st in n.strokes) {
                val style = StrokeStyle.fromJson(st.style)
                val pts = StrokeBlob.decode(st.stroke).points
                strokeOperators(pts, style, InkGeometry.seed(st.id), states, map)?.let { ops.append(it.ops) }
            }
            val rect = s.userRect(x, y, w, h)
            val sd = base("Stamp", rect, n.id + "-ink", n.createdAt, n.updatedAt)
            sd["Contents"] = text(if (n.text.isEmpty()) "(nota manuscrita)" else n.text)
            out.add(NewAnnotation(sd, Appearance(rect, states, false, ops.toString())))
        }
        return out
    }

    // MARK: Incremental update (D43)

    private class XEntry(val number: Long, val generation: Long, val offset: Long)

    internal fun incrementalUpdate(original: ByteArray, index: PdfObjectIndex, content: Content): ByteArray {
        val out = ByteArrayOutputStream(original.size + 65536)
        out.write(original)
        if (original.isNotEmpty() && original.last() != 0x0A.toByte() && original.last() != 0x0D.toByte()) out.write(0x0A)
        var next = index.size
        val entries = ArrayList<XEntry>()
        fun emit(number: Long, generation: Long, obj: PdfObject, stream: ByteArray? = null) {
            entries.add(XEntry(number, generation, out.size().toLong()))
            out.write(PdfObjectWriter.indirectObject(number, generation, obj, stream))
        }
        for (page in content.pages) {
            if (page < 1 || page > index.pages.size) continue
            val entry = index.pages[page - 1]
            val space = PageSpace(entry.cropBox, entry.rotate)
            val refs = ArrayList<PdfObject>()
            for (a in annotations(page, space, content)) {
                val number = next; next += 1
                val dict = a.dict
                dict["P"] = PdfObject.Ref(entry.number, entry.generation)
                val ap = a.appearance
                if (ap != null) {
                    val apNumber = next; next += 1
                    dict["AP"] = PdfObject.Dict(PdfDictionary("N" to PdfObject.Ref(apNumber, 0)))
                    emit(number, 0, PdfObject.Dict(dict))
                    val gs = ArrayList<PdfDictionary.Entry>()
                    ap.states.forEachIndexed { i, alpha ->
                        val g = PdfDictionary("Type" to PdfObject.Name("ExtGState"), "ca" to PdfObject.number(alpha), "CA" to PdfObject.number(alpha))
                        if (ap.multiply) g["BM"] = PdfObject.Name("Multiply")
                        gs.add(PdfDictionary.Entry("G$i", PdfObject.Dict(g)))
                    }
                    val form = PdfDictionary("Type" to PdfObject.Name("XObject"), "Subtype" to PdfObject.Name("Form"), "BBox" to rectArray(ap.bbox))
                    if (gs.isNotEmpty()) form["Resources"] = PdfObject.Dict(PdfDictionary("ExtGState" to PdfObject.Dict(PdfDictionary(gs))))
                    emit(apNumber, 0, PdfObject.Dict(form), ap.content.toByteArray(Charsets.UTF_8))
                } else {
                    emit(number, 0, PdfObject.Dict(dict))
                }
                refs.add(PdfObject.Ref(number, 0))
            }
            val pageDict = PdfDictionary(entry.dictionary.entries)
            pageDict["Annots"] = PdfObject.Arr(entry.annots + refs)
            emit(entry.number, entry.generation, PdfObject.Dict(pageDict))
        }
        // Trailer / xref stream dictionary.
        val dropped = setOf("Prev", "XRefStm", "Size", "ID", "Type", "W", "Index", "Length", "Filter", "DecodeParms")
        val trailer = PdfDictionary(index.trailer.entries.filter { it.key !in dropped })
        val md = MessageDigest.getInstance("SHA-256")
        md.update(original)
        md.update(CanonicalJson.bytes(JsonValue.Arr(content.json)))
        val digest = md.digest().copyOf(16)
        val second = PdfObject.Str(digest, true)
        var first: PdfObject = second
        val id = index.trailer["ID"]?.arrayValue
        if (id != null && id.isNotEmpty() && id[0].stringBytes != null) first = id[0]
        trailer["ID"] = PdfObject.Arr(listOf(first, second))
        trailer["Prev"] = PdfObject.Integer(index.startxref)
        if (index.lastSection == PdfObjectIndex.SectionKind.STREAM) {
            val number = next; next += 1
            val offset = out.size().toLong()
            entries.add(XEntry(number, 0, offset))
            entries.sortBy { it.number }
            val rows = ByteArrayOutputStream()
            val indexArray = ArrayList<PdfObject>()
            for (group in groups(entries)) {
                indexArray += PdfObject.Integer(group[0].number); indexArray += PdfObject.Integer(group.size.toLong())
                for (e in group) {
                    rows.write(1)
                    val o = e.offset
                    rows.write(((o shr 24) and 255).toInt()); rows.write(((o shr 16) and 255).toInt()); rows.write(((o shr 8) and 255).toInt()); rows.write((o and 255).toInt())
                    rows.write(((e.generation shr 8) and 255).toInt()); rows.write((e.generation and 255).toInt())
                }
            }
            val dict = PdfDictionary(
                "Type" to PdfObject.Name("XRef"), "Size" to PdfObject.Integer(next),
                "W" to PdfObject.Arr(listOf(PdfObject.Integer(1), PdfObject.Integer(4), PdfObject.Integer(2))), "Index" to PdfObject.Arr(indexArray),
            )
            for (e in trailer.entries) dict[e.key] = e.value
            out.write(PdfObjectWriter.indirectObject(number, 0, PdfObject.Dict(dict), rows.toByteArray()))
            out.write("startxref\n$offset\n%%EOF\n".toByteArray(Charsets.US_ASCII))
        } else {
            entries.sortBy { it.number }
            val offset = out.size().toLong()
            val x = StringBuilder("xref\n")
            for (group in groups(entries)) {
                x.append("${group[0].number} ${group.size}\n")
                for (e in group) x.append(String.format(java.util.Locale.ROOT, "%010d %05d n\r\n", e.offset, e.generation))
            }
            out.write(x.toString().toByteArray(Charsets.US_ASCII))
            val t = PdfDictionary("Size" to PdfObject.Integer(next))
            for (e in trailer.entries) t[e.key] = e.value
            out.write("trailer\n".toByteArray(Charsets.US_ASCII))
            out.write(PdfObjectWriter.serialize(PdfObject.Dict(t)))
            out.write("\nstartxref\n$offset\n%%EOF\n".toByteArray(Charsets.US_ASCII))
        }
        return out.toByteArray()
    }

    private fun groups(entries: List<XEntry>): List<List<XEntry>> {
        val out = ArrayList<MutableList<XEntry>>()
        for (e in entries) {
            val last = out.lastOrNull()?.lastOrNull()
            if (last != null && last.number + 1 == e.number) out.last().add(e) else out.add(mutableListOf(e))
        }
        return out
    }

    // MARK: Redraw fallback

    /**
     * Files A10 does not verify (and encrypted ones): every original page is stacked by LibretaCore's `PdfComposer`
     * under an overlay page that draws the annotations as vectors in the same user space Swift's redraw uses (the
     * displayed page flipped: origin bottom-left, no rotation). Not byte-pinned. An encrypted PDF whose permissions
     * forbid printing is refused, as in Swift (R14).
     */
    internal fun redraw(library: Library, book: Book, content: Content): ByteArray {
        val src = library.location.bookFile(book.fileName)
        if (forbidsPrinting(src)) {
            throw Errors.invalid(NO_PRINTING_MESSAGE, "Exportá el paquete .lecturas o las notas, que no copian las páginas")
        }
        val sizes = PdfBook.open(library, book.id).use { pdf -> (1..maxOf(1, book.pageCount)).map { pdf.pageSize(it) } }
        val overlay = overlayPdf(sizes, content)
        val out = ByteArrayOutputStream()
        PdfComposer.compose(
            listOf(dev.libreta.core.PdfSource.file(src), dev.libreta.core.PdfSource.bytes(overlay)),
            sizes.mapIndexed { i, (w, h) -> PdfComposer.OutputPage(w, h, listOf(PdfComposer.Layer(0, i), PdfComposer.Layer(1, i))) },
            out, book.title, PdfBook.PDF_LIMITS,
        )
        return out.toByteArray()
    }

    /**
     * Whether an encrypted PDF's `/P` permissions leave out printing (bit 3), read from the trailer's `/Encrypt`
     * dictionary (direct, or the newest `n g obj` of its reference). False when there is no encryption or it cannot be read.
     */
    internal fun forbidsPrinting(file: File): Boolean {
        val index = runCatching { PdfObjectIndex.read(dev.libreta.core.PdfSource.file(file)) }.getOrNull() ?: return false
        val enc = index.trailer["Encrypt"] ?: return false
        val dict = enc.dictValue ?: run {
            val (n, g) = enc.refValue ?: return false
            val bytes = runCatching { file.readBytes() }.getOrNull() ?: return false
            val text = String(bytes, Charsets.ISO_8859_1)
            val m = Regex("(?<![0-9])$n\\s+$g\\s+obj").findAll(text).lastOrNull() ?: return false
            runCatching { PdfObjectIndex.parseObject(bytes.copyOfRange(m.range.last + 1, minOf(bytes.size, m.range.last + 1 + 65536))) }.getOrNull()?.dictValue
        } ?: return false
        val p = dict["P"]?.intValue ?: return false
        return (p and 4L) == 0L
    }

    /** A plain PDF with one page per book page whose content draws `content`'s annotations (no annotation objects). */
    internal fun overlayPdf(sizes: List<Pair<Double, Double>>, content: Content): ByteArray {
        val objects = ArrayList<ByteArray>()
        // 1 catalog, 2 pages, then per page: page, content stream.
        val kids = sizes.indices.map { PdfObject.Ref(3L + 2 * it, 0) }
        objects += PdfObjectWriter.indirectObject(1, 0, PdfObject.Dict(PdfDictionary("Type" to PdfObject.Name("Catalog"), "Pages" to PdfObject.Ref(2, 0))))
        objects += PdfObjectWriter.indirectObject(
            2, 0, PdfObject.Dict(PdfDictionary("Type" to PdfObject.Name("Pages"), "Kids" to PdfObject.Arr(kids), "Count" to PdfObject.Integer(sizes.size.toLong()))),
        )
        sizes.forEachIndexed { i, (w, h) ->
            val space = PageSpace(listOf(0.0, 0.0, w, h), 0)
            val states = ArrayList<Pair<Double, Boolean>>()
            fun state(alpha: Double, multiply: Boolean): String {
                var k = states.indexOf(alpha to multiply)
                if (k < 0) { states.add(alpha to multiply); k = states.size - 1 }
                return "/S$k gs\n"
            }
            val ops = StringBuilder()
            for (a in runCatching { annotations(i + 1, space, content) }.getOrDefault(emptyList())) {
                val d = a.dict
                val color = d["C"]?.arrayValue?.mapNotNull { it.doubleValue } ?: listOf(0.0, 0.0, 0.0)
                val fill = "${num(color.getOrElse(0) { 0.0 })} ${num(color.getOrElse(1) { 0.0 })} ${num(color.getOrElse(2) { 0.0 })} rg\n"
                when (d["Subtype"]?.nameValue) {
                    "Highlight" -> {
                        val q = d["QuadPoints"]?.arrayValue?.mapNotNull { it.doubleValue } ?: emptyList()
                        ops.append("q\n").append(state(HIGHLIGHT_ALPHA, true)).append(fill)
                        var k = 0
                        while (k + 8 <= q.size) {
                            ops.append("${num(q[k])} ${num(q[k + 1])} m\n${num(q[k + 2])} ${num(q[k + 3])} l\n")
                            ops.append("${num(q[k + 6])} ${num(q[k + 7])} l\n${num(q[k + 4])} ${num(q[k + 5])} l\nh\nf\n")
                            k += 8
                        }
                        ops.append("Q\n")
                    }
                    "Square", "Text" -> {
                        val r = d["Rect"]?.arrayValue?.mapNotNull { it.doubleValue } ?: continue
                        if (r.size != 4) continue
                        ops.append("q\n")
                        if (d["Subtype"]?.nameValue == "Square") ops.append(state(HIGHLIGHT_ALPHA, true))
                        ops.append(fill).append("${num(r[0])} ${num(r[1])} ${num(r[2] - r[0])} ${num(r[3] - r[1])} re\nf\nQ\n")
                    }
                    else -> {
                        val ap = a.appearance ?: continue
                        // The appearance's `/G<i>` states become this page's.
                        var body = ap.content
                        ap.states.forEachIndexed { k, alpha -> body = body.replace("/G$k gs\n", state(alpha, ap.multiply)) }
                        ops.append("q\n").append(body).append("Q\n")
                    }
                }
            }
            val gs = states.mapIndexed { k, (alpha, multiply) ->
                val g = PdfDictionary("Type" to PdfObject.Name("ExtGState"), "ca" to PdfObject.number(alpha), "CA" to PdfObject.number(alpha))
                if (multiply) g["BM"] = PdfObject.Name("Multiply")
                PdfDictionary.Entry("S$k", PdfObject.Dict(g))
            }
            val pageDict = PdfDictionary(
                "Type" to PdfObject.Name("Page"), "Parent" to PdfObject.Ref(2, 0),
                "MediaBox" to rectArray(listOf(0.0, 0.0, w, h)), "Contents" to PdfObject.Ref(4L + 2 * i, 0),
            )
            if (gs.isNotEmpty()) pageDict["Resources"] = PdfObject.Dict(PdfDictionary("ExtGState" to PdfObject.Dict(PdfDictionary(gs))))
            objects += PdfObjectWriter.indirectObject(3L + 2 * i, 0, PdfObject.Dict(pageDict))
            objects += PdfObjectWriter.indirectObject(4L + 2 * i, 0, PdfObject.Dict(PdfDictionary()), ops.toString().toByteArray(Charsets.UTF_8))
        }
        val out = ByteArrayOutputStream()
        out.write("%PDF-1.7\n".toByteArray(Charsets.US_ASCII))
        val offsets = ArrayList<Long>()
        for (o in objects) { offsets += out.size().toLong(); out.write(o) }
        val at = out.size()
        val x = StringBuilder("xref\n0 ${objects.size + 1}\n0000000000 65535 f\r\n")
        for (o in offsets) x.append(String.format(java.util.Locale.ROOT, "%010d 00000 n\r\n", o))
        x.append("trailer\n<</Size ${objects.size + 1} /Root 1 0 R>>\nstartxref\n$at\n%%EOF\n")
        out.write(x.toString().toByteArray(Charsets.US_ASCII))
        return out.toByteArray()
    }
}
