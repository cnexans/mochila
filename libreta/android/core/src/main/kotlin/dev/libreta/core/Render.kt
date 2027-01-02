package dev.libreta.core

import java.security.MessageDigest
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.sqrt

// Display lists (docs/SPEC.md "Rendering"): port of LibretaCore's DisplayList / DisplayListJSON /
// DisplayListTransform / PageRenderer / PaperGeometry. The core decides geometry, colors and order; the platform
// (Android Canvas in the app) only rasterizes.

data class TextBoxItem(val elementId: String, val data: TextData)

sealed class DisplayItem {
    data class Fill(val path: VectorPath, val paint: Paint) : DisplayItem()
    data class Stroke(val path: VectorPath, val style: LineStyle) : DisplayItem()
    data class PdfPage(val assetId: String, val pageIndex: Int, val rect: Rect) : DisplayItem()
    data class Image(val assetId: String, val frame: Rect, val rotation: Double, val crop: Rect?) : DisplayItem()
    data class Text(val item: TextBoxItem) : DisplayItem()
    data class Label(val text: String, val frame: Rect, val size: Double, val color: RGBAColor, val weight: Int) : DisplayItem()
    data class Clipped(val path: VectorPath, val items: List<DisplayItem>) : DisplayItem()
}

enum class DisplayLayer(val raw: String) { PAPER("paper"), BACKGROUND("background"), HIGHLIGHTER("highlighter"), CONTENT("content") }

data class DisplayList(val size: Size, val background: RGBAColor, val layers: Map<DisplayLayer, List<DisplayItem>> = emptyMap()) {
    val items: List<DisplayItem> get() = DisplayLayer.entries.flatMap { layers[it] ?: emptyList() }
}

object DisplayListJson {
    /** `v` rounded to 0.01, half away from zero (one IEEE multiplication, then division); −0 → 0; non-finite → 0. */
    fun round2(v: Double): Double {
        if (!v.isFinite()) return 0.0
        val r = roundHalfAway(v * 100) / 100
        return if (r == 0.0) 0.0 else r
    }

    /** Swift `rounded(.toNearestOrAwayFromZero)` (exact: no `x + 0.5` rounding error). */
    fun roundHalfAway(x: Double): Double {
        if (!x.isFinite()) return x
        val a = Math.abs(x)
        val f = floor(a)
        val r = if (a - f >= 0.5) f + 1 else f
        return if (x < 0) -r else r
    }

    fun num(v: Double): JsonValue = round2(v).json

    fun rect(r: Rect): JsonValue = jsonObj("x" to num(r.x), "y" to num(r.y), "w" to num(r.w), "h" to num(r.h))

    fun pathData(path: VectorPath): String {
        val s = StringBuilder(path.commands.size * 16)
        fun n(v: Double) = CanonicalJson.number(round2(v))
        fun p(pt: Point) = n(pt.x) + " " + n(pt.y)
        for (c in path.commands) {
            when (c) {
                is PathCommand.Move -> s.append("M").append(p(c.p))
                is PathCommand.Line -> s.append("L").append(p(c.p))
                is PathCommand.Quad -> s.append("Q").append(p(c.control)).append(" ").append(p(c.to))
                is PathCommand.Cubic -> s.append("C").append(p(c.control1)).append(" ").append(p(c.control2)).append(" ").append(p(c.to))
                PathCommand.Close -> s.append("Z")
            }
        }
        return s.toString()
    }

