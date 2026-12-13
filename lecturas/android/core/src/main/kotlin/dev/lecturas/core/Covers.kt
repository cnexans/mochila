package dev.lecturas.core

import dev.lecturas.core.generated.FontMetricsData
import dev.libreta.core.JsonValue
import java.util.Base64

/** Advance widths per code point of a static font (generated tables of scripts/font-metrics.py). */
class FontMetrics(val name: String, val unitsPerEm: Int, val ascender: Int, val descender: Int, packed: String) {
    private val codePoints: IntArray
    private val advances: IntArray

    init {
        val data = Base64.getDecoder().decode(packed)
        val n = data.size / 6
        codePoints = IntArray(n)
        advances = IntArray(n)
        for (k in 0 until n) {
            val i = k * 6
            codePoints[k] = (data[i].toInt() and 0xFF) or ((data[i + 1].toInt() and 0xFF) shl 8) or
                ((data[i + 2].toInt() and 0xFF) shl 16) or ((data[i + 3].toInt() and 0xFF) shl 24)
            advances[k] = (data[i + 4].toInt() and 0xFF) or ((data[i + 5].toInt() and 0xFF) shl 8)
        }
    }

    /** Advance of `cp` in font units, null when the font has no glyph for it. */
    fun advance(cp: Int): Int? {
        var lo = 0
        var hi = codePoints.size - 1
        while (lo <= hi) {
            val mid = (lo + hi) / 2
            val v = codePoints[mid]
            if (v == cp) return advances[mid]
            if (Integer.compareUnsigned(v, cp) < 0) lo = mid + 1 else hi = mid - 1
        }
        return null
    }

    val ascent: Double get() = ascender.toDouble() / unitsPerEm.toDouble()
    val descent: Double get() = Math.abs(descender).toDouble() / unitsPerEm.toDouble()
    val codePointCount: Int get() = codePoints.size

    companion object {
        val stixTwoTextSemiBold: FontMetrics by lazy {
            FontMetrics(
                FontMetricsData.stixTwoTextSemiBoldName, FontMetricsData.stixTwoTextSemiBoldUnitsPerEm,
                FontMetricsData.stixTwoTextSemiBoldAscender, FontMetricsData.stixTwoTextSemiBoldDescender,
                FontMetricsData.stixTwoTextSemiBoldPacked,
            )
        }
        val interMedium: FontMetrics by lazy {
            FontMetrics(
                FontMetricsData.interMediumName, FontMetricsData.interMediumUnitsPerEm, FontMetricsData.interMediumAscender,
                FontMetricsData.interMediumDescender, FontMetricsData.interMediumPacked,
            )
        }
    }
}

/** The generated-cover palette (pinned by the `covers/` fixtures and `pure/cover.json`). */
object CoverPalette {
    data class Entry(val index: Int, val id: String, val name: String, val background: String, val ink: String)

    val entries = listOf(
        Entry(0, "verde", "Verde", "#2F5D50", "#FFFFFF"),
        Entry(1, "terracota", "Terracota", "#B5532F", "#FFFFFF"),
        Entry(2, "azul", "Azul", "#3D5A80", "#FFFFFF"),
        Entry(3, "marino", "Marino", "#1F3B66", "#FFFFFF"),
        Entry(4, "ciruela", "Ciruela", "#6B4C8A", "#FFFFFF"),
        Entry(5, "ocre", "Ocre", "#D9B44A", "#2A2418"),
        Entry(6, "oliva", "Oliva", "#8C8A3E", "#FFFFFF"),
        Entry(7, "topo", "Topo", "#7A6C5D", "#FFFFFF"),
        Entry(8, "grafito", "Grafito", "#3A3A3C", "#FFFFFF"),
        Entry(9, "granate", "Granate", "#8E2C3E", "#FFFFFF"),
    )

    fun entry(id: String): Entry? = entries.firstOrNull { it.id == id }

    /** FNV-1a 32-bit over the UTF-8 bytes of `s` (unsigned, as a Long). */
    fun fnv1a(s: String): Long {
        var h = 0x811C9DC5L
        for (b in s.toByteArray(Charsets.UTF_8)) {
            h = ((h xor (b.toLong() and 0xFF)) * 0x01000193L) and 0xFFFFFFFFL
        }
        return h
    }

    fun automaticIndex(title: String): Int = (fnv1a(TextKey.coverTitleKey(title)) % 10).toInt()

