package dev.libreta.app

import dev.libreta.core.Element
import dev.libreta.core.ElementContent
import dev.libreta.core.InkTool
import dev.libreta.core.PaperGeometry
import dev.libreta.core.PaperLineRole
import dev.libreta.core.PaperSpec
import dev.libreta.core.Point
import dev.libreta.core.Rect
import dev.libreta.core.StrokeBlob
import dev.libreta.core.StrokePoint
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

/**
 * Geometry of «Escritura a texto» (docs/SPEC.md "Escritura a texto"): grouping of strokes into lines and words,
 * reading order, baseline and x-height of a line, the font size and position of the text that replaces it (snapped to
 * ruled lines), when the pen starts a new line or region, and the scratch-out / vertical-bar gestures over typed
 * text. A line-for-line port of the Apple apps' `HandwritingLayout` (App/Shared/Model/HandwritingLayout.swift), so
 * the two place converted text the same way; pure and deterministic (unit-tested on the JVM with the same Hershey
 * fixtures).
 */
object HandwritingLayout {
    /** One handwritten line: its strokes in reading order (left to right), grouped in words. */
    data class Line(val strokeIds: List<String>, val words: List<List<String>>, val bounds: Rect, val baseline: Double, val xHeight: Double)

    /** A stroke's centerline points (null for text, images and highlighter ink). */
    fun inkPoints(e: Element): List<StrokePoint>? {
        val c = e.content as? ElementContent.Stroke ?: return null
        if (c.style.tool == InkTool.HIGHLIGHTER) return null
        val pts = runCatching { StrokeBlob.decode(c.blob).points }.getOrNull() ?: return null
        return pts.takeIf { it.isNotEmpty() }
    }

    fun pointBounds(pts: List<StrokePoint>): Rect {
        var x0 = Double.POSITIVE_INFINITY
        var y0 = Double.POSITIVE_INFINITY
        var x1 = Double.NEGATIVE_INFINITY
        var y1 = Double.NEGATIVE_INFINITY
        for (p in pts) { x0 = min(x0, p.x); y0 = min(y0, p.y); x1 = max(x1, p.x); y1 = max(y1, p.y) }
        return Rect(x0, y0, max(0.0, x1 - x0), max(0.0, y1 - y0))
    }

    private val Rect.midX get() = x + w / 2
    private val Rect.midY get() = y + h / 2

    // MARK: Line metrics

    /**
     * Baseline and x-height of handwriting from its points: the densest horizontal band of the ink. Bins of 0.5 pt
     * smoothed over 5 bins; the band keeps the bins above 35 % of the peak.
     */
    fun metrics(pts: List<StrokePoint>): Pair<Double, Double> {
        val first = pts.firstOrNull() ?: return 0.0 to 0.0
        val ys = arrayListOf(first.y)
        for (i in 1 until pts.size) {
            val a = pts[i - 1]
            val b = pts[i]
            val d = hypot(b.x - a.x, b.y - a.y)
            val n = ceil(d / 0.5).toInt()
            if (n > 0) for (k in 1..n) ys.add(a.y + (b.y - a.y) * k / n)
        }
        val lo = ys.min()
        val hi = ys.max()
        val bin = 0.5
        val n = floor((hi - lo) / bin).toInt() + 1
        if (n <= 6) return hi to max(hi - lo, 1.0)
        val hist = DoubleArray(n)
        for (y in ys) hist[min(n - 1, ((y - lo) / bin).toInt())] += 1.0
        val smooth = DoubleArray(n) { i ->
            val a = max(0, i - 2)
            val z = min(n - 1, i + 2)
            var s = 0.0
            for (j in a..z) s += hist[j]
            s / (z - a + 1)
        }
        var peak = 0
        for (i in 0 until n) if (smooth[i] > smooth[peak]) peak = i
        val threshold = 0.35 * smooth[peak]
        var a = peak
        var z = peak
        while (a > 0 && smooth[a - 1] >= threshold) a--
        while (z < n - 1 && smooth[z + 1] >= threshold) z++
        val baseline = min(hi, lo + (z + 1) * bin - 2 * bin)
        val xHeight = max(1.0, (z + 1 - a) * bin - 4 * bin)
        return baseline to xHeight
    }