    fun item(item: DisplayItem): JsonValue = when (item) {
        is DisplayItem.Fill -> {
            val o = linkedMapOf(
                "d" to pathData(item.path).json, "rule" to item.path.fillRule.raw.json, "color" to item.paint.color.hex.json,
                "opacity" to num(item.paint.opacity), "blend" to item.paint.blend.raw.json,
            )
            item.paint.grain?.let { g ->
                o["grain"] = jsonObj("seed" to java.lang.Long.toUnsignedString(g.seed).json, "scale" to num(g.scale), "strength" to num(g.strength))
            }
            jsonObj("fill" to JsonValue.Obj(o))
        }
        is DisplayItem.Stroke -> jsonObj(
            "stroke" to jsonObj(
                "d" to pathData(item.path).json, "color" to item.style.color.hex.json, "width" to num(item.style.width),
                "dash" to JsonValue.Arr(item.style.dash.map { num(it) }),
            ),
        )
        is DisplayItem.PdfPage -> jsonObj(
            "pdfPage" to jsonObj("assetId" to item.assetId.json, "pageIndex" to item.pageIndex.json, "rect" to rect(item.rect)),
        )
        is DisplayItem.Image -> {
            val o = linkedMapOf("assetId" to item.assetId.json, "frame" to rect(item.frame), "rotation" to num(item.rotation))
            item.crop?.let { o["crop"] = rect(it) }
            jsonObj("image" to JsonValue.Obj(o))
        }
        is DisplayItem.Text -> jsonObj("text" to jsonObj("elementId" to item.item.elementId.json, "data" to item.item.data.json))
        is DisplayItem.Label -> jsonObj(
            "label" to jsonObj(
                "text" to item.text.json, "frame" to rect(item.frame), "size" to num(item.size), "color" to item.color.hex.json,
                "weight" to item.weight.json,
            ),
        )
        is DisplayItem.Clipped -> jsonObj(
            "clip" to jsonObj(
                "d" to pathData(item.path).json, "rule" to item.path.fillRule.raw.json, "items" to JsonValue.Arr(item.items.map { item(it) }),
            ),
        )
    }

    fun items(items: List<DisplayItem>): JsonValue = JsonValue.Arr(items.map { item(it) })

    fun list(list: DisplayList): JsonValue = jsonObj(
        "size" to jsonObj("w" to num(list.size.width), "h" to num(list.size.height)),
        "background" to list.background.hex.json,
        "layers" to JsonValue.Obj(DisplayLayer.entries.associate { it.raw to items(list.layers[it] ?: emptyList()) }),
    )

    fun sha256(value: JsonValue): String {
        val d = MessageDigest.getInstance("SHA-256").digest(CanonicalJson.bytes(value))
        val sb = StringBuilder(64)
        for (x in d) sb.append("%02x".format(x.toInt() and 0xFF))
        return sb.toString()
    }
}

object DisplayListTransform {
    fun apply(t: AffineTransform, item: DisplayItem): DisplayItem {
        val s = t.scaleFactor
        return when (item) {
            is DisplayItem.Fill -> DisplayItem.Fill(path(item.path, t), item.paint)
            is DisplayItem.Stroke -> DisplayItem.Stroke(
                path(item.path, t), item.style.copy(width = item.style.width * s, dash = item.style.dash.map { it * s }),
            )
            is DisplayItem.PdfPage -> DisplayItem.PdfPage(item.assetId, item.pageIndex, rect(item.rect, t))
            is DisplayItem.Image -> DisplayItem.Image(item.assetId, rect(item.frame, t), item.rotation, item.crop)
            is DisplayItem.Text -> {
                var d = item.item.data
                d = d.copy(frame = rect(d.frame, t), size = d.size * s)
                d = d.copy(math = d.math.mapNotNull { MathSvg.rescaled(it, d.size) })
                DisplayItem.Text(TextBoxItem(item.item.elementId, d))
            }
            is DisplayItem.Label -> DisplayItem.Label(item.text, rect(item.frame, t), item.size * s, item.color, item.weight)
            is DisplayItem.Clipped -> DisplayItem.Clipped(path(item.path, t), item.items.map { apply(t, it) })
        }
    }

    fun apply(t: AffineTransform, list: DisplayList, size: Size): DisplayList =
        DisplayList(size, list.background, list.layers.mapValues { (_, items) -> items.map { apply(t, it) } })

    fun path(p: VectorPath, t: AffineTransform): VectorPath = MathSvg.transformed(p, t)

    fun rect(r: Rect, t: AffineTransform): Rect = Rect.bounding(
        listOf(t.apply(Point(r.minX, r.minY)), t.apply(Point(r.maxX, r.minY)), t.apply(Point(r.maxX, r.maxY)), t.apply(Point(r.minX, r.maxY))),
    )!!
}

data class RenderOptions(
    val includePaper: Boolean = true,
    val includeBackground: Boolean = true,
    val excludedElementIds: Set<String> = emptySet(),
    val visibleRect: Rect? = null,
) {
    companion object {
        val default = RenderOptions()
    }
}

