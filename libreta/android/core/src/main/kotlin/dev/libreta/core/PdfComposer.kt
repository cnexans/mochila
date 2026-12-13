package dev.libreta.core

import java.io.ByteArrayOutputStream
import java.io.OutputStream
import java.math.BigDecimal
import java.math.RoundingMode
import java.util.zip.Deflater

/**
 * Builds a PDF whose pages stack pages of other PDFs (Android PDF export, docs/SPEC.md "PDF"): the original page of a
 * PDF background is embedded as vector content (its text stays selectable, nothing is rasterized) between the paper
 * and the ink, which the platform drew into separate PDFs. Apple draws the original page with CoreGraphics instead,
 * so this is Kotlin-only and pinned by `PdfComposerTest`, not by the shared corpus.
 *
 * Every layer becomes a Form XObject: the source page's content streams (decoded and joined, Flate-compressed again)
 * with its resources, clipped to its crop box and placed with its `/Rotate` applied, stretched over the output page
 * as the page renderer stretches backgrounds. Objects reached from the resources are copied once per source document
 * (renumbered); page objects they may point to are not followed. Sources are read with the core's hardened reader
 * (decryption, object streams, budgets) and the output is a classic cross-reference PDF 1.7.
 */
object PdfComposer {
    /**
     * Page `pageIndex` of `sources[source]` drawn over the whole output page, or (Lecturas, additive) inside `frame`
     * = `[x, y, width, height]` in PDF space (points, y up) when given.
     */
    data class Layer(val source: Int, val pageIndex: Int, val frame: List<Double>? = null)

    /** An output page of `width` × `height` points; layers are drawn in order (the first at the bottom). */
    data class OutputPage(val width: Double, val height: Double, val layers: List<Layer>)

    /** At most this many objects copied from all sources together (a hostile resource graph is refused). */
    const val MAX_COPIED_OBJECTS = 500_000

    /**
     * Writes the composed PDF to `out`. Throws `invalid` when a source cannot be opened or a page is missing, and when
     * the sources' resources exceed [MAX_COPIED_OBJECTS]. `checkCancelled` runs between pages.
     */
    fun compose(
        sources: List<ByteArray>, pages: List<OutputPage>, out: OutputStream, title: String? = null,
        checkCancelled: () -> Unit = {},
    ) = composeFiles(sources.map { PdfImporter.open(it) }, pages, out, title, checkCancelled)

    /**
     * [compose] over [PdfSource]s (A9): a file source is read at random, so a source larger than the heap can be
     * composed. Sources are opened with `limits` (Lecturas passes its 2 GiB / 10 000 pages).
     */
    @JvmName("composeSources")
    fun compose(
        sources: List<PdfSource>, pages: List<OutputPage>, out: OutputStream, title: String? = null,
        limits: PdfLimits = PdfLimits.LIBRETA, checkCancelled: () -> Unit = {},
    ) = composeFiles(sources.map { PdfImporter.open(it, limits) }, pages, out, title, checkCancelled)

