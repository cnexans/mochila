package dev.libreta.core.conformance

import dev.libreta.core.AffineTransform
import dev.libreta.core.BlendMode
import dev.libreta.core.CoverDesign
import dev.libreta.core.CoverRenderer
import dev.libreta.core.CoverSpec
import dev.libreta.core.DisplayList
import dev.libreta.core.DisplayListJson
import dev.libreta.core.DisplayListTransform
import dev.libreta.core.Element
import dev.libreta.core.ElementContent
import dev.libreta.core.ExtractionLimits
import dev.libreta.core.PdfLinks
import dev.libreta.core.PdfMetadata
import dev.libreta.core.PdfOutline
import dev.libreta.core.PdfPageFacts
import dev.libreta.core.session
import dev.libreta.core.ElementKind
import dev.libreta.core.InkLayer
import dev.libreta.core.InkOutline
import dev.libreta.core.InkTool
import dev.libreta.core.JsonValue
import dev.libreta.core.LibretaException
import dev.libreta.core.MathCache
import dev.libreta.core.MathEngine
import dev.libreta.core.MathError
import dev.libreta.core.MathSvg
import dev.libreta.core.MathTypesetter
import dev.libreta.core.Page
import dev.libreta.core.PdfDocument
import dev.libreta.core.PdfPageLabels
import dev.libreta.core.PageBackground
import dev.libreta.core.PageRenderer
import dev.libreta.core.Paint
import dev.libreta.core.PaperColor
import dev.libreta.core.PaperGeometry
import dev.libreta.core.PaperLayout
import dev.libreta.core.PaperOrientation
import dev.libreta.core.PaperPalette
import dev.libreta.core.PaperSize
import dev.libreta.core.PaperSpec
import dev.libreta.core.PaperTemplate
import dev.libreta.core.PdfBudget
import dev.libreta.core.PdfImporter
import dev.libreta.core.PdfInfo
import dev.libreta.core.PdfTextExtractor
import dev.libreta.core.Point
import dev.libreta.core.RGBAColor
import dev.libreta.core.Rect
import dev.libreta.core.RenderOptions
import dev.libreta.core.Size
import dev.libreta.core.StrokeStyle
import dev.libreta.core.SvgNumbers
import dev.libreta.core.SvgPathParser
import dev.libreta.core.TextData
import dev.libreta.core.VectorPath
import dev.libreta.core.json
import dev.libreta.core.jsonObj
import java.io.File

/**
 * Conformance of the Render / Paper / Covers / Math / PDF parts (Swift `RenderConformance`): `paper.*` (except
 * `paper.normalize` / `paper.change`), `cover.*` (except `cover.normalize`), `render.*`, `math.*`, `pdf.*`.
 * Compared exactly.
 */
object RenderConformance {
    /** Directories of these fixtures. */
    val directories = listOf("paper", "covers", "render", "math", "pdf")

    /**
     * The MathJax engine behind `math.typeset` / `math.items` / `math.refresh`: installed by the test (the JVM tests use
     * the bundle's cached output; the app's instrumented tests the real bundle).
     */
    @Volatile
    var mathEngine: MathEngine? = null

    private var typesetterFor: Pair<MathEngine, MathTypesetter>? = null

    @Synchronized
    fun typesetter(): MathTypesetter {
        val engine = mathEngine ?: throw IllegalStateException("conformance: no MathEngine installed (RenderConformance.mathEngine)")
        typesetterFor?.let { (e, t) -> if (e === engine) return t }
        return MathTypesetter(engine).also { typesetterFor = engine to it }
    }