object PageRenderer {
    fun displayList(page: Page, elements: List<Element>, options: RenderOptions = RenderOptions.default): DisplayList =
        displayList(page, elements, options) { runCatching { InkGeometry.outline(it) }.getOrNull() }

    fun displayList(page: Page, elements: List<Element>, options: RenderOptions, outline: (Element) -> InkOutline?): DisplayList {
        val colors = PaperPalette.colors(page.paper.color)
        val size = page.paper.pageSize
        val layers = LinkedHashMap<DisplayLayer, List<DisplayItem>>()
        if (options.includePaper) layers[DisplayLayer.PAPER] = PaperGeometry.items(page.paper, options.visibleRect)
        if (options.includeBackground) {
            val r = Rect(0.0, 0.0, size.width, size.height)
            when (val bg = page.background) {
                PageBackground.None -> {}
                is PageBackground.Pdf -> layers[DisplayLayer.BACKGROUND] = listOf(DisplayItem.PdfPage(bg.assetId, bg.pageIndex, r))
                is PageBackground.Image -> layers[DisplayLayer.BACKGROUND] = listOf(DisplayItem.Image(bg.assetId, r, 0.0, null))
            }
        }
        val highlighter = ArrayList<DisplayItem>()
        val content = ArrayList<DisplayItem>()
        val blend = highlighterBlend(page)
        for (e in elements) {
            if (e.id in options.excludedElementIds) continue
            val v = options.visibleRect
            if (v != null && !e.bounds.intersects(v)) continue
            val (items, hl) = items(e, outline)
            val onPaper = items.map { onPage(it, page.paper.color, if (hl) blend else null) }
            if (hl) highlighter += onPaper else content += onPaper
        }
        if (highlighter.isNotEmpty()) layers[DisplayLayer.HIGHLIGHTER] = highlighter
        if (content.isNotEmpty()) layers[DisplayLayer.CONTENT] = content
        return DisplayList(size, colors.paper, layers)
    }

    /** LibretaCore `highlighterBlend`: multiply, but normal on dark paper («Negra») without a background (review round 3). */
    fun highlighterBlend(page: Page): BlendMode =
        if (page.background == PageBackground.None && PaperPalette.isDark(page.paper.color)) BlendMode.NORMAL else BlendMode.MULTIPLY

    /** LibretaCore `onPage`: «automatic» ink and text colors resolved for [paper]; highlighter fills given [highlighterBlend]. */
    fun onPage(item: DisplayItem, paper: PaperColor, highlighterBlend: BlendMode? = null): DisplayItem = when (item) {
        is DisplayItem.Fill -> DisplayItem.Fill(
            item.path,
            item.paint.copy(color = PaperPalette.resolved(item.paint.color, paper), blend = highlighterBlend ?: item.paint.blend),
        )
        is DisplayItem.Text -> {
            val c = RGBAColor.parse(item.item.data.color)
            val r = c?.let { PaperPalette.resolved(it, paper) }
            if (c != null && r != c) DisplayItem.Text(item.item.copy(data = item.item.data.copy(color = r!!.hex))) else item
        }
        else -> item
    }

    fun items(element: Element): Pair<List<DisplayItem>, Boolean> =
        items(element) { runCatching { InkGeometry.outline(it) }.getOrNull() }

    fun items(element: Element, outline: (Element) -> InkOutline?): Pair<List<DisplayItem>, Boolean> = when (val c = element.content) {
        is ElementContent.Stroke -> {
            val o = outline(element)
            if (o == null) emptyList<DisplayItem>() to false
            else o.paths.map { DisplayItem.Fill(it, o.paint) } to (o.layer == InkLayer.HIGHLIGHTER)
        }
        is ElementContent.Text -> listOf(DisplayItem.Text(TextBoxItem(element.id, c.data))) to false
        is ElementContent.Image -> listOf(DisplayItem.Image(c.data.assetId, c.data.frame, c.data.rotation, c.data.crop)) to false
    }