    private fun composeFiles(
        files: List<PdfFile>, pages: List<OutputPage>, out: OutputStream, title: String?, checkCancelled: () -> Unit,
    ) {
        val w = Writer(out)
        val catalog = w.reserve()
        val pagesRoot = w.reserve()
        val copiers = files.map { Copier(it.doc, w) }
        val forms = HashMap<Layer, FormRef>()
        val pageRefs = ArrayList<Int>()
        for (page in pages) {
            checkCancelled()
            val xobjects = LinkedHashMap<String, PdfObj>()
            val content = StringBuilder()
            page.layers.forEachIndexed { i, layer ->
                val form = forms.getOrPut(Layer(layer.source, layer.pageIndex)) {
                    val file = files.getOrNull(layer.source) ?: invalid("Falta un PDF de origen")
                    val src = file.pages.getOrNull(layer.pageIndex) ?: invalid("Falta la página ${layer.pageIndex + 1} del PDF")
                    formOf(file.doc, src, copiers[layer.source], w)
                }
                val name = "L$i"
                xobjects[name] = PdfObj.Ref(form.num, 0)
                val f = layer.frame
                val m = if (f != null && f.size == 4) {
                    form.placement(f[2], f[3]).also { it[4] += f[0]; it[5] += f[1] }
                } else {
                    form.placement(page.width, page.height)
                }
                content.append("q ").append(m.joinToString(" ") { number(it) }).append(" cm /").append(name).append(" Do Q\n")
            }
            copiers.forEach { it.flush() }
            val contentNum = w.reserve()
            w.writeStream(contentNum, mapOf(), deflate(content.toString().toByteArray(Charsets.ISO_8859_1)), compressed = true)
            val pageNum = w.reserve()
            w.writeObject(pageNum, dict(
                "Type" to PdfObj.Name("Page"),
                "Parent" to PdfObj.Ref(pagesRoot, 0),
                "MediaBox" to PdfObj.Arr(listOf(num(0.0), num(0.0), num(page.width), num(page.height))),
                "Resources" to dict("XObject" to PdfObj.Dict(xobjects)),
                "Contents" to PdfObj.Ref(contentNum, 0),
            ))
            pageRefs += pageNum
        }
        w.writeObject(pagesRoot, dict(
            "Type" to PdfObj.Name("Pages"),
            "Kids" to PdfObj.Arr(pageRefs.map { PdfObj.Ref(it, 0) }),
            "Count" to num(pageRefs.size.toDouble()),
        ))
        w.writeObject(catalog, dict("Type" to PdfObj.Name("Catalog"), "Pages" to PdfObj.Ref(pagesRoot, 0)))
        val info = w.reserve()
        val infoMap = mutableListOf<Pair<String, PdfObj>>("Producer" to PdfObj.Str("Libreta".toByteArray(Charsets.ISO_8859_1)))
        if (!title.isNullOrEmpty()) infoMap += "Title" to PdfObj.Str(byteArrayOf(0xFE.toByte(), 0xFF.toByte()) + title.toByteArray(Charsets.UTF_16BE))
        w.writeObject(info, dict(*infoMap.toTypedArray()))
        w.finish(catalog, info)
    }

    // MARK: Forms

    private class FormRef(val num: Int, val box: DoubleArray, val rotation: Int) {
        /** `cm` mapping the form (its crop box, rotated as displayed) onto [0, w] × [0, h] (PDF space, y up). */
        fun placement(w: Double, h: Double): DoubleArray {
            val x0 = box[0]
            val y0 = box[1]
            val cw = box[2] - box[0]
            val ch = box[3] - box[1]
            val sideways = rotation == 90 || rotation == 270
            val sx = w / (if (sideways) ch else cw)
            val sy = h / (if (sideways) cw else ch)
            return when (rotation) {
                90 -> doubleArrayOf(0.0, -sy, sx, 0.0, -sx * y0, sy * (cw + x0))
                180 -> doubleArrayOf(-sx, 0.0, 0.0, -sy, sx * (cw + x0), sy * (ch + y0))
                270 -> doubleArrayOf(0.0, sy, -sx, 0.0, sx * (ch + y0), -sy * x0)
                else -> doubleArrayOf(sx, 0.0, 0.0, sy, -sx * x0, -sy * y0)
            }
        }
    }

    private fun formOf(doc: PdfDocument, page: PdfObj.Dict, copier: Copier, w: Writer): FormRef {
        val box = PdfImporter.cropBox(doc, page)
        val rotate = (doc.inherited(page, "Rotate") as? PdfObj.Num)?.value ?: 0.0
        var rotation = if (rotate.isFinite()) ((rotate.toLong() % 360 + 360) % 360).toInt() else 0
        if (rotation % 90 != 0) rotation = 0
        val content = ByteArrayOutputStream()
        fun take(s: PdfObj.Stream) {
            val bytes = doc.streamBytes(s) ?: return
            content.write(bytes)
            content.write(10)
        }
        when (val c = doc.resolve(page["Contents"])) {
            is PdfObj.Stream -> take(c)
            is PdfObj.Arr -> {
                // Every part must be a stream, or the page has no content (CoreGraphics, as the text extractor).
                val parts = c.items.map { doc.resolve(it) as? PdfObj.Stream }
                if (parts.all { it != null }) parts.forEach { take(it!!) }
            }
            else -> {}
        }
        val entries = mutableListOf<Pair<String, PdfObj>>(
            "Type" to PdfObj.Name("XObject"),
            "Subtype" to PdfObj.Name("Form"),
            "FormType" to num(1.0),
            "BBox" to PdfObj.Arr(box.map { num(it) }),
        )
        doc.inherited(page, "Resources")?.let { entries += "Resources" to copier.copy(it) }
        page["Group"]?.let { entries += "Group" to copier.copy(it) }
        val n = w.reserve()
        w.writeStream(n, entries.toMap(), deflate(content.toByteArray()), compressed = true)
        return FormRef(n, box, rotation)
    }

