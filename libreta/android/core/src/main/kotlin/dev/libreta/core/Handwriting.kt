package dev.libreta.core

import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.sqrt

/**
 * The shared geometry of «Escritura a texto» (docs/SPEC.md "Escritura a texto"): a line-for-line port of LibretaCore
 * `HandwritingLayout` (Sources/LibretaCore/Handwriting/HandwritingLayout.swift), pinned by `conformance/handwriting/`.
 * Grouping of strokes into lines and words, reading order, baseline and x-height, the font size, position and frame of
 * the text that replaces the ink (snapped to ruled lines), when the pen starts a new line or region, insertion into an
 * existing text box, and the scratch-out / vertical-bar gestures over typed text. Recognition (ML Kit Digital Ink) is
 * the app's; everything here is pure and deterministic. Thresholds: docs/CORE_API.md "Handwriting".
 */
object HandwritingLayout {
    /** One handwritten line: its strokes in reading order (left to right), grouped in words. */
    data class Line(val strokeIds: List<String>, val words: List<List<String>>, val bounds: Rect, val baseline: Double, val xHeight: Double)

    /** Where converted text goes: the left edge, the first baseline and the font size. */
    data class Placement(val x: Double, val baseline: Double, val size: Double)

    /** A stroke's centerline points (null for text, images, highlighter ink and unreadable blobs). */
    fun inkPoints(e: Element): List<StrokePoint>? {
        val c = e.content as? ElementContent.Stroke ?: return null
        if (c.style.tool == InkTool.HIGHLIGHTER) return null
        val pts = runCatching { StrokeBlob.decode(c.blob).points }.getOrNull() ?: return null
        return pts.takeIf { it.isNotEmpty() }
    }

    /** Bounds of points (no pen width). */
    fun pointBounds(pts: List<StrokePoint>): Rect {
        var x0 = Double.POSITIVE_INFINITY
        var y0 = Double.POSITIVE_INFINITY
        var x1 = Double.NEGATIVE_INFINITY
        var y1 = Double.NEGATIVE_INFINITY
        for (p in pts) { x0 = swiftMin(x0, p.x); y0 = swiftMin(y0, p.y); x1 = swiftMax(x1, p.x); y1 = swiftMax(y1, p.y) }
        if (!(x0 <= x1 && y0 <= y1)) return Rect(0.0, 0.0, 0.0, 0.0)
        return Rect(x0, y0, x1 - x0, y1 - y0)
    }

    // MARK: Line metrics

    /** At most this many resampled heights per [metrics] call (longer ink is resampled more coarsely). */
    internal const val MAX_METRIC_SAMPLES = 200_000
    /** At most this many histogram bins (taller ink uses wider bins). */
    internal const val MAX_METRIC_BINS = 100_000