    fun displayList(store: LibretaStore, pageId: String, options: RenderOptions = RenderOptions.default): DisplayList {
        val page = store.requirePage(pageId)
        val v = options.visibleRect
        val elements = if (v != null) store.elements(pageId, v) else store.elements(pageId)
        return displayList(page, elements, options)
    }
}

// MARK: - Paper

data class PaperColors(val paper: RGBAColor, val lines: RGBAColor, val margin: RGBAColor, val defaultInk: RGBAColor)

object PaperPalette {
    private fun c(hex: String) = RGBAColor.parse(hex)!!

    fun colors(color: PaperColor): PaperColors = when (color) {
        PaperColor.WHITE -> PaperColors(c("#FFFFFF"), c("#C9D3E0"), c("#E8A3A0"), c("#1C1C1E"))
        PaperColor.ORGANIC -> PaperColors(c("#F5EFE0"), c("#D9CBB0"), c("#E3A6A0"), c("#1C1C1E"))
        PaperColor.YELLOW -> PaperColors(c("#FFF3C2"), c("#A9C1DD"), c("#D9534F"), c("#1C1C1E"))
        PaperColor.BLACK -> PaperColors(c("#1F1F21"), c("#4A4A4E"), c("#7A3B3B"), c("#F5F5F5"))
    }

    /** The default inks of all papers: a stored color with one of these RGB values is «automático». */
    val automaticInks: List<RGBAColor> = listOf(RGBAColor(0x1C, 0x1C, 0x1E), RGBAColor(0xF5, 0xF5, 0xF5))

    /** LibretaCore `PaperPalette.resolved`: a paper's default ink (any alpha) becomes [paper]'s default ink, alpha kept. */
    fun resolved(color: RGBAColor, paper: PaperColor): RGBAColor {
        if (automaticInks.none { it.r == color.r && it.g == color.g && it.b == color.b }) return color
        return colors(paper).defaultInk.copy(a = color.a)
    }

    /** LibretaCore `PaperPalette.isDark`: relative luminance of the paper's 8-bit sRGB values below half. */
    fun isDark(paper: PaperColor): Boolean {
        val c = colors(paper).paper
        return (0.2126 * c.r.toDouble() + 0.7152 * c.g.toDouble() + 0.0722 * c.b.toDouble()) / 255 < 0.5
    }
}

enum class PaperLineRole(val raw: String) {
    RULE("rule"), MARGIN("margin"), GRID("grid"), GRID_MINOR("gridMinor"), STAFF("staff"), CORNELL("cornell")
}

data class PaperLine(val from: Point, val to: Point, val role: PaperLineRole)
data class PaperDot(val center: Point, val radius: Double)
data class PaperLayout(val size: Size, val lines: List<PaperLine> = emptyList(), val dots: List<PaperDot> = emptyList())

object PaperGeometry {
    const val POINTS_PER_MILLIMETER = 72.0 / 25.4
    const val KAPPA = 0.5522847498307936

    /** Spacing in mm of the templates with writing rules (role RULE): typed and converted text sits on them. */
    fun ruleSpacing(t: PaperTemplate): Double? = when (t) {
        PaperTemplate.RULED_NARROW -> 6.0
        PaperTemplate.RULED_MEDIUM -> 7.1
        PaperTemplate.RULED_WIDE -> 8.7
        PaperTemplate.COLUMNS_2, PaperTemplate.COLUMNS_3 -> 7.1
        PaperTemplate.LEGAL_PAD -> 8.7
        else -> null
    }

    /** Templates with the optional margin line («Línea de margen»). */
    fun allowsMargin(t: PaperTemplate): Boolean =
        t == PaperTemplate.RULED_NARROW || t == PaperTemplate.RULED_MEDIUM || t == PaperTemplate.RULED_WIDE

