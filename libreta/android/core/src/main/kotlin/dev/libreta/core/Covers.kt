package dev.libreta.core

import kotlin.math.abs
import kotlin.math.floor

// Covers (docs/SPEC.md "Covers"): port of LibretaCore's CoverRenderer.swift. Same literals (no platform
// trigonometry), same seeded patterns, so both cores produce identical display lists (conformance/covers/).

data class CoverVariant(val color: String, val name: String)

internal data class CoverPalette(val name: String, val color: String, val base: RGBAColor, val accents: List<RGBAColor>)

object CoverRenderer {
    private val CLEAR = RGBAColor(0, 0, 0, 0)

    fun coverSize(paper: PaperSpec, width: Double): Size = Size(width, width * paper.height / paper.width)

    fun variants(design: CoverDesign): List<CoverVariant> = palettes(design).map { CoverVariant(it.color, it.name) }

    fun defaultColor(design: CoverDesign): String = palettes(design).firstOrNull()?.color ?: "#4A4A4F"

    fun titleColor(cover: CoverSpec): RGBAColor {
        if (cover.design.isClassic || cover.design == CoverDesign.LEATHER) {
            var c = palette(cover).base
            repeat(4) { if (2126 * c.r + 7152 * c.g + 722 * c.b > 1_000_000) c = darkened(c) }
            return c
        }
        return c("#2A2A2A")
    }

    fun displayList(cover: CoverSpec, title: String, size: Size, imageSize: Size? = null): DisplayList {
        val w = size.width
        val h = size.height
        val u = w / 190
        if (cover.design == CoverDesign.NONE) {
            val items = ArrayList<DisplayItem>()
            if (cover.showTitle) titleLabel(cover, title, size)?.let { items += it }
            return DisplayList(size, CLEAR, mapOf(DisplayLayer.CONTENT to items))
        }
        val pal = palette(cover)
        val items = ArrayList<DisplayItem>()
        items.add(DisplayItem.Fill(rectPath(Rect(0.0, 0.0, w, h)), Paint(pal.base)))
        val rng = CoverRandom(CoverRandom.seed("${cover.design.raw}|${pal.color}"))
        when (cover.design) {
            CoverDesign.CLASSIC_GREEN, CoverDesign.CLASSIC_BLUE, CoverDesign.CLASSIC_RED, CoverDesign.CLASSIC_MUSTARD,
            CoverDesign.CLASSIC_GRAY, CoverDesign.CLASSIC_PINK, CoverDesign.LEATHER, CoverDesign.NONE,
            -> {}
            CoverDesign.PHOTO -> cover.imageAssetId?.let { asset ->
                items.add(DisplayItem.Image(asset, Rect(0.0, 0.0, w, h), 0.0, imageSize?.let { aspectFillCrop(it, size) }))
            }
            CoverDesign.LINEN -> items += linen(w, h, u)
            CoverDesign.KRAFT -> items += kraft(w, h, u, rng, pal.accents[0])
            CoverDesign.GEOMETRIC -> items += geometric(w, h, u, pal.accents[0], pal.accents[1])
            CoverDesign.WAVES -> items += waves(w, h, u)
            CoverDesign.DOTS -> items += polkaDots(w, h, u, pal.accents[0])
            CoverDesign.STRIPES -> items += stripes(w, h, u, pal.accents[0])
            CoverDesign.TERRAZZO -> items += terrazzo(w, h, u, rng, pal.accents)
            CoverDesign.GINGHAM -> items += gingham(w, h, u, pal.accents[0])
            CoverDesign.GRADIENT -> items += gradient(w, h, pal.accents)
        }
        items.add(DisplayItem.Fill(rectPath(Rect(0.0, 0.0, 9 * u, h)), Paint(RGBAColor(0, 0, 0, 51))))
        if (cover.design.isClassic) {
            items.add(DisplayItem.Fill(rectPath(Rect(w - 33 * u, 0.0, 7 * u, h)), Paint(darkened(pal.base))))
        }
        if (cover.design == CoverDesign.LEATHER) {
            val inset = 5.5 * u
            val r = Rect(inset, inset, w - 2 * inset, h - 2 * inset)
            items.add(DisplayItem.Stroke(rectPath(r), LineStyle(pal.accents[0], 1 * u, listOf(4 * u, 2.5 * u))))
        }
        if (cover.showTitle) titleLabel(cover, title, size)?.let { items += it }
        val shape = coverShape(size)
        return DisplayList(size, CLEAR, mapOf(DisplayLayer.CONTENT to listOf(DisplayItem.Clipped(shape, items))))
    }