    fun run(fn: String, input: JsonValue, root: File): JsonValue? = when (fn) {
        // Paper
        "paper.colors" -> {
            val c = PaperPalette.colors(enumValue(input, "color", PaperColor::of))
            jsonObj("paper" to c.paper.hex.json, "lines" to c.lines.hex.json, "margin" to c.margin.hex.json, "defaultInk" to c.defaultInk.hex.json)
        }
        "paper.layout" -> layoutJson(PaperGeometry.layout(PaperSpec.fromJson(input["paper"]), input["visibleRect"]?.let { rect(it) }))
        "paper.items" -> DisplayListJson.items(PaperGeometry.items(PaperSpec.fromJson(input["paper"]), input["visibleRect"]?.let { rect(it) }))
        "paper.itemsHash" -> paperHashes(
            input["templates"]?.arrayValue?.map { PaperTemplate.of(it.stringValue!!)!! } ?: PaperTemplate.firstGeneration,
        )
        // Covers
        "cover.variants" -> JsonValue.Obj(
            CoverDesign.entries.associate { d ->
                d.raw to JsonValue.Arr(CoverRenderer.variants(d).map { jsonObj("color" to it.color.json, "name" to it.name.json) })
            },
        )
        "cover.render" -> {
            // A cover without "color" takes its design's default.
            var c = input["cover"] ?: JsonValue.Null
            val o = c.objectValue
            val d = o?.get("design")?.stringValue?.let { CoverDesign.of(it) }
            if (o != null && o["color"] == null && d != null) {
                c = JsonValue.Obj(o + ("color" to CoverRenderer.defaultColor(d).json))
            }
            val cover = CoverSpec.fromJson(c)
            val list = CoverRenderer.displayList(
                cover, input["title"]?.stringValue ?: "", size(input["size"]), input["imageSize"]?.let { size(it) },
            )
            DisplayListJson.list(list)
        }
        "cover.renderHash" -> coverHashes()
        "cover.size" -> {
            val s = CoverRenderer.coverSize(PaperSpec.fromJson(input["paper"]), input["width"]?.doubleValue ?: 190.0)
            jsonObj("w" to DisplayListJson.num(s.width), "h" to DisplayListJson.num(s.height))
        }
        "cover.aspectFillCrop" -> DisplayListJson.rect(CoverRenderer.aspectFillCrop(size(input["image"]), size(input["target"])))
        // Render
        "render.page" -> DisplayListJson.list(renderPage(input))
        "render.transform" -> {
            val t = transform(input["transform"])
            val list = renderPage(input["page"] ?: JsonValue.Null)
            DisplayListJson.list(DisplayListTransform.apply(t, list, size(input["size"])))
        }
        "render.round2" -> JsonValue.Arr(
            (input["values"]?.arrayValue ?: emptyList()).map { DisplayListJson.round2(it.doubleValue ?: Double.NaN).json },
        )
        // Math
        "math.spans" -> JsonValue.Arr(
            MathTypesetter.spans(input["text"]?.stringValue ?: "").map {
                jsonObj(
                    "tex" to it.tex.json, "display" to it.display.json,
                    "range" to JsonValue.Arr(listOf(it.from.json, it.to.json)),
                )
            },
        )
        "math.notice" -> MathTypesetter.formulaNotice(input["text"]?.stringValue ?: "")?.json ?: JsonValue.Null
        "math.typeset" -> try {
            typesetter().typeset(input["tex"]?.stringValue ?: "", input["display"]?.boolValue ?: false, input["size"]?.doubleValue ?: 14.0).json
        } catch (e: MathError) {
            jsonObj("error" to e.message.json)
        }
        "math.items" -> {
            val m = try {
                typesetter().typeset(input["tex"]?.stringValue ?: "", input["display"]?.boolValue ?: false, input["size"]?.doubleValue ?: 14.0)
            } catch (e: MathError) {
                throw LibretaException.invalid(e.message)
            }
            val o = input["origin"]?.arrayValue ?: emptyList()
            val color = RGBAColor.parse(input["color"]?.stringValue ?: "#000000") ?: RGBAColor.black
            DisplayListJson.items(MathSvg.items(m, Point(o.firstOrNull()?.doubleValue ?: 0.0, o.lastOrNull()?.doubleValue ?: 0.0), color))
        }
        "math.svgItems" -> {
            val m = MathCache(
                "", false, input["svg"]?.stringValue ?: "", input["width"]?.doubleValue ?: 0.0, input["height"]?.doubleValue ?: 0.0,
                input["depth"]?.doubleValue ?: 0.0,
            )
            DisplayListJson.items(MathSvg.items(m, Point(0.0, 0.0), RGBAColor.parse("#112233")!!))
        }
        "math.metrics" -> MathSvg.metrics(input["svg"]?.stringValue ?: "", input["size"]?.doubleValue ?: 14.0)?.let {
            jsonObj("width" to it.width.json, "height" to it.height.json, "depth" to it.depth.json)
        } ?: JsonValue.Null
        "math.path" -> DisplayListJson.pathData(SvgPathParser.parse(input["d"]?.stringValue ?: "")).json
        "math.transform" -> SvgNumbers.transform(input["transform"]?.stringValue ?: "")?.let { t ->
            JsonValue.Arr(listOf(t.a, t.b, t.c, t.d, t.tx, t.ty).map { (DisplayListJson.round2(it * 100) / 100).json })
        } ?: JsonValue.Null
        "math.color" -> MathSvg.color(input["value"]?.stringValue, RGBAColor.parse("#010203")!!).hex.json
        "math.refresh" -> {
            val t = typesetter().refresh(TextData.fromJson(input["text"]))
            JsonValue.Arr(
                t.math.map {
                    jsonObj(
                        "tex" to it.tex.json, "display" to it.display.json, "width" to it.width.json, "height" to it.height.json,
                        "depth" to it.depth.json,
                    )
                },
            )
        }
        // PDF
        "pdf.inspect" -> PdfImporter.inspect(pdfFile(input, root)).json
        "pdf.pageTexts" -> JsonValue.Arr(PdfTextExtractor.pageTexts(pdfFile(input, root)).map { it.json })
        "pdf.mutant" -> {
            // Seeded mutation fuzz (review round 4): the same mutant bytes as the Swift runner (`PdfMutator`).
            val data = PdfMutator.mutate(pdfFile(input, root), (input["seed"]?.doubleValue ?: 0.0).toLong())
            fun part(body: () -> JsonValue): JsonValue = try {
                body()
            } catch (e: LibretaException) {
                "error: ${e.message}".json
            }
            jsonObj(
                "inspect" to part { PdfImporter.inspect(data).json },
                "pageTexts" to part { JsonValue.Arr(PdfTextExtractor.pageTexts(data).map { it.json }) },
            )
        }
        "pdf.usableTitle" -> JsonValue.str(PdfImporter.usableTitle(input["title"]?.stringValue))
        "pdf.notebookTitle" -> {
            val info = PdfInfo(1, PdfImporter.usableTitle(input["title"]?.stringValue), emptyList())
            PdfImporter.notebookTitle(info, input["fileName"]?.stringValue ?: "").json
        }
        "pdf.clean" -> PdfTextExtractor.clean(input["text"]?.stringValue ?: "").json
        // Positioned text, outline and links (A3–A5 of «Core additions for Lecturas»).
        "pdf.positioned" -> {
            val file = PdfImporter.open(pdfFile(input, root))
            PdfTextExtractor.session(file, ExtractionLimits.LECTURAS).positioned(input["page"]?.intValue ?: 0).json
        }
        "pdf.outline" -> JsonValue.Arr(PdfOutline.read(PdfImporter.open(pdfFile(input, root))).map { it.json })
        "pdf.links" -> JsonValue.Arr(PdfLinks.read(PdfImporter.open(pdfFile(input, root)), input["page"]?.intValue ?: 0).map { it.json })
        // Page labels (A6 of «Core additions for Lecturas»).
        // A7, A8, A2 (pdf/metadata.json, facts.json, session.json).
        "pdf.metadata" -> PdfImporter.open(pdfFile(input, root)).use { PdfMetadata.read(it).json }
        "pdf.facts" -> PdfImporter.open(pdfFile(input, root)).use { PdfPageFacts.facts(it, input["page"]?.intValue ?: 0).json }
        "pdf.session" -> PdfImporter.open(pdfFile(input, root)).use { f ->
            val s = PdfTextExtractor.session(f, if (input["limits"]?.stringValue == "lecturas") ExtractionLimits.LECTURAS else ExtractionLimits.LIBRETA)
            jsonObj("pageCount" to s.pageCount.json, "pages" to JsonValue.Arr((0 until s.pageCount).map { s.text(it).json }))
        }
        "pdf.roman" -> PdfPageLabels.roman(input["n"]?.intValue ?: 0).json
        "pdf.letters" -> PdfPageLabels.letters(input["n"]?.intValue ?: 0).json
        "pdf.labels" -> {
            val doc = PdfDocument.open(pdfFile(input, root)) ?: throw LibretaException.invalid("El archivo no es un PDF válido")
            val r = PdfPageLabels.read(doc)
            jsonObj(
                "ranges" to JsonValue.Arr(r.map { it.json }),
                "labels" to JsonValue.Arr((0 until (doc.pageCount() ?: 0)).map { i -> PdfPageLabels.label(r, i)?.json ?: JsonValue.Null }),
            )
        }
        "pdf.glyphText" -> PdfTextExtractor.glyphText(input["name"]?.stringValue ?: "").json
        "pdf.decodeSimple" -> {
            val bytes = bytes(input["bytes"])
            val d = PdfTextExtractor.FontDecoder()
            d.base = PdfTextExtractor.SimpleEncoding.named(input["encoding"]?.stringValue ?: "")
            d.decode(bytes).json
        }
        "pdf.parseCMap" -> {
            val d = PdfTextExtractor.FontDecoder()
            val entries = d.parseCMap(
                input["cmap"]?.stringValue ?: "", input["composite"]?.boolValue ?: false,
                input["maxEntries"]?.intValue ?: PdfBudget.MAX_CMAP_ENTRIES,
            )
            val codes = bytes(input["decode"])
            jsonObj("entries" to entries.json, "codeBytes" to d.codeBytes.json, "cut" to d.cut.json, "text" to d.decode(codes).json)
        }
        "pdf.canRender" -> {
            val index = input["page"]?.intValue
            (index != null && index >= 0 && dev.libreta.core.PdfRenderBudget.canRender(pdfFile(input, root), index)).json
        }
        "pdf.worstCase" -> {
            val filters = (input["filters"]?.arrayValue ?: emptyList()).mapNotNull { it.stringValue }
            JsonValue.long(PdfBudget.worstCase(input["length"]?.longValue, filters))
        }
        // Object index and writer (A10 of «Core additions for Lecturas»).
        else -> ObjectIndexConformance.run(fn, input, root)
    }