    object Metrics {
        const val RULE_TOP = 25.0
        const val RULE_BOTTOM_MIN = 12.0
        const val MARGIN_X = 25.0
        const val GRID_MINOR = 5.0
        const val DOT_SPACING = 5.0
        const val DOT_RADIUS = 0.35
        const val CORNELL_CUE = 63.0
        const val CORNELL_SUMMARY = 50.0
        const val CORNELL_HEADER = 25.0
        const val STAFF_GAP = 2.0
        const val STAFF_TOP = 20.0
        const val STAFF_BOTTOM = 15.0
        const val STAFF_SIDE = 15.0
        const val STAVES_PORTRAIT = 10
        const val STAVES_LANDSCAPE = 6
        const val ISO_ROW = 0.8660254037844386
        const val CARD_COLUMNS_PORTRAIT = 2
        const val CARD_ROWS_PORTRAIT = 4
        const val CARD_COLUMNS_LANDSCAPE = 3
        const val CARD_ROWS_LANDSCAPE = 3
        const val CARD_HEADING = 14.0
        const val CARD_INSET = 6.0
        const val LEGAL_MARGIN_X = 31.75
        const val LEGAL_MARGIN_GAP = 1.5
        const val CALLIGRAPHY_X_HEIGHT = 6.0
        const val CALLIGRAPHY_EXTENDER = 9.0
        const val CALLIGRAPHY_PITCH = 28.0
        const val CALLIGRAPHY_SLANT_STEP = 10.0
        const val CALLIGRAPHY_SLANT = 0.7002075382097097
        const val TAB_GAP = 3.0
        const val TABS_PORTRAIT = 8
        const val TABS_LANDSCAPE = 5
    }

    fun lineWidth(role: PaperLineRole): Double = when (role) {
        PaperLineRole.RULE -> 0.5
        PaperLineRole.MARGIN -> 0.75
        PaperLineRole.GRID -> 0.4
        PaperLineRole.GRID_MINOR -> 0.25
        PaperLineRole.STAFF -> 0.5
        PaperLineRole.CORNELL -> 0.75
    }

    fun lineColor(role: PaperLineRole, colors: PaperColors): RGBAColor = when (role) {
        PaperLineRole.MARGIN -> colors.margin
        PaperLineRole.GRID_MINOR -> colors.lines.copy(a = 128)
        else -> colors.lines
    }

    /** Dots generated for one paper at most (LibretaCore `PaperGeometry.maxDots`). */
    const val MAX_DOTS = 100_000

    /** Index range of lattice positions `origin + i · step` within one step of `from…to`, clamped. */
    internal fun latticeRange(origin: Double, step: Double, from: Double, to: Double, minIndex: Int, maxIndex: Int): Pair<Int, Int> {
        val lo = floor((from - origin) / step) - 1
        val hi = ceil((to - origin) / step) + 1
        val l = if (lo < minIndex.toDouble()) minIndex else if (lo > maxIndex.toDouble()) maxIndex + 1 else lo.toInt()
        val h = if (hi > maxIndex.toDouble()) maxIndex else if (hi < minIndex.toDouble()) minIndex - 1 else hi.toInt()
        return l to h
    }

    /** Thinning factor for a lattice of `rows × cols` positions (1 when it fits [MAX_DOTS]). */
    internal fun thinning(rows: Int, cols: Int): Int {
        fun count(f: Int): Long = if (rows <= 0 || cols <= 0) 0 else ((rows + f - 1) / f).toLong() * ((cols + f - 1) / f).toLong()
        if (count(1) <= MAX_DOTS) return 1
        var f = ceil(sqrt(rows.toDouble() * cols.toDouble() / MAX_DOTS.toDouble())).toInt()
        while (count(f) > MAX_DOTS) f++
        return f
    }