    private fun c(hex: String) = RGBAColor.parse(hex)!!

    internal fun palettes(design: CoverDesign): List<CoverPalette> {
        fun p(name: String, color: String, base: String, accents: List<String> = emptyList()) =
            CoverPalette(name, color, c(base), accents.map { c(it) })
        return when (design) {
            CoverDesign.CLASSIC_GREEN -> listOf(p("Verde", "#2F4A3A", "#2F4A3A"))
            CoverDesign.CLASSIC_BLUE -> listOf(p("Azul", "#23395B", "#23395B"))
            CoverDesign.CLASSIC_RED -> listOf(p("Rojo", "#8E2C2C", "#8E2C2C"))
            CoverDesign.CLASSIC_MUSTARD -> listOf(p("Mostaza", "#C99A2E", "#C99A2E"))
            CoverDesign.CLASSIC_GRAY -> listOf(p("Gris", "#4A4A4F", "#4A4A4F"))
            CoverDesign.CLASSIC_PINK -> listOf(p("Rosa", "#D99AA5", "#D99AA5"))
            CoverDesign.LINEN -> listOf(
                p("Natural", "#CBBFA6", "#CBBFA6"), p("Salvia", "#A9B8A4", "#A9B8A4"),
                p("Cielo", "#B4C3D3", "#B4C3D3"), p("Rosado", "#D9B8AC", "#D9B8AC"),
            )
            CoverDesign.KRAFT -> listOf(
                p("Kraft", "#B8875A", "#B8875A", listOf("#3C1E0A2E")), p("Tostado", "#8C6A4F", "#8C6A4F", listOf("#2414082E")),
                p("Claro", "#CDB48F", "#CDB48F", listOf("#5A3C1E2E")), p("Gris", "#8E8B84", "#8E8B84", listOf("#2020202E")),
            )
            CoverDesign.LEATHER -> listOf(
                p("Marrón", "#6B3E26", "#6B3E26", listOf("#C9A27E")), p("Negro", "#2B2B2E", "#2B2B2E", listOf("#A8A29A")),
                p("Borgoña", "#5A1F24", "#5A1F24", listOf("#C99A8E")), p("Azul marino", "#22364F", "#22364F", listOf("#A9B6C6")),
            )
            CoverDesign.GEOMETRIC -> listOf(
                p("Azul noche", "#1F3B4D", "#1F3B4D", listOf("#E0B25A", "#5E8C8A")), p("Ciruela", "#3B2A40", "#3B2A40", listOf("#E0B25A", "#C8553D")),
                p("Bosque", "#2B3D2F", "#2B3D2F", listOf("#D9C27A", "#7FA07A")), p("Grafito", "#333336", "#333336", listOf("#E0B25A", "#8A9AA8")),
            )
            CoverDesign.WAVES -> listOf(
                p("Petróleo", "#2E5E6E", "#2E5E6E"), p("Índigo", "#3C4F7A", "#3C4F7A"),
                p("Malva", "#6E4A5E", "#6E4A5E"), p("Musgo", "#4F6B4A", "#4F6B4A"),
            )
            CoverDesign.DOTS -> listOf(
                p("Teja", "#B4533C", "#E8D9C4", listOf("#B4533C")), p("Azul", "#2B59C3", "#E6E9EF", listOf("#2B59C3")),
                p("Verde", "#2F4A3A", "#E4E6DA", listOf("#2F4A3A")), p("Negro", "#1C1C1E", "#F1EDE4", listOf("#1C1C1E")),
            )
            CoverDesign.STRIPES -> listOf(
                p("Azul", "#2B59C3", "#F1EDE4", listOf("#2B59C3")), p("Teja", "#C8553D", "#F1EDE4", listOf("#C8553D")),
                p("Verde", "#2F4A3A", "#F1EDE4", listOf("#2F4A3A")), p("Negro", "#1C1C1E", "#F1EDE4", listOf("#1C1C1E")),
            )
            CoverDesign.TERRAZZO -> listOf(
                p("Claro", "#ECE6DC", "#ECE6DC", listOf("#C8553D", "#2F4A3A", "#E0B25A", "#5E6E8C")),
                p("Rosado", "#F2E2D9", "#F2E2D9", listOf("#C8553D", "#8E2C2C", "#E0B25A", "#6B3E26")),
                p("Menta", "#DDE7E1", "#DDE7E1", listOf("#2F4A3A", "#5E8C8A", "#E0B25A", "#23395B")),
                p("Oscuro", "#3A3A3C", "#3A3A3C", listOf("#E0B25A", "#C8553D", "#ECE6DC", "#5E8C8A")),
            )
            CoverDesign.GINGHAM -> listOf(
                p("Rojo", "#8E2C2C", "#F4F1EA", listOf("#8E2C2C73")), p("Azul", "#23395B", "#F4F1EA", listOf("#23395B73")),
                p("Verde", "#2F4A3A", "#F4F1EA", listOf("#2F4A3A73")), p("Negro", "#1C1C1E", "#F4F1EA", listOf("#1C1C1E73")),
            )
            CoverDesign.GRADIENT -> listOf(
                p("Atardecer", "#C8553D", "#C8553D", listOf("#F2B880", "#C8553D", "#5B2A45")),
                p("Océano", "#2E6E8E", "#2E6E8E", listOf("#9AD1D4", "#2E6E8E", "#1B2A49")),
                p("Bosque", "#3F7A4F", "#3F7A4F", listOf("#D8E2A0", "#3F7A4F", "#1E3326")),
                p("Lavanda", "#7A5EA8", "#7A5EA8", listOf("#F0C6D8", "#7A5EA8", "#2C2546")),
            )
            CoverDesign.PHOTO, CoverDesign.NONE -> emptyList()
        }
    }