    // MARK: Helpers

    private fun bytes(v: JsonValue?): ByteArray =
        (v?.arrayValue ?: emptyList()).mapNotNull { it.longValue }.map { it.toByte() }.toByteArray()

    private fun <T> enumValue(v: JsonValue, key: String, parse: (String) -> T?): T =
        v[key]?.stringValue?.let(parse) ?: throw LibretaException.invalid("conformance: bad $key")

    fun size(v: JsonValue?): Size {
        val w = v?.get("w")?.doubleValue
        val h = v?.get("h")?.doubleValue
        if (w == null || h == null) throw LibretaException.invalid("conformance: bad size")
        return Size(w, h)
    }

    fun rect(v: JsonValue?): Rect {
        val x = v?.get("x")?.doubleValue
        val y = v?.get("y")?.doubleValue
        val w = v?.get("w")?.doubleValue
        val h = v?.get("h")?.doubleValue
        if (x == null || y == null || w == null || h == null) throw LibretaException.invalid("conformance: bad rect")
        return Rect(x, y, w, h)
    }

    fun transform(v: JsonValue?): AffineTransform {
        val n = (v?.arrayValue ?: emptyList()).mapNotNull { it.doubleValue }
        if (n.size != 6) throw LibretaException.invalid("conformance: bad transform")
        return AffineTransform(n[0], n[1], n[2], n[3], n[4], n[5])
    }