    // MARK: Grouping

    private class Ink(val id: String, val pts: List<StrokePoint>, val b: Rect)

    /**
     * Groups ink strokes (highlighter, text and images ignored) into lines, top to bottom; inside a line strokes go
     * left to right and split into words at gaps wider than 0.6 × the x-height. Small strokes (accents, i dots, t
     * bars) join the line whose body they sit over.
     */
    fun lines(elements: List<Element>): List<Line> {
        val ink = elements.mapNotNull { e -> inkPoints(e)?.let { Ink(e.id, it, pointBounds(it)) } }
        if (ink.isEmpty()) return emptyList()
        val sizes = ink.map { max(it.b.w, it.b.h) }.sorted()
        val median = sizes[sizes.size / 2]
        fun isSmall(r: Rect) = max(r.w, r.h) < 0.45 * median
        val main = ink.filter { !isSmall(it.b) }
        val small = ink.filter { isSmall(it.b) }
        val bodies = main.ifEmpty { ink }

        // Lines: strokes whose vertical extents overlap by half of the shorter one, merged transitively.
        val groups = ArrayList<ArrayList<Int>>()
        val ranges = ArrayList<DoubleArray>()
        // Stable sort by midY (Swift's sort is not stable, but ties between bodies only change merge order).
        for (i in bodies.indices.sortedBy { bodies[it].b.midY }) {
            val b = bodies[i].b
            val joined = ArrayList<Int>()
            for ((g, r) in ranges.withIndex()) {
                val overlap = min(r[1], b.maxY) - max(r[0], b.minY)
                if (overlap >= 0.5 * max(1.0, min(r[1] - r[0], b.h))) joined.add(g)
            }
            if (joined.isEmpty()) {
                groups.add(arrayListOf(i)); ranges.add(doubleArrayOf(b.minY, b.maxY))
            } else {
                val target = joined[0]
                groups[target].add(i)
                ranges[target] = doubleArrayOf(min(ranges[target][0], b.minY), max(ranges[target][1], b.maxY))
                for (g in joined.drop(1).reversed()) {
                    groups[target].addAll(groups[g])
                    ranges[target] = doubleArrayOf(min(ranges[target][0], ranges[g][0]), max(ranges[target][1], ranges[g][1]))
                    groups.removeAt(g); ranges.removeAt(g)
                }
            }
        }
        val members = groups.map { g -> ArrayList(g.map { bodies[it] }) }
        if (main.isNotEmpty()) {
            for (s in small) {
                var best = 0
                var bestDistance = Double.POSITIVE_INFINITY
                for ((k, m) in members.withIndex()) {
                    val b = m.drop(1).fold(m[0].b) { acc, x -> acc.union(x.b) }
                    val dx = maxOf(0.0, b.minX - s.b.maxX, s.b.minX - b.maxX)
                    val dy = maxOf(0.0, b.minY - s.b.maxY, s.b.minY - b.maxY)
                    val d = dx * 4 + dy
                    if (d < bestDistance) { bestDistance = d; best = k }
                }
                members[best].add(s)
            }
        }
        val out = ArrayList<Line>()
        for (m in members) {
            val sorted = m.sortedWith(compareBy<Ink> { it.b.minX }.thenBy { it.id })
            val bodyPts = sorted.filter { !isSmall(it.b) || main.isEmpty() }.flatMap { it.pts }
            val (baseline, xHeight) = metrics(bodyPts.ifEmpty { sorted.flatMap { it.pts } })
            val words = ArrayList<ArrayList<String>>()
            var reach = Double.NEGATIVE_INFINITY
            for (s in sorted) {
                if (words.isEmpty() || s.b.minX - reach > 0.6 * xHeight) words.add(arrayListOf(s.id)) else words.last().add(s.id)
                reach = max(reach, s.b.maxX)
            }
            val bounds = sorted.drop(1).fold(sorted[0].b) { acc, x -> acc.union(x.b) }
            out.add(Line(sorted.map { it.id }, words, bounds, baseline, xHeight))
        }
        return out.sortedWith(compareBy<Line> { it.baseline }.thenBy { it.bounds.minX })
    }

    // MARK: Placement