    internal fun palette(cover: CoverSpec): CoverPalette {
        val all = palettes(cover.design)
        val color = (RGBAColor.parse(cover.color) ?: c("#4A4A4F")).hexRGB
        all.firstOrNull { it.color == color }?.let { return it }
        val first = all.firstOrNull()
            ?: return CoverPalette("", color, if (cover.design == CoverDesign.PHOTO) c("#3A3A3C") else c(color), emptyList())
        val custom = c(color)
        val accents = first.accents.toMutableList()
        var base = first.base
        when (cover.design) {
            CoverDesign.DOTS, CoverDesign.STRIPES -> accents[0] = custom
            CoverDesign.GINGHAM -> accents[0] = RGBAColor(custom.r, custom.g, custom.b, 0x73)
            CoverDesign.GRADIENT -> { base = custom; accents[1] = custom }
            else -> base = custom
        }
        return CoverPalette(first.name, color, base, accents)
    }

    internal fun darkened(c: RGBAColor): RGBAColor {
        fun d(v: Int) = (v * 64 + 50) / 100
        return RGBAColor(d(c.r), d(c.g), d(c.b), c.a)
    }

    internal fun rectPath(r: Rect): VectorPath = VectorPath(
        listOf(
            PathCommand.Move(Point(r.minX, r.minY)), PathCommand.Line(Point(r.maxX, r.minY)), PathCommand.Line(Point(r.maxX, r.maxY)),
            PathCommand.Line(Point(r.minX, r.maxY)), PathCommand.Close,
        ),
    )