    /**
     * Baseline and x-height of handwriting from its points: the densest horizontal band of the ink, resampled every
     * 0.5 pt of arc length, binned in 0.5 pt rows smoothed over 5 rows; the band keeps the rows above 35 % of the peak.
     */
    fun metrics(pts: List<StrokePoint>): Pair<Double, Double> {
        val first = pts.firstOrNull() ?: return 0.0 to 0.0
        var length = 0.0
        for (i in 1 until pts.size) length += hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y)
        val step = swiftMax(0.5, length / MAX_METRIC_SAMPLES)
        val ys = ArrayList<Double>().apply { add(first.y) }
        for (i in 1 until pts.size) {
            val a = pts[i - 1]
            val b = pts[i]
            val d = hypot(b.x - a.x, b.y - a.y)
            val n = ceil(d / step).toInt()
            if (n > 0) for (k in 1..n) ys.add(a.y + (b.y - a.y) * k.toDouble() / n.toDouble())
        }
        var lo = ys[0]
        var hi = ys[0]
        for (y in ys) { lo = swiftMin(lo, y); hi = swiftMax(hi, y) }
        val bin = swiftMax(0.5, (hi - lo) / (MAX_METRIC_BINS - 1))
        val n = floor((hi - lo) / bin).toInt() + 1
        if (n <= 6) return hi to swiftMax(hi - lo, 1.0)
        val hist = DoubleArray(n)
        for (y in ys) hist[minOf(n - 1, ((y - lo) / bin).toInt())] += 1.0
        val smooth = DoubleArray(n)
        for (i in 0 until n) {
            val a = maxOf(0, i - 2)
            val z = minOf(n - 1, i + 2)
            var s = 0.0
            for (j in a..z) s += hist[j]
            smooth[i] = s / (z - a + 1)
        }
        var peak = 0
        for (i in 0 until n) if (smooth[i] > smooth[peak]) peak = i
        val threshold = 0.35 * smooth[peak]
        var a = peak
        var z = peak
        while (a > 0 && smooth[a - 1] >= threshold) a--
        while (z < n - 1 && smooth[z + 1] >= threshold) z++
        val baseline = swiftMin(hi, lo + (z + 1) * bin - 2 * bin)
        val xHeight = swiftMax(1.0, (z + 1 - a) * bin - 4 * bin)
        return baseline to xHeight
    }

    // MARK: Grouping

    private class Ink(val id: String, val pts: List<StrokePoint>, val b: Rect)

    /**
     * Groups ink strokes (highlighter, text and images ignored) into lines, top to bottom (by baseline, then left
     * edge); inside a line strokes go left to right (ties by id) and split into words at gaps wider than 0.6 × the
     * x-height. Small strokes (largest side under 0.45 × the median stroke's) join the closest line body.
     */
    fun lines(elements: List<Element>): List<Line> {
        val ink = elements.mapNotNull { e -> inkPoints(e)?.let { Ink(e.id, it, pointBounds(it)) } }
        if (ink.isEmpty()) return emptyList()
        val sizes = ink.map { swiftMax(it.b.w, it.b.h) }.sorted()
        val median = sizes[sizes.size / 2]
        fun isSmall(r: Rect) = swiftMax(r.w, r.h) < 0.45 * median
        // Straight flat strokes (bars) attached to a letter stroke are marks too (Swift `lines`, review round 5).
        val bar = ink.map { i ->
            if (isSmall(i.b) || !(i.b.h <= 0.25 * i.b.w)) return@map false
            var length = 0.0
            for (k in 1 until maxOf(1, i.pts.size)) {
                val dx = i.pts[k].x - i.pts[k - 1].x
                val dy = i.pts[k].y - i.pts[k - 1].y
                length += sqrt(dx * dx + dy * dy)
            }
            length <= 1.3 * sqrt(i.b.w * i.b.w + i.b.h * i.b.h)
        }
        val stems = ink.indices.filter { !isSmall(ink[it].b) && !bar[it] }.map { ink[it].b }
        val mark = BooleanArray(ink.size) { k ->
            if (isSmall(ink[k].b)) return@BooleanArray true
            if (!bar[k]) return@BooleanArray false
            val f = ink[k].b
            stems.any { s ->
                val tol = 0.15 * s.h
                val gap = swiftMax(swiftMax(0.0, s.minX - f.maxX), f.minX - s.maxX)
                f.minY >= s.minY - tol && f.maxY <= s.maxY + tol && gap <= 0.5 * s.h
            }
        }
        val markIds = java.util.IdentityHashMap<Ink, Boolean>().also { m -> ink.forEachIndexed { k, i -> m[i] = mark[k] } }
        val main = ink.filterIndexed { k, _ -> !mark[k] }
        val small = ink.filterIndexed { k, _ -> mark[k] }
        val bodies = main.ifEmpty { ink }

        val order = bodies.indices.sortedWith { i, j ->
            val ma = bodies[i].b.y + bodies[i].b.h / 2
            val mb = bodies[j].b.y + bodies[j].b.h / 2
            when {
                ma != mb -> if (ma < mb) -1 else 1
                bodies[i].id != bodies[j].id -> utf16Compare(bodies[i].id, bodies[j].id)
                else -> i.compareTo(j)
            }
        }
        val groups = ArrayList<ArrayList<Int>>()
        val ranges = ArrayList<DoubleArray>()
        for (i in order) {
            val b = bodies[i].b
            val joined = ArrayList<Int>()
            for ((g, r) in ranges.withIndex()) {
                val overlap = swiftMin(r[1], b.maxY) - swiftMax(r[0], b.minY)
                if (overlap >= 0.5 * swiftMax(1.0, swiftMin(r[1] - r[0], b.h))) joined.add(g)
            }
            if (joined.isEmpty()) {
                groups.add(arrayListOf(i)); ranges.add(doubleArrayOf(b.minY, b.maxY))
            } else {
                val target = joined[0]
                groups[target].add(i)
                ranges[target] = doubleArrayOf(swiftMin(ranges[target][0], b.minY), swiftMax(ranges[target][1], b.maxY))
                for (g in joined.drop(1).reversed()) {
                    groups[target].addAll(groups[g])
                    ranges[target] = doubleArrayOf(swiftMin(ranges[target][0], ranges[g][0]), swiftMax(ranges[target][1], ranges[g][1]))
                    groups.removeAt(g); ranges.removeAt(g)
                }
            }
        }
        val members = groups.map { g -> ArrayList(g.map { bodies[it] }) }
        if (main.isNotEmpty()) {
            val bodyBounds = members.map { m -> m.drop(1).fold(m[0].b) { acc, x -> acc.union(x.b) } }
            for (s in small) {
                var best = 0
                var bestDistance = Double.POSITIVE_INFINITY
                for ((k, b) in bodyBounds.withIndex()) {
                    val dx = swiftMax(swiftMax(0.0, b.minX - s.b.maxX), s.b.minX - b.maxX)
                    val dy = swiftMax(swiftMax(0.0, b.minY - s.b.maxY), s.b.minY - b.maxY)
                    val d = dx * 4 + dy
                    if (d < bestDistance) { bestDistance = d; best = k }
                }
                members[best].add(s)
            }
        }
        val out = ArrayList<Line>()
        for (m in members) {
            val sorted = m.sortedWith { p, q ->
                if (p.b.minX != q.b.minX) (if (p.b.minX < q.b.minX) -1 else 1) else utf16Compare(p.id, q.id)
            }
            val bodyPts = sorted.filter { markIds[it] != true || main.isEmpty() }.flatMap { it.pts }
            val (baseline, xHeight) = metrics(bodyPts.ifEmpty { sorted.flatMap { it.pts } })
            val words = ArrayList<ArrayList<String>>()
            var reach = Double.NEGATIVE_INFINITY
            for (s in sorted) {
                if (words.isEmpty() || s.b.minX - reach > 0.6 * xHeight) words.add(arrayListOf(s.id)) else words.last().add(s.id)
                reach = swiftMax(reach, s.b.maxX)
            }
            val bounds = sorted.drop(1).fold(sorted[0].b) { acc, x -> acc.union(x.b) }
            out.add(Line(sorted.map { it.id }, words, bounds, baseline, xHeight))
        }
        return out.sortedWith { p, q ->
            when {
                p.baseline != q.baseline -> if (p.baseline < q.baseline) -1 else 1
                p.bounds.minX != q.bounds.minX -> if (p.bounds.minX < q.bounds.minX) -1 else 1
                else -> utf16Compare(p.strokeIds.firstOrNull() ?: "", q.strokeIds.firstOrNull() ?: "")
            }
        }
    }

    private fun utf16Compare(a: String, b: String): Int = a.compareTo(b)

    // MARK: Placement

    /** Font size steps of converted text. */
    val sizeSteps = listOf(10.0, 12.0, 14.0, 17.0, 20.0, 24.0, 28.0, 34.0, 40.0, 48.0)
    /** x-height of the text font per point of size (the system font's is ≈ 0.53 em). */
    const val X_HEIGHT_RATIO = 0.53

    /** The size step whose x-height is closest to the handwriting's (the smaller step on a tie). */
    fun fontSize(xHeight: Double): Double {
        val target = xHeight / X_HEIGHT_RATIO
        var best = sizeSteps[0]
        for (s in sizeSteps.drop(1)) if (abs(s - target) < abs(best - target)) best = s
        return best
    }

    /** Ruled papers: the rule closest to `baseline` when within one rule spacing of it; otherwise `baseline`. */
    fun snappedBaseline(baseline: Double, paper: PaperSpec): Double {
        val spacing = PaperGeometry.ruleSpacing(paper.template) ?: return baseline
        var nearest: Double? = null
        for (line in PaperGeometry.layout(paper).lines) {
            if (line.role != PaperLineRole.RULE) continue
            if (nearest == null || abs(line.from.y - baseline) < abs(nearest - baseline)) nearest = line.from.y
        }
        if (nearest == null || abs(nearest - baseline) > spacing * PaperGeometry.POINTS_PER_MILLIMETER) return baseline
        return nearest
    }

    /** Left edge of the ink, first baseline (snapped on ruled paper), size from the median x-height; null without lines. */
    fun placement(lines: List<Line>, paper: PaperSpec): Placement? {
        val first = lines.firstOrNull() ?: return null
        var x = first.bounds.minX
        for (l in lines) x = swiftMin(x, l.bounds.minX)
        val xh = lines.map { it.xHeight }.sorted()[lines.size / 2]
        return Placement(x, snappedBaseline(first.baseline, paper), fontSize(xh))
    }

    /** [placement], or without lines the ink's bottom-left corner at 14 pt. */
    fun placement(lines: List<Line>, paper: PaperSpec, inkBounds: Rect): Placement =
        placement(lines, paper) ?: Placement(inkBounds.minX, inkBounds.maxY, 14.0)

    /** The text element that replaces handwriting («Texto simple», the placement's size, the paper's default ink). */
    fun convertedText(text: String, placement: Placement, paper: PaperSpec): TextData = TextData.of(
        Rect(placement.x, placement.baseline - placement.size, 120.0, placement.size * 1.4), text, TextMode.PLAIN,
        size = placement.size, color = PaperPalette.colors(paper.color).defaultInk.hexRGB + "FF",
    )

    /** The frame of converted text from the platform's measurements (LibretaCore `textFrame`). */
    fun textFrame(placement: Placement, inkBounds: Rect, paper: PaperSpec, textWidth: Double, firstBaselineOffset: Double, keepInk: Boolean): Rect {
        val x = swiftMin(swiftMax(0.0, placement.x), swiftMax(0.0, paper.width - 60))
        val w = swiftMin(swiftMax(swiftMax(textWidth + 4, inkBounds.w), 60.0), swiftMax(60.0, paper.width - x - 4))
        var y = if (keepInk) inkBounds.maxY + 6 else placement.baseline - firstBaselineOffset
        y = swiftMin(swiftMax(0.0, y), swiftMax(0.0, paper.height - placement.size * 1.4))
        return Rect(x, y, w, placement.size * 1.4)
    }

    // MARK: Pen moves

    /** True when a stroke starting at `point` begins a new line or another region of the page. */
    fun startsNewRegion(pending: Rect, baseline: Double, xHeight: Double, point: Point): Boolean {
        val xh = swiftMax(xHeight, 2.0)
        if (point.y > baseline + 1.6 * xh) return true
        if (point.y < pending.minY - 2.5 * xh) return true
        if (point.x > pending.maxX + 8 * xh || point.x < pending.minX - 8 * xh) return true
        return false
    }

    // MARK: Gestures over typed text

    sealed class Gesture {
        /** Back-and-forth scribble: deletes the typed words under it. */
        data class ScratchOut(val rect: Rect) : Gesture()
        /** A short vertical line: splits a word in two, or joins two words. */
        data class VerticalBar(val x: Double, val minY: Double, val maxY: Double) : Gesture()
    }

    /** Recognizes the gesture strokes of the mode (null for ordinary writing). */
    fun gesture(pts: List<StrokePoint>): Gesture? {
        if (pts.size < 4) return null
        val b = pointBounds(pts)
        var length = 0.0
        for (i in 1 until pts.size) length += hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y)
        val passes = reversalSpans(pts.map { it.x }, 1.5).count { it >= 0.6 * b.w }
        if (passes >= 4 && b.w >= 8 && length >= 3.5 * b.w && b.h <= 0.8 * b.w) return Gesture.ScratchOut(b)
        if (b.h >= 8 && b.w <= 0.25 * b.h && length <= 1.3 * hypot(b.w, b.h)) return Gesture.VerticalBar(b.x + b.w / 2, b.minY, b.maxY)
        return null
    }

    /** Extents of the back-and-forth swings of a sequence of values (ignoring wiggles under `hysteresis`). */
    fun reversalSpans(values: List<Double>, hysteresis: Double): List<Double> {
        val first = values.firstOrNull() ?: return emptyList()
        var start = first
        var extreme = first
        var direction = 0
        val spans = ArrayList<Double>()
        for (i in 1 until values.size) {
            val v = values[i]
            when (direction) {
                0 -> if (v > start + hysteresis) { direction = 1; extreme = v } else if (v < start - hysteresis) { direction = -1; extreme = v }
                1 -> if (v > extreme) extreme = v else if (v < extreme - hysteresis) {
                    spans.add(extreme - start); start = extreme; extreme = v; direction = -1
                }
                else -> if (v < extreme) extreme = v else if (v > extreme + hysteresis) {
                    spans.add(start - extreme); start = extreme; extreme = v; direction = 1
                }
            }
        }
        if (direction != 0) spans.add(abs(extreme - start))
        return spans
    }

    /** A laid-out character of a text box: its UTF-16 range [start, end) in the text and its box (page points). */
    data class CharBox(val start: Int, val end: Int, val rect: Rect, val isSpace: Boolean)

    /**
     * Text after a scratch-out over `boxes` of `text`: the words with at least half their width inside the scratch
     * (and overlapping it vertically) are removed with one space next to them. null when no word is hit.
     */
    fun scratchingOut(scratch: Rect, text: String, boxes: List<CharBox>): String? {
        class Word(val start: Int, val end: Int, val rect: Rect)
        val words = ArrayList<Word>()
        for (c in boxes) {
            if (c.isSpace) continue
            val last = words.lastOrNull()
            if (last != null && last.end == c.start &&
                abs((last.rect.y + last.rect.h / 2) - (c.rect.y + c.rect.h / 2)) < swiftMax(2.0, c.rect.h * 0.5)
            ) {
                words[words.size - 1] = Word(last.start, c.end, last.rect.union(c.rect))
            } else {
                words.add(Word(c.start, c.end, c.rect))
            }
        }
        val hit = words.filter { w ->
            val inside = swiftMin(w.rect.maxX, scratch.maxX) - swiftMax(w.rect.minX, scratch.minX)
            val vertical = swiftMin(w.rect.maxY, scratch.maxY) - swiftMax(w.rect.minY, scratch.minY)
            inside >= 0.5 * w.rect.w && vertical > 0 && w.start >= 0 && w.end <= text.length && w.start < w.end
        }
        if (hit.isEmpty()) return null
        val out = StringBuilder(text)
        for (w in hit.sortedByDescending { it.start }) {
            var s = w.start
            var e = w.end
            if (e > out.length) continue
            if (e < out.length && out[e] == ' ') e++ else if (s > 0 && out[s - 1] == ' ') s--
            out.delete(s, e)
        }
        return out.toString()
    }

    /**
     * Text after a vertical bar at `x` across a line of `boxes`: over a space it removes the spaces there (join);
     * between two letters of a word it inserts a space (split). null when the bar is not over the text.
     */
    fun splittingOrJoining(x: Double, minY: Double, maxY: Double, text: String, boxes: List<CharBox>): String? {
        val onLine = boxes.filter {
            swiftMin(it.rect.maxY, maxY) - swiftMax(it.rect.minY, minY) >= 0.5 * it.rect.h && it.start >= 0 && it.end <= text.length
        }
        var lineHeight: Double? = null
        for (c in onLine) lineHeight = if (lineHeight == null) c.rect.h else swiftMax(lineHeight, c.rect.h)
        if (lineHeight == null || maxY - minY > 3 * lineHeight) return null
        val ns = StringBuilder(text)
        onLine.firstOrNull { it.isSpace && it.rect.minX - 1 <= x && x <= it.rect.maxX + 1 }?.let { space ->
            var start = space.start
            var end = space.end
            while (start > 0 && ns[start - 1] == ' ') start--
            while (end < ns.length && ns[end] == ' ') end++
            ns.delete(start, end)
            return ns.toString()
        }
        val letters = onLine.filter { !it.isSpace }.withIndex().sortedWith { p, q ->
            if (p.value.rect.minX != q.value.rect.minX) (if (p.value.rect.minX < q.value.rect.minX) -1 else 1) else p.index.compareTo(q.index)
        }.map { it.value }
        var bestIndex = -1
        var bestDistance = Double.POSITIVE_INFINITY
        for (i in 1 until letters.size) {
            val a = letters[i - 1]
            val b = letters[i]
            if (a.end != b.start) continue
            val boundary = (a.rect.maxX + b.rect.minX) / 2
            val d = abs(boundary - x)
            if (d <= swiftMax(2.0, a.rect.w * 0.6) && d < bestDistance) { bestIndex = b.start; bestDistance = d }
        }
        if (bestIndex < 0) return null
        ns.insert(bestIndex, ' ')
        return ns.toString()
    }

    // MARK: Writing into a text box

    /** The character boundary (UTF-16 offset) closest to `point` on the line of `boxes` closest to it; null without boxes. */
    fun insertionIndex(point: Point, boxes: List<CharBox>): Int? {
        var line = boxes.firstOrNull() ?: return null
        for (c in boxes.drop(1)) {
            if (abs(c.rect.y + c.rect.h / 2 - point.y) < abs(line.rect.y + line.rect.h / 2 - point.y)) line = c
        }
        val lineMid = line.rect.y + line.rect.h / 2
        val onLine = boxes.filter { abs(it.rect.y + it.rect.h / 2 - lineMid) < 0.5 }
        val last = onLine.last()
        var bestIndex = last.end
        var bestDistance = abs(last.rect.maxX - point.x)
        for (c in onLine) {
            val d = abs(c.rect.minX - point.x)
            if (d < bestDistance) { bestIndex = c.start; bestDistance = d }
        }
        return bestIndex
    }

    /** The box's text after inserting recognized `text` at `index` (UTF-16, clamped; null = the end), spaced and escaped. */
    fun inserting(text: String, source: String, mode: TextMode, index: Int?): String {
        val at = (index ?: source.length).coerceIn(0, source.length)
        var piece = if (mode == TextMode.PLAIN) text else escapingMarkdown(text)
        fun isGap(c: Char?) = c == null || c == ' ' || c == '\n'
        if (!isGap(if (at > 0) source[at - 1] else null)) piece = " $piece"
        if (!isGap(if (at < source.length) source[at] else null)) piece += " "
        return source.substring(0, at) + piece + source.substring(at)
    }

    // MARK: Text

    /**
     * Recognized text inserted into a Markdown box: inline markers (`\ ` * _ ~ $ [ ] |`) escaped everywhere; block
     * markers (`#`, `>`, `-`, `+`, `1.`, `1)`) only at the start of a line (after its spaces). Lines split at U+000A.
     */
    fun escapingMarkdown(s: String): String {
        val out = StringBuilder()
        var lineStart = true
        var i = 0
        while (i < s.length) {
            if (lineStart) {
                lineStart = false
                while (i < s.length && s[i] == ' ') { out.append(' '); i++ }
                if (i < s.length && "#>-+".indexOf(s[i]) >= 0) {
                    out.append('\\')
                } else {
                    var j = i
                    while (j < s.length && s[j] in '0'..'9') j++
                    if (j > i && j < s.length && (s[j] == '.' || s[j] == ')')) {
                        out.append(s, i, j).append('\\')
                        i = j
                    }
                }
                continue
            }
            val c = s[i++]
            if ("\\`*_~$[]|".indexOf(c) >= 0) out.append('\\')
            out.append(c)
            if (c == '\n') lineStart = true
        }
        return out.toString()
    }

    /**
     * Character accuracy of `recognized` against `expected` (CA7 asks for ≥ 0.9): 1 − edit distance / length of
     * `expected`, both lowercased, without accents (NFD, nonspacing marks removed), runs of ASCII whitespace as one
     * space, trimmed; in UTF-16 units.
     */
    fun characterAccuracy(recognized: String, expected: String): Double {
        fun norm(s: String): String {
            val folded = java.text.Normalizer.normalize(s.lowercase(java.util.Locale.ROOT), java.text.Normalizer.Form.NFD)
            val sb = StringBuilder()
            var k = 0
            while (k < folded.length) {
                val cp = folded.codePointAt(k)
                if (Character.getType(cp) != Character.NON_SPACING_MARK.toInt()) sb.appendCodePoint(cp)
                k += Character.charCount(cp)
            }
            return sb.split(' ', '\t', '\n', '\u000B', '\u000C', '\r').filter { it.isNotEmpty() }.joinToString(" ")
        }
        val a = norm(recognized)
        val b = norm(expected)
        if (b.isEmpty()) return if (a.isEmpty()) 1.0 else 0.0
        val row = IntArray(a.length + 1) { it }
        for ((j, cb) in b.withIndex()) {
            var prev = row[0]
            row[0] = j + 1
            for ((i, ca) in a.withIndex()) {
                val cur = row[i + 1]
                row[i + 1] = minOf(row[i + 1] + 1, row[i] + 1, prev + if (ca == cb) 0 else 1)
                prev = cur
            }
        }
        return swiftMax(0.0, 1 - row[a.length].toDouble() / b.length)
    }

    /** `strokeIds`: at least one, no repeats, every one a live stroke of `pageId` (else `invalid`). */
    internal fun checkInk(strokeIds: List<String>, pageId: String, store: LibretaStore) {
        if (strokeIds.isEmpty()) throw LibretaException.invalid("No hay escritura que convertir")
        if (strokeIds.toSet().size != strokeIds.size) throw LibretaException.invalid("Hay trazos repetidos")
        for (id in strokeIds) {
            val e = store.requireElement(id)
            if (e.pageId != pageId || e.kind != ElementKind.STROKE) {
                throw LibretaException.invalid("Solo se puede convertir la escritura de esta página")
            }
        }
    }
}