    /** Font size steps of converted text. */
    val sizeSteps = listOf(10.0, 12.0, 14.0, 17.0, 20.0, 24.0, 28.0, 34.0, 40.0, 48.0)
    /** x-height of the text font per point of size (the system font's is ≈ 0.53 em). */
    const val X_HEIGHT_RATIO = 0.53

    /** The size step whose x-height is closest to the handwriting's. */
    fun fontSize(xHeight: Double): Double {
        val target = xHeight / X_HEIGHT_RATIO
        return sizeSteps.minByOrNull { abs(it - target) } ?: 14.0
    }

    /** Ruled papers: the rule closest to `baseline` (within one spacing of a rule; else `baseline`). */
    fun snappedBaseline(baseline: Double, paper: PaperSpec): Double {
        val spacing = PaperGeometry.ruleSpacing(paper.template) ?: return baseline
        val rules = PaperGeometry.layout(paper).lines.filter { it.role == PaperLineRole.RULE }.map { it.from.y }
        val nearest = rules.minByOrNull { abs(it - baseline) } ?: return baseline
        return if (abs(nearest - baseline) <= spacing * PaperGeometry.POINTS_PER_MILLIMETER) nearest else baseline
    }

    data class Placement(val x: Double, val baseline: Double, val size: Double)

    /** Where converted text goes: left edge of the ink, first baseline (snapped on ruled paper), size from the x-height. */
    fun placement(lines: List<Line>, paper: PaperSpec): Placement? {
        val first = lines.firstOrNull() ?: return null
        val x = lines.minOfOrNull { it.bounds.minX } ?: first.bounds.minX
        val xh = lines.map { it.xHeight }.sorted()[lines.size / 2]
        return Placement(x, snappedBaseline(first.baseline, paper), fontSize(xh))
    }

    // MARK: Pen moves

    /**
     * True when a stroke starting at `point` begins a new line or another region of the page, so the pending ink is
     * recognized right away instead of after the pause: clearly below the line, far above it, or far to the side.
     */
    fun startsNewRegion(pending: Rect, baseline: Double, xHeight: Double, point: Point): Boolean {
        val xh = max(xHeight, 2.0)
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

    /** Recognizes the gesture strokes of the mode (nothing for ordinary writing). */
    fun gesture(pts: List<StrokePoint>): Gesture? {
        if (pts.size < 4) return null
        val b = pointBounds(pts)
        var length = 0.0
        for (i in 1 until pts.size) length += hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y)
        val passes = reversalSpans(pts.map { it.x }, 1.5).count { it >= 0.6 * b.w }
        if (passes >= 4 && b.w >= 8 && length >= 3.5 * b.w && b.h <= 0.8 * b.w) return Gesture.ScratchOut(b)
        if (b.h >= 8 && b.w <= 0.25 * b.h && length <= 1.3 * hypot(b.w, b.h)) return Gesture.VerticalBar(b.midX, b.minY, b.maxY)
        return null
    }