    private fun appendRect(cmds: MutableList<PathCommand>, r: Rect) {
        cmds += listOf(
            PathCommand.Move(Point(r.minX, r.minY)), PathCommand.Line(Point(r.maxX, r.minY)), PathCommand.Line(Point(r.maxX, r.maxY)),
            PathCommand.Line(Point(r.minX, r.maxY)), PathCommand.Close,
        )
    }

    fun roundedRect(r: Rect, left: Double, right: Double): VectorPath {
        val rl = left
        val rr = right
        val k = 1 - PaperGeometry.KAPPA
        val x0 = r.minX
        val y0 = r.minY
        val x1 = r.maxX
        val y1 = r.maxY
        return VectorPath(
            listOf(
                PathCommand.Move(Point(x0 + rl, y0)),
                PathCommand.Line(Point(x1 - rr, y0)),
                PathCommand.Cubic(Point(x1 - rr * k, y0), Point(x1, y0 + rr * k), Point(x1, y0 + rr)),
                PathCommand.Line(Point(x1, y1 - rr)),
                PathCommand.Cubic(Point(x1, y1 - rr * k), Point(x1 - rr * k, y1), Point(x1 - rr, y1)),
                PathCommand.Line(Point(x0 + rl, y1)),
                PathCommand.Cubic(Point(x0 + rl * k, y1), Point(x0, y1 - rl * k), Point(x0, y1 - rl)),
                PathCommand.Line(Point(x0, y0 + rl)),
                PathCommand.Cubic(Point(x0, y0 + rl * k), Point(x0 + rl * k, y0), Point(x0 + rl, y0)),
                PathCommand.Close,
            ),
        )
    }

    fun coverShape(size: Size): VectorPath {
        val u = size.width / 190
        return roundedRect(Rect(0.0, 0.0, size.width, size.height), 4 * u, 10 * u)
    }

    fun aspectFillCrop(image: Size, target: Size): Rect {
        if (!(image.width > 0 && image.height > 0 && target.width > 0 && target.height > 0)) {
            return Rect(0.0, 0.0, swiftMax(0.0, image.width), swiftMax(0.0, image.height))
        }
        val ta = target.width / target.height
        val ia = image.width / image.height
        if (ia > ta) {
            val w = image.height * ta
            return Rect((image.width - w) / 2, 0.0, w, image.height)
        }
        val h = image.width / ta
        return Rect(0.0, (image.height - h) / 2, image.width, h)
    }

    internal fun titleLabel(cover: CoverSpec, title: String, size: Size): List<DisplayItem>? {
        val text = Titles.sanitize(title)
        if (text.isNullOrEmpty()) return null
        val u = size.width / 190
        val pad = 9 * u
        val inner = 118 * u - 2 * 8 * u
        val (fontSize, lines) = titleFit(text, inner, u)
        val lineHeight = fontSize * 1.25
        val box = Rect(28 * u, size.height * 44 / 254, 118 * u, lines * lineHeight + 2 * pad)
        val frame = Rect(box.x + 8 * u, box.y + pad, inner, lines * lineHeight)
        return listOf(
            DisplayItem.Fill(roundedRect(box, 3 * u, 3 * u), Paint(c("#F5EFE0"))),
            DisplayItem.Label(text, frame, fontSize, titleColor(cover), 600),
        )
    }