    fun layoutJson(l: PaperLayout): JsonValue {
        val r = DisplayListJson::num
        val dots = l.dots.map { JsonValue.Arr(listOf(r(it.center.x), r(it.center.y), r(it.radius))) }
        val shown = dots.take(6) + if (dots.size > 12) dots.takeLast(6) else dots.drop(6)
        return jsonObj(
            "size" to jsonObj("w" to r(l.size.width), "h" to r(l.size.height)),
            "lines" to JsonValue.Arr(
                l.lines.map { JsonValue.Arr(listOf(r(it.from.x), r(it.from.y), r(it.to.x), r(it.to.y), it.role.raw.json)) },
            ),
            "dotCount" to dots.size.json,
            "dots" to JsonValue.Arr(shown),
            "dotsSha256" to DisplayListJson.sha256(JsonValue.Arr(dots)).json,
        )
    }

    /** Every paper combination of the templates (the 10 first ones give 320; no margin line): `"<lines>/<dots>/<sha256 of its items, 16 hex>"`, and the sha256 of all. */
    fun paperHashes(templates: List<PaperTemplate>): JsonValue {
        val combos = linkedMapOf<String, JsonValue>()
        val all = ArrayList<JsonValue>()
        for (t in templates) {
            for (c in PaperColor.entries) {
                for (s in PaperSize.standard) {
                    for (o in PaperOrientation.entries) {
                        val paper = PaperSpec.standard(t, c, s, o)
                        val layout = PaperGeometry.layout(paper)
                        val items = DisplayListJson.items(PaperGeometry.items(paper))
                        combos["${t.raw}/${c.raw}/${s.raw}/${o.raw}"] =
                            "${layout.lines.size}/${layout.dots.size}/${DisplayListJson.sha256(items).take(16)}".json
                        all.add(items)
                    }
                }
            }
        }
        return jsonObj("count" to combos.size.json, "sha256" to DisplayListJson.sha256(JsonValue.Arr(all)).json, "combos" to JsonValue.Obj(combos))
    }