    /** Copies objects of one source document into the output, each once, renumbered. */
    private class Copier(private val doc: PdfDocument, private val w: Writer) {
        private val map = HashMap<Int, Int>()
        private val pending = ArrayDeque<Pair<Int, Int>>()

        fun copy(o: PdfObj): PdfObj = when (o) {
            is PdfObj.Ref -> {
                val n = map.getOrPut(o.num) {
                    if (w.copied++ >= MAX_COPIED_OBJECTS) invalid("El PDF tiene demasiados objetos para exportarlo")
                    w.reserve().also { pending.addLast(o.num to it) }
                }
                PdfObj.Ref(n, 0)
            }
            is PdfObj.Arr -> PdfObj.Arr(o.items.map { copy(it) })
            is PdfObj.Dict -> {
                // A page (an annotation's /P, a structure element's /Pg) would pull in the whole document.
                if ((o.map["Type"] as? PdfObj.Name)?.name == "Page") PdfObj.Null
                else PdfObj.Dict(o.map.filterKeys { it != "Parent" }.mapValues { copy(it.value) })
            }
            // The length is written anew (it may be an indirect object).
            is PdfObj.Stream -> PdfObj.Stream(copy(PdfObj.Dict(o.dict.map - "Length")) as? PdfObj.Dict ?: PdfObj.Dict(emptyMap())) { o.raw }
            else -> o
        }

        /** Writes every object reached so far (and what they reach). */
        fun flush() {
            while (pending.isNotEmpty()) {
                val (src, dst) = pending.removeFirst()
                val obj = runCatching { doc.obj(src) }.getOrNull() ?: PdfObj.Null
                when (val c = copy(obj)) {
                    is PdfObj.Stream -> w.writeStream(dst, c.dict.map, c.raw, compressed = false)
                    else -> w.writeObject(dst, c)
                }
            }
        }
    }

    // MARK: Writing

    private class Writer(private val sink: OutputStream) {
        private var offset = 0L
        private val offsets = ArrayList<Long>()
        var copied = 0

        init {
            write("%PDF-1.7\n")
            write(byteArrayOf('%'.code.toByte(), 0xE2.toByte(), 0xE3.toByte(), 0xCF.toByte(), 0xD3.toByte(), '\n'.code.toByte()))
        }

        fun write(s: String) = write(s.toByteArray(Charsets.ISO_8859_1))

        fun write(b: ByteArray) {
            sink.write(b)
            offset += b.size
        }

        fun reserve(): Int {
            offsets += -1L
            return offsets.size
        }

        fun writeObject(n: Int, o: PdfObj) {
            offsets[n - 1] = offset
            val buf = ByteArrayOutputStream()
            buf.write("$n 0 obj\n".toByteArray(Charsets.ISO_8859_1))
            serialize(o, buf)
            buf.write("\nendobj\n".toByteArray(Charsets.ISO_8859_1))
            write(buf.toByteArray())
        }

        /** A stream: `dict` without its old length (and without filters when the bytes were re-encoded here). */
        fun writeStream(n: Int, dict: Map<String, PdfObj>, data: ByteArray, compressed: Boolean) {
            offsets[n - 1] = offset
            val d = LinkedHashMap<String, PdfObj>()
            for ((k, v) in dict) if (k != "Length" && (!compressed || (k != "Filter" && k != "DecodeParms"))) d[k] = v
            if (compressed) d["Filter"] = PdfObj.Name("FlateDecode")
            d["Length"] = num(data.size.toDouble())
            val buf = ByteArrayOutputStream()
            buf.write("$n 0 obj\n".toByteArray(Charsets.ISO_8859_1))
            serialize(PdfObj.Dict(d), buf)
            buf.write("\nstream\n".toByteArray(Charsets.ISO_8859_1))
            write(buf.toByteArray())
            write(data)
            write("\nendstream\nendobj\n")
        }