    /**
     * Font size and line count of a cover title (LibretaCore `titleFit`): the first size of 13, 12.5, … 10 px at which
     * the title wraps at spaces into at most two lines with no word wider than a line (0.55 em per scalar); else 10 px
     * on two lines.
     */
    internal fun titleFit(text: String, inner: Double, u: Double): Pair<Double, Double> {
        val words = ArrayList<Int>()
        var current = 0
        var i = 0
        while (i < text.length) {
            val cp = text.codePointAt(i)
            if (cp == 0x20) { if (current > 0) words.add(current); current = 0 } else current++
            i += Character.charCount(cp)
        }
        if (current > 0) words.add(current)
        for (k in 0..6) {
            val fontSize = (13 - 0.5 * k.toDouble()) * u
            val em = 0.55 * fontSize
            var lines = 1
            var line = 0.0
            var fits = true
            for (w in words) {
                val width = w.toDouble() * em
                if (width > inner) { fits = false; break }
                if (line == 0.0) {
                    line = width
                } else if (line + em + width <= inner) {
                    line += em + width
                } else {
                    lines += 1
                    line = width
                }
            }
            if (fits && lines <= 2) return fontSize to lines.toDouble()
        }
        return 10 * u to 2.0
    }

    private fun linen(w: Double, h: Double, u: Double): List<DisplayItem> {
        val rows = ArrayList<PathCommand>()
        val cols = ArrayList<PathCommand>()
        var k = 0
        while (k.toDouble() * 3 * u < h) { appendRect(rows, Rect(0.0, k.toDouble() * 3 * u, w, u)); k++ }
        k = 0
        while (k.toDouble() * 3 * u < w) { appendRect(cols, Rect(k.toDouble() * 3 * u, 0.0, u, h)); k++ }
        return listOf(
            DisplayItem.Fill(VectorPath(rows), Paint(RGBAColor(255, 255, 255, 46))),
            DisplayItem.Fill(VectorPath(cols), Paint(RGBAColor(0, 0, 0, 20))),
        )
    }

    private fun kraft(w: Double, h: Double, u: Double, rng: CoverRandom, fiber: RGBAColor): List<DisplayItem> {
        val cmds = ArrayList<PathCommand>()
        var j = 0
        while (j.toDouble() * 7 * u < h) {
            var k = 0
            while (k.toDouble() * 5 * u < w) {
                val x = (k.toDouble() * 5 + 2.5 + (rng.next() * 3 - 1.5)) * u
                val y = (j.toDouble() * 7 + 3.5 + (rng.next() * 3 - 1.5)) * u
                PaperGeometry.appendCircle(cmds, Point(x, y), 1.1 * u)
                k++
            }
            j++
        }
        return listOf(DisplayItem.Fill(VectorPath(cmds), Paint(fiber)))
    }

    private fun geometric(w: Double, h: Double, u: Double, a: RGBAColor, b: RGBAColor): List<DisplayItem> {
        val t = 22 * u
        val right = ArrayList<PathCommand>()
        val left = ArrayList<PathCommand>()
        var j = 0
        while (j.toDouble() * t < h) {
            var k = 0
            while (k.toDouble() * t < w) {
                val x0 = k.toDouble() * t
                val y0 = j.toDouble() * t
                val cx = x0 + t / 2
                val cy = y0 + t / 2
                right += listOf(PathCommand.Move(Point(cx, cy)), PathCommand.Line(Point(x0 + t, y0)), PathCommand.Line(Point(x0 + t, y0 + t)), PathCommand.Close)
                left += listOf(PathCommand.Move(Point(cx, cy)), PathCommand.Line(Point(x0, y0 + t)), PathCommand.Line(Point(x0, y0)), PathCommand.Close)
                k++
            }
            j++
        }
        return listOf(DisplayItem.Fill(VectorPath(right), Paint(a)), DisplayItem.Fill(VectorPath(left), Paint(b)))
    }

    private fun waves(w: Double, h: Double, u: Double): List<DisplayItem> {
        val reach = w + h
        val cmds = ArrayList<PathCommand>()
        var k = 0
        while ((9 + k.toDouble() * 10) * u < reach) {
            PaperGeometry.appendCircle(cmds, Point(0.0, h), (9 + k.toDouble() * 10) * u)
            k++
        }
        return listOf(DisplayItem.Stroke(VectorPath(cmds), LineStyle(RGBAColor(255, 255, 255, 56), 2 * u)))
    }