    fun color(title: String, colorId: String?): Entry {
        if (colorId != null) entry(colorId)?.let { return it }
        return entries[automaticIndex(title)]
    }
}

/** The Focus background tint (`pure/tint.json`). */
object FocusTint {
    fun background(hex: String): String {
        val (r, g, b) = parse(hex) ?: return "#2B2A28"
        val mx = maxOf(r, g, b)
        val mn = minOf(r, g, b)
        val l = (mx + mn) / 2
        var h = 0.0
        var s = 0.0
        val d = mx - mn
        if (d > 0) {
            s = if (l > 0.5) d / (2 - mx - mn) else d / (mx + mn)
            h = if (mx == r) (g - b) / d + (if (g < b) 6 else 0) else if (mx == g) (b - r) / d + 2 else (r - g) / d + 4
            h /= 6
        }
        val s2 = minOf(s, 0.45)
        val l2 = minOf(0.30, maxOf(0.14, 0.72 * l))
        val (r2, g2, b2) = hslToRgb(h, s2, l2)
        return String.format("#%02X%02X%02X", channel(r2), channel(g2), channel(b2))
    }

    fun channel(v: Double): Int = roundHalfAway(minOf(1.0, maxOf(0.0, v)) * 255).toInt()

    fun parse(hex: String): Triple<Double, Double, Double>? {
        var s = hex
        if (s.startsWith("#")) s = s.substring(1)
        if (s.length != 6 && s.length != 8) return null
        val v = s.substring(0, 6).toLongOrNull(16) ?: return null
        if (s.substring(0, 6).any { it == '+' || it == '-' }) return null
        return Triple(((v shr 16) and 0xFF) / 255.0, ((v shr 8) and 0xFF) / 255.0, (v and 0xFF) / 255.0)
    }

    fun hslToRgb(h: Double, s: Double, l: Double): Triple<Double, Double, Double> {
        if (s <= 0) return Triple(l, l, l)
        val q = if (l < 0.5) l * (1 + s) else l + s - l * s
        val p = 2 * l - q
        fun hue(t0: Double): Double {
            var t = t0
            if (t < 0) t += 1
            if (t > 1) t -= 1
            if (t < 1.0 / 6) return p + (q - p) * 6 * t
            if (t < 1.0 / 2) return q
            if (t < 2.0 / 3) return p + (q - p) * (2.0 / 3 - t) * 6
            return p
        }
        return Triple(hue(h + 1.0 / 3), hue(h), hue(h - 1.0 / 3))
    }
}

/** Text clusters as the cover layout counts them (D10). */
object CoverClusters {
    fun isMark(cp: Int): Boolean = FileNaming.isMark(cp)

    fun split(s: String): List<String> {
        val out = ArrayList<String>()
        val current = StringBuilder()
        var count = 0
        var joinNext = false
        var regional = 0
        var i = 0
        while (i < s.length) {
            val v = s.codePointAt(i)
            i += Character.charCount(v)
            val extend = isMark(v) || v in 0xFE00..0xFE0F || v in 0xE0100..0xE01EF || v in 0x1F3FB..0x1F3FF || v == 0x200D
            val isRegional = v in 0x1F1E6..0x1F1FF
            if (count == 0) {
                current.appendCodePoint(v); count++
            } else if (extend) {
                current.appendCodePoint(v); count++
            } else if (joinNext) {
                current.appendCodePoint(v); count++
            } else if (isRegional && regional == 1 && count == 1) {
                current.appendCodePoint(v); count++
                regional = 2
                joinNext = false
                continue
            } else {
                out.add(current.toString())
                current.setLength(0)
                current.appendCodePoint(v)
                count = 1
                regional = 0
            }
            joinNext = v == 0x200D
            if (isRegional && count == 1) regional = 1
        }
        if (count > 0) out.add(current.toString())
        return out
    }

    fun isWide(v: Int): Boolean = v in 0x1100..0x115F || v in 0x2E80..0x303E || v in 0x3041..0x33FF || v in 0x3400..0x4DBF ||
        v in 0x4E00..0x9FFF || v in 0xA000..0xA4CF || v in 0xAC00..0xD7A3 || v in 0xF900..0xFAFF || v in 0xFE30..0xFE4F ||
        v in 0xFF00..0xFF60 || v in 0xFFE0..0xFFE6 || v in 0x20000..0x2FFFD || v in 0x30000..0x3FFFD

    fun isEmoji(v: Int): Boolean = v in 0x1F000..0x1FAFF || v in 0x2600..0x27BF
}