        fun finish(root: Int, info: Int) {
            val xref = offset
            val sb = StringBuilder()
            sb.append("xref\n0 ").append(offsets.size + 1).append('\n')
            sb.append("0000000000 65535 f \n")
            for (o in offsets) {
                // A reserved number never written (cannot happen: every reserve is written) stays free.
                if (o < 0) sb.append("0000000000 65535 f \n") else sb.append(String.format(java.util.Locale.ROOT, "%010d 00000 n \n", o))
            }
            sb.append("trailer\n<< /Size ").append(offsets.size + 1).append(" /Root ").append(root).append(" 0 R /Info ")
                .append(info).append(" 0 R >>\nstartxref\n").append(xref).append("\n%%EOF\n")
            write(sb.toString())
            sink.flush()
        }
    }

    private fun dict(vararg entries: Pair<String, PdfObj>) = PdfObj.Dict(linkedMapOf(*entries))

    private fun num(v: Double) = PdfObj.Num(v, real = v != Math.floor(v))

    private fun number(v: Double): String {
        if (!v.isFinite()) return "0"
        if (v == Math.floor(v) && Math.abs(v) < 1e15) return v.toLong().toString()
        return BigDecimal(v).setScale(6, RoundingMode.HALF_UP).stripTrailingZeros().toPlainString()
    }

    private fun deflate(b: ByteArray): ByteArray {
        val d = Deflater(6)
        d.setInput(b)
        d.finish()
        val out = ByteArrayOutputStream(b.size / 3 + 64)
        val buf = ByteArray(64 * 1024)
        while (!d.finished()) out.write(buf, 0, d.deflate(buf))
        d.end()
        return out.toByteArray()
    }

    private const val HEX = "0123456789ABCDEF"

    private fun serialize(o: PdfObj, out: ByteArrayOutputStream) {
        fun w(s: String) = out.write(s.toByteArray(Charsets.ISO_8859_1))
        when (o) {
            PdfObj.Null -> w("null")
            is PdfObj.Bool -> w(if (o.value) "true" else "false")
            is PdfObj.Num -> w(if (o.real) number(o.value) else number(Math.rint(o.value)))
            is PdfObj.Str -> {
                out.write('<'.code)
                for (b in o.bytes) {
                    val v = b.toInt() and 0xFF
                    out.write(HEX[v shr 4].code)
                    out.write(HEX[v and 15].code)
                }
                out.write('>'.code)
            }
            is PdfObj.Name -> {
                out.write('/'.code)
                val bytes = if (o.name.all { it.code < 256 }) o.name.toByteArray(Charsets.ISO_8859_1) else o.name.toByteArray(Charsets.UTF_8)
                for (b in bytes) {
                    val v = b.toInt() and 0xFF
                    val regular = v in 0x21..0x7E && "()<>[]{}/%#".indexOf(v.toChar()) < 0
                    if (regular) out.write(v) else { out.write('#'.code); out.write(HEX[v shr 4].code); out.write(HEX[v and 15].code) }
                }
            }
            is PdfObj.Arr -> {
                out.write('['.code)
                o.items.forEachIndexed { i, x -> if (i > 0) out.write(' '.code); serialize(x, out) }
                out.write(']'.code)
            }
            is PdfObj.Dict -> {
                w("<<")
                for ((k, v) in o.map) {
                    serialize(PdfObj.Name(k), out)
                    out.write(' '.code)
                    serialize(v, out)
                    out.write(' '.code)
                }
                w(">>")
            }
            is PdfObj.Ref -> w("${o.num} 0 R")
            // Streams are only written at the top of an object (writeStream); a stream nested in a value cannot occur.
            is PdfObj.Stream -> serialize(o.dict, out)
            is PdfObj.Op -> w(o.name)
        }
    }
}