    private fun polkaDots(w: Double, h: Double, u: Double, color: RGBAColor): List<DisplayItem> {
        val cmds = ArrayList<PathCommand>()
        var j = 0
        while (j.toDouble() * 14 * u < h) {
            var k = 0
            while (k.toDouble() * 14 * u < w) {
                PaperGeometry.appendCircle(cmds, Point((k.toDouble() * 14 + 7) * u, (j.toDouble() * 14 + 7) * u), 3 * u)
                k++
            }
            j++
        }
        return listOf(DisplayItem.Fill(VectorPath(cmds), Paint(color)))
    }

    private fun stripes(w: Double, h: Double, u: Double, color: RGBAColor): List<DisplayItem> {
        val sqrt2 = 1.4142135623730951
        val period = 12 * u * sqrt2
        val band = 5 * u * sqrt2
        val cmds = ArrayList<PathCommand>()
        var k = floor(-h / period).toInt() - 1
        while (k.toDouble() * period < w) {
            val a0 = k.toDouble() * period
            val a1 = a0 + band
            cmds += listOf(
                PathCommand.Move(Point(a0, 0.0)), PathCommand.Line(Point(a1, 0.0)), PathCommand.Line(Point(a1 + h, h)),
                PathCommand.Line(Point(a0 + h, h)), PathCommand.Close,
            )
            k++
        }
        return listOf(DisplayItem.Fill(VectorPath(cmds), Paint(color)))
    }

    private fun terrazzo(w: Double, h: Double, u: Double, rng: CoverRandom, colors: List<RGBAColor>): List<DisplayItem> {
        val byColor = List(colors.size) { ArrayList<PathCommand>() }
        val cell = 17.0 * u
        var j = 0
        while (j.toDouble() * cell < h) {
            var k = 0
            while (k.toDouble() * cell < w) {
                val cx = (k.toDouble() + rng.next()) * cell
                val cy = (j.toDouble() + rng.next()) * cell
                val radius = (1.5 + rng.next() * 3) * u
                val n = 5 + (rng.next() * 3).toInt()
                val which = (rng.next() * colors.size.toDouble()).toInt() % colors.size
                val rot = rng.next()
                val pts = ArrayList<Point>()
                for (v in 0 until n) {
                    val t = (v.toDouble() + rot) / n.toDouble()
                    val (s, c) = CoverRandom.unitCircle(t)
                    val r = radius * (0.65 + rng.next() * 0.35)
                    pts.add(Point(cx + c * r, cy + s * r))
                }
                byColor[which].add(PathCommand.Move(pts[0]))
                for (p in pts.drop(1)) byColor[which].add(PathCommand.Line(p))
                byColor[which].add(PathCommand.Close)
                k++
            }
            j++
        }
        return byColor.zip(colors).mapNotNull { (cmds, color) -> if (cmds.isEmpty()) null else DisplayItem.Fill(VectorPath(cmds), Paint(color)) }
    }

    private fun gingham(w: Double, h: Double, u: Double, color: RGBAColor): List<DisplayItem> {
        val cell = 12 * u
        val rows = ArrayList<PathCommand>()
        val cols = ArrayList<PathCommand>()
        var k = 0
        while (k.toDouble() * cell < h) { appendRect(rows, Rect(0.0, k.toDouble() * cell, w, cell / 2)); k++ }
        k = 0
        while (k.toDouble() * cell < w) { appendRect(cols, Rect(k.toDouble() * cell, 0.0, cell / 2, h)); k++ }
        return listOf(DisplayItem.Fill(VectorPath(rows), Paint(color)), DisplayItem.Fill(VectorPath(cols), Paint(color)))
    }

    const val GRADIENT_BANDS = 64