/** A generated cover laid out entirely in the core (D10): 1000 × 1500 units, every number rounded to 0.01. */
data class CoverLayout(
    val variant: Variant,
    val colorId: String,
    val automaticColor: Boolean,
    val background: String,
    val ink: String,
    val title: Block,
    val author: Block?,
) {
    enum class Variant(val raw: String) {
        FULL("full"), COMPACT("compact");

        companion object {
            fun forWidth(width: Double): Variant = if (width >= 140) FULL else COMPACT
            fun of(raw: String): Variant? = entries.firstOrNull { it.raw == raw }
        }
    }

    data class Cluster(val text: String, val x: Double)
    data class Line(val text: String, val x: Double, val baseline: Double, val width: Double, val clusters: List<Cluster>)
    data class Block(
        val font: String, val size: Double, val lineHeight: Double, val tracking: Double, val alpha: Double,
        val lines: List<Line>,
    )

    val width = 1000.0
    val height = 1500.0
    val cornerLeft = 8.0
    val cornerRight = 16.0
    val spineWidth = 28.0
    val spineShade = "#0000001F"
    val spineLineWidth = 2.0
    val spineLine = "#FFFFFF1A"

    val json: JsonValue
        get() {
            fun block(b: Block): JsonValue = obj(
                "font" to JsonValue.Str(b.font), "size" to JsonValue.Num(b.size), "lineHeight" to JsonValue.Num(b.lineHeight),
                "tracking" to JsonValue.Num(b.tracking), "alpha" to JsonValue.Num(b.alpha),
                "lines" to arr(b.lines.map { l ->
                    obj(
                        "text" to JsonValue.Str(l.text), "x" to JsonValue.Num(l.x), "baseline" to JsonValue.Num(l.baseline),
                        "width" to JsonValue.Num(l.width),
                        "clusters" to arr(l.clusters.map { obj("text" to JsonValue.Str(it.text), "x" to JsonValue.Num(it.x)) }),
                    )
                }),
            )
            return obj(
                "variant" to JsonValue.Str(variant.raw), "width" to JsonValue.Num(width), "height" to JsonValue.Num(height),
                "color" to JsonValue.Str(colorId), "automaticColor" to JsonValue.Bool(automaticColor),
                "background" to JsonValue.Str(background), "ink" to JsonValue.Str(ink),
                "corners" to obj("left" to JsonValue.Num(cornerLeft), "right" to JsonValue.Num(cornerRight)),
                "spine" to obj(
                    "width" to JsonValue.Num(spineWidth), "shade" to JsonValue.Str(spineShade),
                    "lineWidth" to JsonValue.Num(spineLineWidth), "line" to JsonValue.Str(spineLine),
                ),
                "title" to block(title), "author" to (author?.let(::block) ?: JsonValue.Null),
            )
        }

    companion object {
        const val MARGIN = 100.0
        const val TEXT_WIDTH = 800.0
        const val BOTTOM = 1400.0
        val titleSizesFull = listOf(120.0, 104.0, 92.0, 80.0, 70.0, 62.0, 54.0)
        val titleSizesCompact = listOf(130.0, 115.0, 100.0, 88.0, 76.0, 66.0)
        /** Larger first steps for a title of one or two short words («Ulises», «El mar»; review round 2). */
        val titleBoostFull = listOf(150.0, 135.0)
        val titleBoostCompact = listOf(165.0, 148.0)
        const val BOOST_MAX_CLUSTERS = 8
        const val TITLE_LINE_FACTOR = 1.15
        const val AUTHOR_ALPHA = 0.85
        const val AUTHOR_GAP = 60.0

        val titleFont: FontMetrics get() = FontMetrics.stixTwoTextSemiBold
        val authorFont: FontMetrics get() = FontMetrics.interMedium

        fun units(cluster: String, font: FontMetrics): Double {
            var total = 0
            var k = 0
            var i = 0
            while (i < cluster.length) {
                val u = cluster.codePointAt(i)
                i += Character.charCount(u)
                val a = font.advance(u)
                if (a != null) { total += a; k++; continue }
                if (k == 0) {
                    total += if (CoverClusters.isWide(u) || CoverClusters.isEmoji(u)) font.unitsPerEm
                    else font.advance(0x6F) ?: (font.unitsPerEm / 2)
                }
                k++
            }
            return total.toDouble()
        }

        fun width(clusters: List<String>, font: FontMetrics, size: Double, tracking: Double = 0.0): Double {
            if (clusters.isEmpty()) return 0.0
            val scale = size / font.unitsPerEm.toDouble()
            var sum = 0.0
            for (c in clusters) sum += units(c, font) * scale
            return sum + tracking * (clusters.size - 1).toDouble()
        }

        fun line(clusters: List<String>, font: FontMetrics, size: Double, tracking: Double, baseline: Double): Line {
            val scale = size / font.unitsPerEm.toDouble()
            var x = MARGIN
            val out = ArrayList<Cluster>()
            for ((k, c) in clusters.withIndex()) {
                out.add(Cluster(c, round2(x)))
                x += units(c, font) * scale
                if (k < clusters.size - 1) x += tracking
            }
            return Line(
                clusters.joinToString(""), MARGIN, round2(baseline), round2(width(clusters, font, size, tracking)), out,
            )
        }

        fun make(
            title: String, author: String, showAuthor: Boolean = true, colorId: String? = null, variant: Variant = Variant.FULL,
        ): CoverLayout {
            var titleText = TextKey.collapse(TextKey.nfc(title))
            if (titleText.isEmpty()) titleText = MetadataRules.UNTITLED
            val color = CoverPalette.color(titleText, colorId)
            val automatic = colorId?.let(CoverPalette::entry) == null
            val authorBlock = if (showAuthor) makeAuthor(TextKey.nfc(author), variant) else null
            var titleBottom = BOTTOM
            val first = authorBlock?.lines?.firstOrNull()
            if (authorBlock != null && first != null) {
                titleBottom = first.baseline - authorFont.ascent * authorBlock.size - AUTHOR_GAP
            }
            val titleBlock = makeTitle(titleText, variant, titleBottom)
            return CoverLayout(variant, color.id, automatic, color.background, color.ink, titleBlock, authorBlock)
        }

        fun upper(s: String): String = TextKey.nfc(TextKey.nfc(s).uppercase(java.util.Locale.ROOT))

        fun makeAuthor(raw: String, variant: Variant): Block? {
            val names = AuthorList.split(raw).map(::upper)
            if (names.isEmpty()) return null
            val font = authorFont
            val size = if (variant == Variant.FULL) 58.0 else 85.0
            val tracking = round2((if (variant == Variant.FULL) 0.04 else 0.035) * size)
            val lineHeight = if (variant == Variant.FULL) 72.5 else 106.25
            fun w(c: List<String>) = width(c, font, size, tracking)
            fun fits(text: String) = w(CoverClusters.split(text)) <= TEXT_WIDTH
            fun ellipsize(text: String): String {
                val c = CoverClusters.split(text).toMutableList()
                if (w(c) <= TEXT_WIDTH) return text
                while (c.isNotEmpty() && w(c + "…") > TEXT_WIDTH) c.removeAt(c.size - 1)
                while (c.isNotEmpty() && c.last() == " ") c.removeAt(c.size - 1)
                return c.joinToString("") + "…"
            }
            var lines: List<String>
            val etAl = " · ET AL."
            if (variant == Variant.COMPACT) {
                // Never a name cut mid-word when a shorter form fits (Swift, «Compact cover authors»).
                fun shortest(name: String): String {
                    val s = AuthorList.surname(name)
                    if (fits(s)) return s
                    return if (AuthorList.isCorporate(s)) s else AuthorList.words(s).lastOrNull() ?: s
                }
                val weak = setOf("·", "OF", "THE", "FOR", "DE", "DEL", "LA", "LAS", "LOS", "Y", "&", "AND")
                fun wordEllipsize(text: String): String {
                    if (fits(text)) return text
                    val words = AuthorList.words(text).toMutableList()
                    while (words.size > 1) {
                        words.removeAt(words.size - 1)
                        while (words.size > 1 && words.last() in weak) words.removeAt(words.size - 1)
                        val candidate = words.joinToString(" ") + "…"
                        if (fits(candidate)) return candidate
                    }
                    return ellipsize(text)
                }
                if (names.size == 1) {
                    lines = listOf(wordEllipsize(if (fits(names[0])) names[0] else shortest(names[0])))
                } else {
                    val surnames = names.map(AuthorList::surname)
                    val short = names.map(::shortest)
                    var text = if (names.size >= 4) surnames[0] + " ET AL." else surnames.joinToString(" · ")
                    if (!fits(text) && names.size < 4 && fits(short.joinToString(" · "))) text = short.joinToString(" · ")
                    if (!fits(text)) {
                        var keep = if (names.size >= 4) 1 else names.size - 1
                        text = short.subList(0, keep).joinToString(" · ") + " ET AL."
                        while (keep > 1 && !fits(text)) { keep--; text = short.subList(0, keep).joinToString(" · ") + " ET AL." }
                        if (!fits(text)) text = short[0]
                    }
                    lines = listOf(wordEllipsize(text))
                }
            } else if (names.size == 1) {
                val words = AuthorList.words(names[0])
                var first = ""
                var idx = 0
                while (idx < words.size) {
                    val word = words[idx]
                    val candidate = if (first.isEmpty()) word else "$first $word"
                    if (fits(candidate) || first.isEmpty()) { first = candidate; idx++ } else break
                }
                val l = mutableListOf(ellipsize(first))
                if (idx < words.size) l.add(ellipsize(words.subList(idx, words.size).joinToString(" ")))
                lines = l
            } else if (names.size == 2) {
                lines = names.map(::ellipsize)
            } else {
                val surnames = names.map(AuthorList::surname)
                var idx = 0
                val built = ArrayList<String>()
                while (idx < surnames.size && built.size < 2) {
                    var line = surnames[idx]
                    idx++
                    while (idx < surnames.size && fits(line + " · " + surnames[idx])) {
                        line += " · " + surnames[idx]
                        idx++
                    }
                    built.add(line)
                }
                if (idx < surnames.size && built.isNotEmpty()) {
                    var last = built.removeAt(built.size - 1)
                    val parts = last.split(" · ").toMutableList()
                    last = parts.joinToString(" · ") + etAl
                    while (parts.size > 1 && !fits(last)) {
                        parts.removeAt(parts.size - 1)
                        last = parts.joinToString(" · ") + etAl
                    }
                    built.add(last)
                }
                lines = built.map(::ellipsize)
            }
            val lastBaseline = BOTTOM - font.descent * size
            val n = lines.size
            val out = lines.mapIndexed { k, text ->
                line(CoverClusters.split(text), font, size, tracking, lastBaseline - (n - 1 - k).toDouble() * lineHeight)
            }
            return Block(font.name, size, lineHeight, tracking, AUTHOR_ALPHA, out)
        }

        class Segment(val clusters: List<String>, var spaceAfter: Boolean)

        private fun wideCluster(c: String): Boolean = c.isNotEmpty() && CoverClusters.isWide(c.codePointAt(0))

        fun segments(text: String): List<Segment> {
            val clusters = CoverClusters.split(text)
            val out = ArrayList<Segment>()
            var cur = ArrayList<String>()
            for (c in clusters) {
                if (c == " ") {
                    if (cur.isNotEmpty()) { out.add(Segment(cur, true)); cur = ArrayList() }
                    else if (out.isNotEmpty()) out.last().spaceAfter = true
                    continue
                }
                if (wideCluster(c) && cur.isNotEmpty()) { out.add(Segment(cur, false)); cur = ArrayList() }
                cur.add(c)
                if (c == "-" || c == "–" || c == "—" || c == "/" || wideCluster(c)) { out.add(Segment(cur, false)); cur = ArrayList() }
            }
            if (cur.isNotEmpty()) out.add(Segment(cur, false))
            // A dash between spaces stays at the end of the line before it (Swift).
            val glued = ArrayList<Segment>()
            for (seg in out) {
                val prev = glued.lastOrNull()
                if (seg.clusters.size == 1 && seg.clusters[0] in setOf("-", "–", "—") && prev != null && prev.spaceAfter) {
                    glued[glued.size - 1] = Segment(prev.clusters + " " + seg.clusters, seg.spaceAfter)
                } else {
                    glued.add(seg)
                }
            }
            return glued
        }

        fun wrap(segs: List<Segment>, font: FontMetrics, size: Double): Pair<List<List<String>>, Boolean> {
            val lines = ArrayList<List<String>>()
            var cur: List<String> = emptyList()
            var pendingSpace = false
            var overflow = false
            for (s in segs) {
                val candidate = if (cur.isEmpty()) s.clusters else cur + (if (pendingSpace) listOf(" ") else emptyList()) + s.clusters
                if (cur.isEmpty() || width(candidate, font, size) <= TEXT_WIDTH) {
                    cur = candidate
                } else {
                    lines.add(cur)
                    cur = s.clusters
                }
                if (width(s.clusters, font, size) > TEXT_WIDTH) overflow = true
                pendingSpace = s.spaceAfter
            }
            if (cur.isNotEmpty()) lines.add(cur)
            return lines to overflow
        }

        fun maxLines(size: Double, variant: Variant, bottomLimit: Double, font: FontMetrics): Int {
            val cap = if (variant == Variant.FULL) 5 else 4
            val lh = TITLE_LINE_FACTOR * size
            var m = 1
            while (m < cap && MARGIN + font.ascent * size + m.toDouble() * lh + font.descent * size <= bottomLimit) m++
            return m
        }

        fun makeTitle(text: String, variant: Variant, bottomLimit: Double): Block {
            val font = titleFont
            val segs = segments(text)
            val short = segs.size <= 2 && segs.all { it.clusters.size <= BOOST_MAX_CLUSTERS }
            val sizes = (if (short) (if (variant == Variant.FULL) titleBoostFull else titleBoostCompact) else emptyList()) +
                (if (variant == Variant.FULL) titleSizesFull else titleSizesCompact)
            var chosen: Pair<Double, List<List<String>>>? = null
            // A one-short-word line looks orphaned: the largest size without one, else the largest that fits (Swift).
            fun hasOrphan(lines: List<List<String>>) = lines.size > 1 && lines.any { it.size <= 3 && !it.contains(" ") }
            var firstFit: Pair<Double, List<List<String>>>? = null
            for (size in sizes) {
                val (lines, overflow) = wrap(segs, font, size)
                if (!overflow && lines.size <= maxLines(size, variant, bottomLimit, font)) {
                    if (firstFit == null) firstFit = size to lines
                    if (!hasOrphan(lines)) { chosen = size to lines; break }
                }
            }
            if (chosen == null) chosen = firstFit
            // Long words break at the last Spanish syllable boundary that fits; with `syllablesOnly` false, at the
            // last cluster that fits when no boundary does (Swift). null when `syllablesOnly` and a word cannot.
            fun breakWords(size: Double, syllablesOnly: Boolean): List<Segment>? {
                val broken = ArrayList<Segment>()
                for (s in segs) {
                    var rest = s.clusters
                    var allowed = SpanishHyphenation.breaks(s.clusters)
                    var offset = 0
                    while (width(rest, font, size) > TEXT_WIDTH && rest.size > 3) {
                        val fitting = allowed.map { it - offset }.filter { it >= 3 && it < rest.size }
                            .lastOrNull { width(rest.subList(0, it) + "-", font, size) <= TEXT_WIDTH }
                        var k: Int
                        if (fitting != null) {
                            k = fitting
                        } else {
                            if (syllablesOnly) return null
                            k = rest.size - 1
                            while (k > 3 && width(rest.subList(0, k) + "-", font, size) > TEXT_WIDTH) k--
                        }
                        broken.add(Segment(rest.subList(0, k) + "-", false))
                        rest = rest.subList(k, rest.size)
                        offset += k
                        val o = offset
                        allowed = allowed.filter { it > o }
                    }
                    broken.add(Segment(rest, s.spaceAfter))
                }
                return broken
            }
            for (syllablesOnly in listOf(true, false)) {
                if (chosen != null) break
                for (size in sizes) {
                    val broken = breakWords(size, syllablesOnly) ?: continue
                    val lines = wrap(broken, font, size).first
                    if (lines.size <= maxLines(size, variant, bottomLimit, font)) { chosen = size to lines; break }
                }
            }
            if (chosen == null) {
                val size = sizes.last()
                val limit = maxLines(size, variant, bottomLimit, font)
                val broken = breakWords(size, false)!!
                var lines = wrap(broken, font, size).first
                if (lines.size > limit) {
                    val kept = lines.take(limit).toMutableList()
                    val last = kept[limit - 1].toMutableList()
                    while (last.isNotEmpty() && width(last + "…", font, size) > TEXT_WIDTH) last.removeAt(last.size - 1)
                    while (last.isNotEmpty() && last.last() in setOf(" ", ",", ".", ";", ":")) last.removeAt(last.size - 1)
                    kept[limit - 1] = last + "…"
                    lines = kept
                }
                chosen = size to lines
            }
            val (size, lines) = chosen
            val lh = round2(TITLE_LINE_FACTOR * size)
            val first = MARGIN + font.ascent * size
            val out = lines.mapIndexed { k, c -> line(c, font, size, 0.0, first + k.toDouble() * TITLE_LINE_FACTOR * size) }
            return Block(font.name, size, lh, 0.0, 1.0, out)
        }
    }
}