    /** Template geometry (LibretaCore `PaperGeometry.layout(for:visibleRect:)`: same rules, same doubles). */
    fun layout(paper: PaperSpec, visibleRect: Rect? = null): PaperLayout {
        val mm = POINTS_PER_MILLIMETER
        val w = paper.width
        val h = paper.height
        val lines = ArrayList<PaperLine>()
        val dots = ArrayList<PaperDot>()
        fun addRules(s: Double) {
            val limit = h - Metrics.RULE_BOTTOM_MIN * mm
            var k = 0
            while (true) {
                val y = (Metrics.RULE_TOP + k.toDouble() * s) * mm
                if (y > limit) break
                lines.add(PaperLine(Point(0.0, y), Point(w, y), PaperLineRole.RULE))
                k++
            }
        }
        // `n` systems of `count` lines `gap` mm apart, evenly spaced between the staff margins.
        fun addStaves(n: Int, count: Int, gap: Double) {
            val top = Metrics.STAFF_TOP * mm
            val staffHeight = (count - 1).toDouble() * gap * mm
            val pitch = (h - top - Metrics.STAFF_BOTTOM * mm - staffHeight) / (n - 1).toDouble()
            val x0 = Metrics.STAFF_SIDE * mm
            val x1 = w - Metrics.STAFF_SIDE * mm
            for (i in 0 until n) {
                val t = top + i.toDouble() * pitch
                for (j in 0 until count) {
                    val y = t + j.toDouble() * gap * mm
                    lines.add(PaperLine(Point(x0, y), Point(x1, y), PaperLineRole.STAFF))
                }
            }
        }
        when (paper.template) {
            PaperTemplate.BLANK -> {}
            PaperTemplate.RULED_NARROW, PaperTemplate.RULED_MEDIUM, PaperTemplate.RULED_WIDE -> {
                addRules(ruleSpacing(paper.template)!!)
                if (paper.margin) {
                    val x = Metrics.MARGIN_X * mm
                    lines.add(PaperLine(Point(x, 0.0), Point(x, h), PaperLineRole.MARGIN))
                }
            }
            PaperTemplate.GRID_5, PaperTemplate.GRID_10 -> {
                val step = Metrics.GRID_MINOR * mm
                val minor = paper.template == PaperTemplate.GRID_10
                val cx = w / 2
                val cy = h / 2
                val nx = floor(cx / step).toInt()
                val ny = floor(cy / step).toInt()
                for (k in -nx..nx) {
                    val x = cx + k.toDouble() * step
                    lines.add(PaperLine(Point(x, 0.0), Point(x, h), if (minor && k % 2 != 0) PaperLineRole.GRID_MINOR else PaperLineRole.GRID))
                }
                for (k in -ny..ny) {
                    val y = cy + k.toDouble() * step
                    lines.add(PaperLine(Point(0.0, y), Point(w, y), if (minor && k % 2 != 0) PaperLineRole.GRID_MINOR else PaperLineRole.GRID))
                }
            }
            PaperTemplate.DOTS -> {
                val step = Metrics.DOT_SPACING * mm
                val cx = w / 2
                val cy = h / 2
                val nx = floor(cx / step).toInt()
                val ny = floor(cy / step).toInt()
                var (j0, j1) = -ny to ny
                var (k0, k1) = -nx to nx
                if (visibleRect != null) {
                    latticeRange(cy, step, visibleRect.minY, visibleRect.maxY, -ny, ny).let { j0 = it.first; j1 = it.second }
                    latticeRange(cx, step, visibleRect.minX, visibleRect.maxX, -nx, nx).let { k0 = it.first; k1 = it.second }
                }
                val f = thinning(j1 - j0 + 1, k1 - k0 + 1)
                for (j in j0..j1) {
                    if (j % f != 0) continue
                    val y = cy + j.toDouble() * step
                    for (k in k0..k1) if (k % f == 0) dots.add(PaperDot(Point(cx + k.toDouble() * step, y), Metrics.DOT_RADIUS))
                }
            }
            PaperTemplate.CORNELL -> {
                val header = Metrics.CORNELL_HEADER * mm
                val summary = h - Metrics.CORNELL_SUMMARY * mm
                lines.add(PaperLine(Point(0.0, header), Point(w, header), PaperLineRole.CORNELL))
                lines.add(PaperLine(Point(0.0, summary), Point(w, summary), PaperLineRole.CORNELL))
                val cue = Metrics.CORNELL_CUE * mm
                lines.add(PaperLine(Point(cue, header), Point(cue, summary), PaperLineRole.CORNELL))
            }
            PaperTemplate.STAFF -> addStaves(if (h >= w) Metrics.STAVES_PORTRAIT else Metrics.STAVES_LANDSCAPE, 5, Metrics.STAFF_GAP)
            PaperTemplate.GUITAR_TAB -> addStaves(if (h >= w) Metrics.TABS_PORTRAIT else Metrics.TABS_LANDSCAPE, 6, Metrics.TAB_GAP)
            PaperTemplate.FLASHCARDS -> {
                val cols = if (h >= w) Metrics.CARD_COLUMNS_PORTRAIT else Metrics.CARD_COLUMNS_LANDSCAPE
                val rows = if (h >= w) Metrics.CARD_ROWS_PORTRAIT else Metrics.CARD_ROWS_LANDSCAPE
                val cw = w / cols.toDouble()
                val ch = h / rows.toDouble()
                for (i in 1 until cols) lines.add(PaperLine(Point(i.toDouble() * cw, 0.0), Point(i.toDouble() * cw, h), PaperLineRole.CORNELL))
                for (j in 1 until rows) lines.add(PaperLine(Point(0.0, j.toDouble() * ch), Point(w, j.toDouble() * ch), PaperLineRole.CORNELL))
                val inset = Metrics.CARD_INSET * mm
                for (j in 0 until rows) {
                    val y = j.toDouble() * ch + Metrics.CARD_HEADING * mm
                    for (i in 0 until cols) {
                        lines.add(PaperLine(Point(i.toDouble() * cw + inset, y), Point((i + 1).toDouble() * cw - inset, y), PaperLineRole.MARGIN))
                    }
                }
            }
            PaperTemplate.COLUMNS_2, PaperTemplate.COLUMNS_3 -> {
                addRules(ruleSpacing(paper.template)!!)
                val n = if (paper.template == PaperTemplate.COLUMNS_2) 2 else 3
                for (i in 1 until n) {
                    val x = i.toDouble() * w / n.toDouble()
                    lines.add(PaperLine(Point(x, Metrics.RULE_TOP * mm), Point(x, h), PaperLineRole.MARGIN))
                }
            }
            PaperTemplate.LEGAL_PAD -> {
                addRules(ruleSpacing(paper.template)!!)
                for (x in listOf(Metrics.LEGAL_MARGIN_X * mm, (Metrics.LEGAL_MARGIN_X + Metrics.LEGAL_MARGIN_GAP) * mm)) {
                    lines.add(PaperLine(Point(x, 0.0), Point(x, h), PaperLineRole.MARGIN))
                }
            }
            PaperTemplate.CALLIGRAPHY -> {
                val height = 2 * Metrics.CALLIGRAPHY_EXTENDER + Metrics.CALLIGRAPHY_X_HEIGHT
                val x0 = Metrics.STAFF_SIDE * mm
                val x1 = w - Metrics.STAFF_SIDE * mm
                val run = height * Metrics.CALLIGRAPHY_SLANT * mm
                val limit = h - Metrics.RULE_BOTTOM_MIN * mm
                var i = 0
                while (true) {
                    val top = Metrics.STAFF_TOP + i.toDouble() * Metrics.CALLIGRAPHY_PITCH
                    val y0 = top * mm
                    val y1 = (top + height) * mm
                    if (y1 > limit) break
                    i++
                    // Tiles: skip the writing lines out of reach (the filter below would drop them one by one).
                    if (visibleRect != null && (y1 < visibleRect.minY - 1 || y0 > visibleRect.maxY + 1)) continue
                    val waist = (top + Metrics.CALLIGRAPHY_EXTENDER) * mm
                    val base = (top + Metrics.CALLIGRAPHY_EXTENDER + Metrics.CALLIGRAPHY_X_HEIGHT) * mm
                    lines.add(PaperLine(Point(x0, y0), Point(x1, y0), PaperLineRole.GRID_MINOR))
                    lines.add(PaperLine(Point(x0, waist), Point(x1, waist), PaperLineRole.GRID))
                    lines.add(PaperLine(Point(x0, base), Point(x1, base), PaperLineRole.CORNELL))
                    lines.add(PaperLine(Point(x0, y1), Point(x1, y1), PaperLineRole.GRID_MINOR))
                    var k = 0
                    while (true) {
                        val x = (Metrics.STAFF_SIDE + k.toDouble() * Metrics.CALLIGRAPHY_SLANT_STEP) * mm
                        if (x + run > x1) break
                        lines.add(PaperLine(Point(x, y1), Point(x + run, y0), PaperLineRole.GRID_MINOR))
                        k++
                    }
                }
            }
            PaperTemplate.ISOMETRIC -> {
                val step = Metrics.DOT_SPACING * mm
                val row = step * Metrics.ISO_ROW
                val cx = w / 2
                val cy = h / 2
                val m = floor(cy / row).toInt()
                val n = floor(cx / step).toInt()
                var (r0, r1) = -m to m
                var (k0, k1) = (-n - 1) to (n + 1)
                if (visibleRect != null) {
                    latticeRange(cy, row, visibleRect.minY, visibleRect.maxY, -m, m).let { r0 = it.first; r1 = it.second }
                    latticeRange(cx, step, visibleRect.minX, visibleRect.maxX, -n - 1, n + 1).let { k0 = it.first; k1 = it.second }
                }
                val f = thinning(r1 - r0 + 1, k1 - k0 + 1)
                for (r in r0..r1) {
                    if (r % f != 0) continue
                    val y = cy + r.toDouble() * row
                    val shift = if (r % 2 != 0) 0.5 else 0.0
                    for (k in k0..k1) {
                        if (k % f != 0) continue
                        val x = cx + (k.toDouble() + shift) * step
                        if (x >= 0 && x <= w) dots.add(PaperDot(Point(x, y), Metrics.DOT_RADIUS))
                    }
                }
            }
        }
        if (visibleRect != null) {
            val reach = 0.5 * PaperLineRole.entries.maxOf { lineWidth(it) }
            val minX = visibleRect.minX - reach
            val maxX = visibleRect.maxX + reach
            val minY = visibleRect.minY - reach
            val maxY = visibleRect.maxY + reach
            lines.retainAll { l ->
                minOf(l.from.x, l.to.x) <= maxX && maxOf(l.from.x, l.to.x) >= minX &&
                    minOf(l.from.y, l.to.y) <= maxY && maxOf(l.from.y, l.to.y) >= minY
            }
        }
        return PaperLayout(paper.pageSize, lines, dots)
    }