    private fun gradient(w: Double, h: Double, stops: List<RGBAColor>): List<DisplayItem> {
        val dx = 0.3420201433256687
        val dy = 0.9396926207859084
        val length = abs(w * dx) + abs(h * dy)
        val cx = w / 2
        val cy = h / 2
        val px = -dy
        val py = dx
        val far = w + h
        val items = ArrayList<DisplayItem>()
        val n = GRADIENT_BANDS
        for (i in 0 until n) {
            val t0 = i.toDouble() / n.toDouble()
            val t1 = (i + 1).toDouble() / n.toDouble()
            val tm = (t0 + t1) / 2
            val color = gradientColor(stops, listOf(0.0, 0.55, 1.0), tm)
            val a = (t0 - 0.5) * length - (if (i == 0) far else 0.25)
            val b = (t1 - 0.5) * length + (if (i == n - 1) far else 0.25)
            val p0 = Point(cx + dx * a + px * far, cy + dy * a + py * far)
            val p1 = Point(cx + dx * a - px * far, cy + dy * a - py * far)
            val p2 = Point(cx + dx * b - px * far, cy + dy * b - py * far)
            val p3 = Point(cx + dx * b + px * far, cy + dy * b + py * far)
            items.add(DisplayItem.Fill(VectorPath.polygon(listOf(p0, p1, p2, p3)), Paint(color)))
        }
        return items
    }

    internal fun gradientColor(stops: List<RGBAColor>, positions: List<Double>, t: Double): RGBAColor {
        var i = 0
        while (i < positions.size - 2 && t > positions[i + 1]) i++
        val f = swiftMax(0.0, swiftMin(1.0, (t - positions[i]) / (positions[i + 1] - positions[i])))
        fun mix(a: Int, b: Int): Int = floor(a.toDouble() + (b.toDouble() - a.toDouble()) * f + 0.5).toInt()
        val a = stops[i]
        val b = stops[i + 1]
        return RGBAColor(mix(a.r, b.r), mix(a.g, b.g), mix(a.b, b.b), mix(a.a, b.a))
    }
}

/** SplitMix64 seeded by FNV-1a 64 (LibretaCore `CoverRandom`). */
internal class CoverRandom(private var state: Long) {
    companion object {
        fun seed(text: String): Long {
            var h = -0x340d631b7bdddcdbL
            for (b in text.toByteArray(Charsets.UTF_8)) {
                h = h xor (b.toLong() and 0xFF)
                h *= 0x100000001b3L
            }
            return h
        }

        private val table = arrayOf(
            0.0 to 1.0, 0.3826834323650898 to 0.9238795325112867, 0.7071067811865476 to 0.7071067811865476,
            0.9238795325112867 to 0.3826834323650898, 1.0 to 0.0, 0.9238795325112867 to -0.3826834323650898,
            0.7071067811865476 to -0.7071067811865476, 0.3826834323650898 to -0.9238795325112867, 0.0 to -1.0,
            -0.3826834323650898 to -0.9238795325112867, -0.7071067811865476 to -0.7071067811865476,
            -0.9238795325112867 to -0.3826834323650898, -1.0 to 0.0, -0.9238795325112867 to 0.3826834323650898,
            -0.7071067811865476 to 0.7071067811865476, -0.3826834323650898 to 0.9238795325112867,
        )

        /** (sin, cos) of 2π·t from the 16-entry table with linear interpolation. */
        fun unitCircle(t: Double): Pair<Double, Double> {
            val f = (t - floor(t)) * 16
            val i = floor(f).toInt() % 16
            val r = f - i.toDouble()
            val a = table[i]
            val b = table[(i + 1) % 16]
            return (a.first + (b.first - a.first) * r) to (a.second + (b.second - a.second) * r)
        }
    }

    fun nextLong(): Long {
        state += -0x61c8864680b583ebL
        var z = state
        z = (z xor (z ushr 30)) * -0x40a7b892e31b1a47L
        z = (z xor (z ushr 27)) * -0x6b2fb644ecceee15L
        return z xor (z ushr 31)
    }

    fun next(): Double = (nextLong() ushr 11).toDouble() * (1.0 / (1L shl 53).toDouble())
}