    /** Horizontal extents of the back-and-forth swings of a stroke (ignoring wiggles under `hysteresis`). */
    fun reversalSpans(values: List<Double>, hysteresis: Double): List<Double> {
        val first = values.firstOrNull() ?: return emptyList()
        var start = first
        var extreme = first
        var direction = 0
        val spans = ArrayList<Double>()
        for (v in values.drop(1)) {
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
        data class Word(val start: Int, val end: Int, val rect: Rect)
        val words = ArrayList<Word>()
        for (c in boxes) {
            if (c.isSpace) continue
            val last = words.lastOrNull()
            if (last != null && last.end == c.start && abs(last.rect.midY - c.rect.midY) < max(2.0, c.rect.h * 0.5)) {
                words[words.size - 1] = Word(last.start, c.end, last.rect.union(c.rect))
            } else {
                words.add(Word(c.start, c.end, c.rect))
            }
        }
        val hit = words.filter { w ->
            val inside = min(w.rect.maxX, scratch.maxX) - max(w.rect.minX, scratch.minX)
            val vertical = min(w.rect.maxY, scratch.maxY) - max(w.rect.minY, scratch.minY)
            inside >= 0.5 * w.rect.w && vertical > 0
        }
        if (hit.isEmpty()) return null
        val out = StringBuilder(text)
        for (w in hit.reversed()) {
            var s = w.start
            var e = w.end
            if (e < out.length && out[e] == ' ') e++ else if (s > 0 && out[s - 1] == ' ') s--
            out.delete(s, e)
        }
        return out.toString()
    }

    /**
     * Text after a vertical bar at `x` across a line of `boxes`: between two letters of a word it inserts a space
     * (split); over a space it removes the spaces there (join). null when the bar is not over the text.
     */
    fun splittingOrJoining(x: Double, minY: Double, maxY: Double, text: String, boxes: List<CharBox>): String? {
        val onLine = boxes.filter { min(it.rect.maxY, maxY) - max(it.rect.minY, minY) >= 0.5 * it.rect.h }
        val lineHeight = onLine.maxOfOrNull { it.rect.h } ?: return null
        if (maxY - minY > 3 * lineHeight) return null
        val ns = StringBuilder(text)
        onLine.firstOrNull { it.isSpace && it.rect.minX - 1 <= x && x <= it.rect.maxX + 1 }?.let { space ->
            var start = space.start
            var end = space.end
            while (start > 0 && ns[start - 1] == ' ') start--
            while (end < ns.length && ns[end] == ' ') end++
            ns.delete(start, end)
            return ns.toString()
        }
        val letters = onLine.filter { !it.isSpace }.sortedBy { it.rect.minX }
        var bestIndex = -1
        var bestDistance = Double.POSITIVE_INFINITY
        for (i in 1 until letters.size) {
            val a = letters[i - 1]
            val b = letters[i]
            if (a.end != b.start) continue
            val boundary = (a.rect.maxX + b.rect.minX) / 2
            val d = abs(boundary - x)
            if (d <= max(2.0, a.rect.w * 0.6) && d < bestDistance) { bestIndex = b.start; bestDistance = d }
        }
        if (bestIndex < 0) return null
        ns.insert(bestIndex, ' ')
        return ns.toString()
    }

    // MARK: Text

    /**
     * Recognized text inserted into a Markdown box: Markdown punctuation is escaped so it shows as written. Inline
     * markers are escaped everywhere; block markers (`#`, `>`, `-`, `+`, `1.`, `1)`) only at the start of a line.
     */
    fun escapingMarkdown(s: String): String = s.split("\n").joinToString("\n") { line ->
        val out = StringBuilder()
        for (ch in line) {
            if ("\\`*_~$[]|".indexOf(ch) >= 0) out.append('\\')
            out.append(ch)
        }
        val o = out.toString()
        val lead = o.takeWhile { it == ' ' }
        var body = o.drop(lead.length)
        val f = body.firstOrNull()
        if (f != null && "#>-+".indexOf(f) >= 0) {
            body = "\\" + body
        } else {
            val digits = body.takeWhile { it in '0'..'9' }
            val next = body.getOrNull(digits.length)
            if (digits.isNotEmpty() && (next == '.' || next == ')')) body = digits + "\\" + body.drop(digits.length)
        }
        lead + body
    }

    /**
     * Character accuracy of `recognized` against `expected`, ignoring case, accents and repeated spaces:
     * 1 − edit distance / expected length (CA7 asks for ≥ 0.9).
     */
    fun characterAccuracy(recognized: String, expected: String): Double {
        fun norm(s: String): String {
            val folded = java.text.Normalizer.normalize(s.lowercase(java.util.Locale("es")), java.text.Normalizer.Form.NFD)
                .replace(Regex("\\p{Mn}+"), "")
            return folded.split(Regex("\\s+")).filter { it.isNotEmpty() }.joinToString(" ")
        }
        val a = norm(recognized)
        val b = norm(expected)
        if (b.isEmpty()) return if (a.isEmpty()) 1.0 else 0.0
        var row = IntArray(a.length + 1) { it }
        for ((j, cb) in b.withIndex()) {
            var prev = row[0]
            row[0] = j + 1
            for ((i, ca) in a.withIndex()) {
                val cur = row[i + 1]
                row[i + 1] = minOf(row[i + 1] + 1, row[i] + 1, prev + if (ca == cb) 0 else 1)
                prev = cur
            }
        }
        return max(0.0, 1 - row[a.length].toDouble() / b.length)
    }
}