    /** Every vector design × variant, titled «Física II» and not, 190 pt wide on A4: sha256 of each display list and of all. */
    fun coverHashes(): JsonValue {
        val size = CoverRenderer.coverSize(PaperSpec.default, 190.0)
        val combos = linkedMapOf<String, JsonValue>()
        val all = ArrayList<JsonValue>()
        for (d in CoverDesign.vectorDesigns) {
            for (v in CoverRenderer.variants(d)) {
                for (show in listOf(true, false)) {
                    val list = DisplayListJson.list(CoverRenderer.displayList(CoverSpec(d, v.color, show), "Física II", size))
                    combos["${d.raw}/${v.color}/${if (show) "title" else "plain"}"] = DisplayListJson.sha256(list).take(16).json
                    all.add(list)
                }
            }
        }
        return jsonObj("count" to combos.size.json, "sha256" to DisplayListJson.sha256(JsonValue.Arr(all)).json, "combos" to JsonValue.Obj(combos))
    }

    /**
     * `render.page`: `{page: {paper, background}, elements: [{id, kind, data, points?}], options?}`. Stroke outlines are
     * replaced by markers (a rectangle over the element's bounds in the style's color; highlighters in their layer).
     */
    fun renderPage(input: JsonValue): DisplayList {
        val paper = PaperSpec.fromJson(input["page"]?.get("paper"))
        val background = PageBackground.fromJson(input["page"]?.get("background"))
        val page = Page(
            id = "pgconformance222", notebookId = "nbconformance222", sortKey = "a0", paper = paper, background = background,
            createdAt = 0, updatedAt = 0,
        )
        val elements = (input["elements"]?.arrayValue ?: emptyList()).mapIndexed { i, e ->
            val kind = ElementKind.of(e["kind"]?.stringValue ?: "") ?: ElementKind.TEXT
            val content = if (kind == ElementKind.STROKE) {
                ElementContent.stroke(StrokeStyle.fromJson(e["data"]), StoragePure.points(e["points"]))
            } else {
                ElementContent.of(kind, e["data"], null)
            }
            Element(e["id"]?.stringValue ?: "el$i", page.id, "a$i", content, content.bounds(), 0, 0)
        }
        val o = input["options"]
        val options = RenderOptions(
            includePaper = o?.get("includePaper")?.boolValue ?: true,
            includeBackground = o?.get("includeBackground")?.boolValue ?: true,
            excludedElementIds = (o?.get("exclude")?.arrayValue ?: emptyList()).mapNotNull { it.stringValue }.toSet(),
            visibleRect = o?.get("visibleRect")?.let { rect(it) },
        )
        return PageRenderer.displayList(page, elements, options) { e ->
            val c = e.content as? ElementContent.Stroke ?: return@displayList null
            val b = e.bounds
            InkOutline(
                listOf(VectorPath.polygon(listOf(Point(b.minX, b.minY), Point(b.maxX, b.minY), Point(b.maxX, b.maxY), Point(b.minX, b.maxY)))),
                Paint(c.style.rgba, blend = if (c.style.tool == InkTool.HIGHLIGHTER) BlendMode.MULTIPLY else BlendMode.NORMAL),
                if (c.style.tool == InkTool.HIGHLIGHTER) InkLayer.HIGHLIGHTER else InkLayer.INK,
                b,
            )
        }
    }