    fun items(paper: PaperSpec, visibleRect: Rect? = null): List<DisplayItem> {
        val layout = layout(paper, visibleRect)
        val colors = PaperPalette.colors(paper.color)
        val paths = LinkedHashMap<PaperLineRole, ArrayList<PathCommand>>()
        for (l in layout.lines) {
            val cmds = paths.getOrPut(l.role) { ArrayList() }
            cmds.add(PathCommand.Move(l.from))
            cmds.add(PathCommand.Line(l.to))
        }
        val items = ArrayList<DisplayItem>()
        for ((role, cmds) in paths) items.add(DisplayItem.Stroke(VectorPath(cmds), LineStyle(lineColor(role, colors), lineWidth(role))))
        if (layout.dots.isNotEmpty()) {
            val cmds = ArrayList<PathCommand>(layout.dots.size * 6)
            for (d in layout.dots) appendCircle(cmds, d.center, d.radius)
            items.add(DisplayItem.Fill(VectorPath(cmds), Paint(colors.lines)))
        }
        return items
    }

    fun displayList(paper: PaperSpec): DisplayList =
        DisplayList(paper.pageSize, PaperPalette.colors(paper.color).paper, mapOf(DisplayLayer.PAPER to items(paper)))

    fun appendCircle(cmds: MutableList<PathCommand>, c: Point, r: Double) {
        val k = KAPPA * r
        cmds.add(PathCommand.Move(Point(c.x + r, c.y)))
        cmds.add(PathCommand.Cubic(Point(c.x + r, c.y + k), Point(c.x + k, c.y + r), Point(c.x, c.y + r)))
        cmds.add(PathCommand.Cubic(Point(c.x - k, c.y + r), Point(c.x - r, c.y + k), Point(c.x - r, c.y)))
        cmds.add(PathCommand.Cubic(Point(c.x - r, c.y - k), Point(c.x - k, c.y - r), Point(c.x, c.y - r)))
        cmds.add(PathCommand.Cubic(Point(c.x + k, c.y - r), Point(c.x + r, c.y - k), Point(c.x + r, c.y)))
        cmds.add(PathCommand.Close)
    }

    fun circlePath(center: Point, radius: Double): VectorPath {
        val cmds = ArrayList<PathCommand>()
        appendCircle(cmds, center, radius)
        return VectorPath(cmds)
    }
}