/**
 * «Escritura a texto» / «Convertir a texto» (LibretaCore `replaceInkWithText`): removes the handwriting (unless
 * `keepInk`) and adds `text` in its place in the z order (on top with `keepInk`), as ONE `edit-text` operation.
 */
fun OperationLog.replaceInkWithText(strokeIds: List<String>, text: TextData, pageId: String, keepInk: Boolean = false): Element =
    perform(OperationKind.EDIT_TEXT) {
        HandwritingLayout.checkInk(strokeIds, pageId, store)
        if (Unicode.trimSpacesAndNewlines(text.markdown).isEmpty()) throw LibretaException.invalid("No se reconoció ningún texto")
        if (keepInk) store.addElements(listOf(ElementContent.Text(text)), pageId)[0]
        else store.replaceElements(strokeIds, listOf(ElementContent.Text(text)), pageId)[0]
    }.value

/** Writing into an existing text box (LibretaCore `insertHandwriting`): removes the ink and stores the box, ONE `edit-text` operation. */
fun OperationLog.insertHandwriting(strokeIds: List<String>, textElement: Element): Element =
    perform(OperationKind.EDIT_TEXT) {
        if (textElement.content !is ElementContent.Text) throw LibretaException.invalid("La escritura solo se puede añadir a un cuadro de texto")
        val current = store.requireElement(textElement.id)
        if (current.pageId != textElement.pageId || current.kind != ElementKind.TEXT) {
            throw LibretaException.invalid("La escritura solo se puede añadir a un cuadro de texto")
        }
        HandwritingLayout.checkInk(strokeIds, current.pageId, store)
        store.removeElements(strokeIds)
        store.updateElements(listOf(textElement))[0]
    }.value