    fun pdfFile(input: JsonValue, root: File): ByteArray = File(root, input["file"]?.stringValue ?: "").readBytes()
}

/**
 * Deterministic PDF mutations for `pdf.mutant` (the Swift runner's `PDFMutator`): SplitMix64 from the seed; 1–3 edits,
 * each one of: a byte replaced (by a digit or delimiter half the time, else any byte), a span of 1–16 bytes deleted, a
 * span of 1–40 bytes copied elsewhere, the file cut 1–300 bytes before its end.
 */
object PdfMutator {
    private class Rng(var state: Long) {
        fun next(): Long {
            state += -0x61c8864680b583ebL // 0x9E3779B97F4A7C15
            var z = state
            z = (z xor (z ushr 30)) * -0x40a7b892e31b1a47L // 0xBF58476D1CE4E5B9
            z = (z xor (z ushr 27)) * -0x6b2fb644ecceee15L // 0x94D049BB133111EB
            return z xor (z ushr 31)
        }
        fun below(n: Int): Int = java.lang.Long.remainderUnsigned(next(), maxOf(n, 1).toLong()).toInt()
    }

    private val syntax = "0123456789 /<>[]()R\n".toByteArray(Charsets.ISO_8859_1)

    fun mutate(data: ByteArray, seed: Long): ByteArray {
        val b = ArrayList<Byte>(data.size + 64).apply { data.forEach { add(it) } }
        val rng = Rng(seed)
        val edits = 1 + rng.below(3)
        repeat(edits) {
            if (b.size <= 2) return@repeat
            when (rng.below(4)) {
                0 -> {
                    val at = rng.below(b.size)
                    b[at] = if (rng.below(2) == 0) syntax[rng.below(syntax.size)] else rng.below(256).toByte()
                }
                1 -> {
                    val at = rng.below(b.size)
                    val n = minOf(1 + rng.below(16), b.size - at)
                    b.subList(at, at + n).clear()
                }
                2 -> {
                    val from = rng.below(b.size)
                    val n = minOf(1 + rng.below(40), b.size - from)
                    val to = rng.below(b.size)
                    b.addAll(to, ArrayList(b.subList(from, from + n)))
                }
                else -> {
                    val cut = 1 + rng.below(minOf(300, b.size - 1))
                    b.subList(b.size - cut, b.size).clear()
                }
            }
        }
        return b.toByteArray()
    }
}
