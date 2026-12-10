package dev.libreta.core

import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.math.tan

// Math (docs/SPEC.md "Text, Markdown, Math"), port of LibretaCore's MathTypesetter.swift / MathSVG.swift. MathJax
// itself runs outside the core: the app gives a [MathEngine] backed by androidx.javascriptengine running the shared
// bundle `shared/mathjax/mathjax-tex-svg.js`; JVM tests may give one backed by any JS engine (or none: the cached SVG
// in TextData.math renders without an engine).

/** A TeX error, shown as the TeX source in red with MathJax's message. */
class MathError(val tex: String, override val message: String) : Exception(message)

/** A formula found in Markdown text; `range` = UTF-16 offsets including delimiters. */
data class MathSpan(val tex: String, val display: Boolean, val range: IntRange) {
    val from: Int get() = range.first
    val to: Int get() = range.last + 1
}

/** Runs the bundle's `LibretaMath.typeset(tex, display)`; returns its raw JSON string (`{"svg"}` or `{"error"}`). */
fun interface MathEngine {
    fun typeset(tex: String, display: Boolean): String

    /**
     * [typeset] stopped after [timeoutMs] milliseconds: engines that can interrupt MathJax (terminate the isolate and
     * start a new one) override it and throw [MathTimeoutException]; the default runs to the end, and the core then
     * treats a call over the limit as «Fórmula demasiado compleja».
     */
    fun typeset(tex: String, display: Boolean, timeoutMs: Long): String = typeset(tex, display)
}

/** Thrown by a [MathEngine] that stopped MathJax at the time limit. */
class MathTimeoutException : Exception("MathJax time limit")

/**
 * TeX → cached SVG with metrics (LibretaCore `MathTypesetter`), over an installed [MathEngine]. Same budgets: one
 * formula may take [FORMULA_TIME_LIMIT_MS] (over it, or over the SVG parsing budget, it is [TOO_COMPLEX]), one
 * [refresh] typesets new formulas for at most [REFRESH_TIME_LIMIT_MS], and results (errors included) are memoized
 * per (tex, display).
 */
class MathTypesetter(private val engine: MathEngine) {
    companion object {
        const val BUNDLE_FILE_NAME = "mathjax-tex-svg.js"
        const val MAX_TEX_BYTES = 20_000
        const val FORMULA_TIME_LIMIT_MS = 3_000L
        const val REFRESH_TIME_LIMIT_MS = 8_000L
        const val TOO_COMPLEX = "Fórmula demasiado compleja"
        /** A formula too large to store at the text's size ([MathSvg.storable]). */
        const val TOO_LARGE = "Fórmula demasiado grande"
        private const val MEMO_ENTRIES = 2_000
        private const val MEMO_BYTES = 32_000_000L

        /** Shown by the apps under a text box with more than [Limits.MAX_FORMULAS_PER_TEXT] distinct formulas. */
        const val TOO_MANY_FORMULAS = "Este cuadro tiene más de 500 fórmulas: las demás se muestran como TeX"

        /** [TOO_MANY_FORMULAS] when the Markdown has more distinct formulas than a text box caches (conformance `math.notice`). */
        fun formulaNotice(markdown: String): String? {
            val seen = HashSet<String>()
            for (span in spans(markdown)) {
                seen.add((if (span.display) "D" else "I") + span.tex)
                if (seen.size > Limits.MAX_FORMULAS_PER_TEXT) return TOO_MANY_FORMULAS
            }
            return null
        }

        /** Installed by the app (or tests); null = formulas are not typeset (cached ones still render). */
        @Volatile
        var shared: MathTypesetter? = null

        /** Formulas of a Markdown text (rules of `MarkdownPlain`; conformance `math.spans`). */
        fun spans(markdown: String): List<MathSpan> {
            val chars = Unicode.graphemes(markdown)
            val offsets = IntArray(chars.size + 1)
            var o = 0
            for ((k, c) in chars.withIndex()) { offsets[k] = o; o += c.length }
            offsets[chars.size] = o
            val out = ArrayList<MathSpan>()
            var i = 0
            while (i < chars.size) {
                val c = chars[i]
                if (c == "\\" && i + 1 < chars.size && chars[i + 1] == "$") { i += 2; continue }
                if (c == "$" && i + 1 < chars.size && chars[i + 1] == "$") {
                    var j = i + 2
                    var found = -1
                    while (j + 1 < chars.size) {
                        if (chars[j] == "\\") { j += 2; continue }
                        if (chars[j] == "$" && chars[j + 1] == "$") { found = j; break }
                        j++
                    }
                    if (found >= 0) {
                        val tex = Unicode.trimSpacesAndNewlines(chars.subList(i + 2, found).joinToString(""))
                        out.add(MathSpan(tex, true, offsets[i] until offsets[found + 2]))
                        i = found + 2
                        continue
                    }
                    i += 2
                    continue
                }
                if (c == "$") {
                    var j = i + 1
                    var found = -1
                    while (j < chars.size && chars[j] != "\n") {
                        if (chars[j] == "\\") { j += 2; continue }
                        if (chars[j] == "$") { found = j; break }
                        j++
                    }
                    if (found > i + 1 && !Unicode.isWhitespaceCluster(chars[i + 1]) && !Unicode.isWhitespaceCluster(chars[found - 1])) {
                        out.add(MathSpan(chars.subList(i + 1, found).joinToString(""), false, offsets[i] until offsets[found + 1]))
                        i = found + 1
                        continue
                    }
                }
                i++
            }
            return out
        }

        /** The text's math refreshed with the shared typesetter when it has formulas (unchanged without one). */
        fun refreshIfNeeded(text: TextData): TextData {
            if (text.mode != TextMode.MARKDOWN) return if (text.math.isEmpty()) text else text.copy(math = emptyList())
            if (spans(text.markdown).isEmpty()) return if (text.math.isEmpty()) text else text.copy(math = emptyList())
            val t = shared ?: return text
            return t.refresh(text)
        }
    }

    private val lock = Any()

    /** Milliseconds one formula may run (tests lower it). */
    @Volatile
    var timeLimitMs: Long = FORMULA_TIME_LIMIT_MS

    /** Memo: `svg:` + SVG or `err:` + message, oldest first. */
    private val memo = LinkedHashMap<String, String>(64, 0.75f, false)
    private var memoBytes = 0L

    fun typeset(tex: String, display: Boolean, fontSize: Double = 14.0): MathCache = typeset(tex, display, fontSize, true)!!

    private fun typeset(tex: String, display: Boolean, fontSize: Double, runEngine: Boolean): MathCache? {
        val trimmed = Unicode.trimSpacesAndNewlines(tex)
        if (trimmed.isEmpty()) throw MathError(tex, "Fórmula vacía")
        if (utf8Length(tex) > MAX_TEX_BYTES) throw MathError(tex, "Fórmula demasiado larga")
        val key = (if (display) "D" else "I") + tex
        val result = synchronized(lock) {
            memo[key] ?: run {
                if (!runEngine) return null
                val r = run(tex, display) ?: throw MathError(tex, "MathJax no respondió")
                remember(key, r)
                r
            }
        }
        if (result.startsWith("err:")) throw MathError(tex, result.substring(4))
        val svg = result.substring(4)
        val m = MathSvg.metrics(svg, fontSize) ?: throw MathError(tex, "MathJax devolvió un SVG no válido")
        val cache = MathCache(tex, display, svg, m.width, m.height, m.depth)
        if (!MathSvg.storable(cache)) throw MathError(tex, TOO_LARGE)
        return cache
    }

    /** Runs the engine (lock held): `svg:…` / `err:…`, or null when it gave no answer (not memoized). */
    private fun run(tex: String, display: Boolean): String? {
        val limit = timeLimitMs
        val start = System.nanoTime()
        val raw = try {
            engine.typeset(tex, display, limit)
        } catch (_: MathTimeoutException) {
            return "err:$TOO_COMPLEX"
        } catch (_: Exception) {
            ""
        }
        if ((System.nanoTime() - start) / 1_000_000 > limit) return "err:$TOO_COMPLEX"
        val json = runCatching { JsonValue.parse(raw) }.getOrNull() ?: return null
        json["error"]?.stringValue?.let { return "err:$it" }
        val svg = json["svg"]?.stringValue
        if (svg == null || utf8Length(svg) > Limits.MAX_MATH_SVG_BYTES || MathSvg.rootViewBox(svg) == null) {
            return "err:MathJax devolvió un SVG no válido"
        }
        if (!MathSvg.withinBudget(svg)) return "err:$TOO_COMPLEX"
        return "svg:$svg"
    }

    private fun remember(key: String, value: String) {
        memo[key] = value
        memoBytes += utf8Length(value) + utf8Length(key)
        val it = memo.entries.iterator()
        while ((memo.size > MEMO_ENTRIES || memoBytes > MEMO_BYTES) && it.hasNext()) {
            val e = it.next()
            memoBytes -= utf8Length(e.value) + utf8Length(e.key)
            it.remove()
        }
    }

    /**
     * The text's `math` refreshed (LibretaCore `refresh`): the first [Limits.MAX_FORMULAS_PER_TEXT] distinct formulas,
     * entries stopping once their SVG would pass [Limits.MAX_MATH_BYTES_PER_TEXT]; the rest are shown as TeX. Once
     * [timeLimitMs] went into typesetting, formulas neither cached nor memoized are left out (a later refresh goes on).
     */
    fun refresh(text: TextData, timeLimitMs: Long = REFRESH_TIME_LIMIT_MS): TextData {
        if (text.mode != TextMode.MARKDOWN) return text.copy(math = emptyList())
        val cached = HashMap<String, MathCache>()
        for (m in text.math) cached.putIfAbsent((if (m.display) "D" else "I") + m.tex, m)
        val seen = HashSet<String>()
        val math = ArrayList<MathCache>()
        var bytes = 0L
        val start = System.nanoTime()
        for (span in spans(text.markdown)) {
            val key = (if (span.display) "D" else "I") + span.tex
            if (!seen.add(key)) continue
            if (seen.size > Limits.MAX_FORMULAS_PER_TEXT) break
            val m = cached[key]?.let { MathSvg.rescaled(it, text.size) }
                ?: runCatching {
                    typeset(span.tex, span.display, text.size, (System.nanoTime() - start) / 1_000_000 < timeLimitMs)
                }.getOrNull()
                ?: continue
            // Rescaled cached SVG may leave the stored range: shown as TeX ([TOO_LARGE]).
            if (!MathSvg.storable(m)) continue
            bytes += utf8Length(m.svg)
            if (bytes > Limits.MAX_MATH_BYTES_PER_TEXT) break
            math.add(m)
        }
        return text.copy(math = math)
    }
}

data class MathMetrics(val width: Double, val height: Double, val depth: Double)

/** Cached MathJax SVG → display items (LibretaCore `MathSVG`). */
object MathSvg {
    fun metrics(svg: String, fontSize: Double): MathMetrics? {
        val vb = rootViewBox(svg) ?: return null
        val r = DisplayListJson::round2
        return MathMetrics(r(vb.w / 1000 * fontSize), r(-vb.y / 1000 * fontSize), r((vb.h + vb.y) / 1000 * fontSize))
    }

    /** Whether the metrics are within what a stored text element accepts (Swift `MathSVG.storable`). */
    fun storable(math: MathCache): Boolean =
        math.width in 0.0..Limits.MAX_COORDINATE && math.height in 0.0..Limits.MAX_COORDINATE &&
            math.depth in -Limits.MAX_COORDINATE..Limits.MAX_COORDINATE

    fun rescaled(math: MathCache, fontSize: Double): MathCache? {
        val m = metrics(math.svg, fontSize) ?: return null
        return math.copy(width = m.width, height = m.height, depth = m.depth)
    }

    fun items(math: MathCache, origin: Point, color: RGBAColor): List<DisplayItem> {
        val doc = parsed(math.svg) ?: return emptyList()
        val vb = doc.viewBox
        if (!(vb.w > 0 || vb.h > 0)) return emptyList()
        val scale = when {
            vb.w > 0 && math.width > 0 -> math.width / vb.w
            vb.h > 0 -> (math.height + math.depth) / vb.h
            else -> return emptyList()
        }
        val place = AffineTransform.translation(-vb.x, -vb.y)
            .concatenating(AffineTransform.scale(scale, scale))
            .concatenating(AffineTransform.translation(origin.x, origin.y))
        return doc.shapes.mapNotNull { it.item(place, color, scale) }
    }

    internal sealed class Shape {
        class Fill(val path: VectorPath, val fill: String?) : Shape()
        class Stroke(val path: VectorPath, val stroke: String?, val width: Double) : Shape()
        class Text(val text: String, val baseline: Point, val size: Double, val fill: String?) : Shape()

        val commandCount: Int get() = when (this) {
            is Fill -> path.commands.size
            is Stroke -> path.commands.size
            is Text -> 1
        }

        fun item(t: AffineTransform, color: RGBAColor, scale: Double): DisplayItem = when (this) {
            is Fill -> DisplayItem.Fill(transformed(path, t), Paint(color(fill, color)))
            is Stroke -> DisplayItem.Stroke(transformed(path, t), LineStyle(color(stroke, color), width * scale))
            is Text -> {
                val p = t.apply(baseline)
                val s = size * scale
                val w = text.codePointCount(0, text.length).toDouble() * 0.6 * s
                DisplayItem.Label(text, Rect(p.x, p.y - s * 0.8, swiftMax(w, s), s), s, color(fill, color), 400)
            }
        }
    }

    internal class Document(val viewBox: Rect, val shapes: List<Shape>)

    private val cache = object : LinkedHashMap<String, Document>(64, 0.75f, false) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Document>?) = size > 256
    }

    internal fun parsed(svg: String): Document? {
        synchronized(cache) { cache[svg]?.let { return it } }
        val d = parse(svg) ?: return null
        synchronized(cache) { if (!cache.containsKey(svg)) cache[svg] = d }
        return d
    }

    fun transformed(path: VectorPath, t: AffineTransform): VectorPath = VectorPath(
        path.commands.map { c ->
            when (c) {
                is PathCommand.Move -> PathCommand.Move(t.apply(c.p))
                is PathCommand.Line -> PathCommand.Line(t.apply(c.p))
                is PathCommand.Quad -> PathCommand.Quad(t.apply(c.control), t.apply(c.to))
                is PathCommand.Cubic -> PathCommand.Cubic(t.apply(c.control1), t.apply(c.control2), t.apply(c.to))
                PathCommand.Close -> PathCommand.Close
            }
        },
        path.fillRule,
    )

    fun color(value: String?, current: RGBAColor): RGBAColor {
        if (value == null) return current
        var v = Unicode.trimSpaces(value).lowercase(java.util.Locale.ROOT)
        if (v.isEmpty() || v == "currentcolor") return current
        if (v.startsWith("#")) {
            val chars = Unicode.graphemes(v)
            if (chars.size == 4) v = "#" + chars.drop(1).joinToString("") { it + it }
            return RGBAColor.parse(v) ?: current
        }
        if (v.startsWith("rgb(") && v.endsWith(")")) {
            val parts = v.substring(4, v.length - 1).split(',').filter { it.isNotEmpty() }
                .map { swiftDouble(Unicode.trimSpaces(it)) ?: -1.0 }
            if (parts.size == 3 && parts.all { it in 0.0..255.0 }) {
                return RGBAColor(parts[0].toInt(), parts[1].toInt(), parts[2].toInt())
            }
            return current
        }
        namedColors[v]?.let { return RGBAColor.parse(it)!! }
        return current
    }

    /** Swift `Double(String)`: decimal syntax (no surrounding spaces), `inf`/`nan` words. */
    private fun swiftDouble(s: String): Double? {
        if (s.isEmpty() || s.any { it.isWhitespace() }) return null
        val lower = s.lowercase(java.util.Locale.ROOT)
        val body = lower.removePrefix("+").removePrefix("-")
        if (body == "inf" || body == "infinity") return if (lower.startsWith("-")) Double.NEGATIVE_INFINITY else Double.POSITIVE_INFINITY
        if (body == "nan") return Double.NaN
        if (!lower.all { it in '0'..'9' || it == '.' || it == 'e' || it == '+' || it == '-' }) return null
        return s.toDoubleOrNull()
    }

    val namedColors = mapOf(
        "black" to "#000000", "white" to "#FFFFFF", "red" to "#FF0000", "green" to "#008000", "blue" to "#0000FF",
        "cyan" to "#00FFFF", "magenta" to "#FF00FF", "yellow" to "#FFFF00", "gray" to "#808080", "grey" to "#808080",
        "orange" to "#FFA500", "purple" to "#800080", "brown" to "#A52A2A", "lime" to "#00FF00", "navy" to "#000080",
        "teal" to "#008080", "olive" to "#808000", "maroon" to "#800000", "silver" to "#C0C0C0", "pink" to "#FFC0CB",
        "violet" to "#EE82EE", "darkgray" to "#A9A9A9", "lightgray" to "#D3D3D3",
    )

    private class Style(
        var transform: AffineTransform = AffineTransform.identity,
        var fill: String? = "currentColor",
        var stroke: String? = null,
        var strokeWidth: Double = 1.0,
    ) {
        fun copy() = Style(transform, fill, stroke, strokeWidth)
    }

    fun rootViewBox(svg: String): Rect? {
        val scanner = XmlScanner(svg)
        while (true) {
            val token = scanner.next() ?: return null
            if (token is XmlScanner.Token.Open && token.name == "svg") return token.attrs["viewBox"]?.let(::parseViewBox)
        }
    }

    fun parseViewBox(s: String): Rect? {
        val n = SvgNumbers.list(s)
        if (n.size != 4 || !(n[2] >= 0) || !(n[3] >= 0)) return null
        return Rect(n[0], n[1], n[2], n[3])
    }

    /** Parsing budget of one SVG (LibretaCore `MathSVG.maxDepth` …): over it, nothing is drawn and the entry is dropped when stored. */
    const val MAX_DEPTH = 512
    const val MAX_ELEMENTS = 100_000
    const val MAX_PATH_COMMANDS = 1_000_000

    private class OverBudget : Exception() {
        override fun fillInStackTrace(): Throwable = this
    }

    /** False when [svg] exceeds the parsing budget; an SVG without a root viewBox is within it (it draws nothing). */
    fun withinBudget(svg: String): Boolean = try {
        parseChecked(svg)
        true
    } catch (_: OverBudget) {
        false
    }

    internal fun parse(svg: String): Document? = try {
        parseChecked(svg)
    } catch (_: OverBudget) {
        null
    }

    /** Null without a root viewBox; throws [OverBudget]. Linear in the SVG's size. */
    private fun parseChecked(svg: String): Document? {
        val scanner = XmlScanner(svg)
        val stack = ArrayList<Pair<String, Style>>()
        // Open elements per name: a close tag matching nothing open is ignored in O(1); one that matches pops what it closes.
        val openCount = HashMap<String, Int>()
        val shapes = ArrayList<Shape>()
        var root: Rect? = null
        var textStart: Pair<Style, Map<String, String>>? = null
        val textContent = StringBuilder()
        var elements = 0
        var commands = 0
        while (true) {
            val token = scanner.next() ?: break
            when (token) {
                is XmlScanner.Token.Open -> {
                    val name = token.name
                    val attrs = token.attrs
                    if (++elements > MAX_ELEMENTS) throw OverBudget()
                    val style = stack.lastOrNull()?.second?.copy() ?: Style()
                    if (name == "svg") {
                        val vb = attrs["viewBox"]?.let(::parseViewBox)
                        if (root == null) {
                            root = vb ?: return null
                        } else if (vb != null && vb.w > 0 && vb.h > 0) {
                            val x = SvgNumbers.length(attrs["x"]) ?: 0.0
                            val y = SvgNumbers.length(attrs["y"]) ?: 0.0
                            val w = SvgNumbers.length(attrs["width"]) ?: vb.w
                            val h = SvgNumbers.length(attrs["height"]) ?: vb.h
                            val local = AffineTransform.translation(-vb.x, -vb.y).concatenating(AffineTransform.scale(w / vb.w, h / vb.h))
                                .concatenating(AffineTransform.translation(x, y))
                            style.transform = local.concatenating(style.transform)
                        }
                    }
                    apply(attrs, style)
                    if (name == "text") {
                        textStart = style to attrs
                        textContent.setLength(0)
                    } else {
                        val added = shapesOf(name, attrs, style)
                        for (shape in added) commands += shape.commandCount
                        if (commands > MAX_PATH_COMMANDS) throw OverBudget()
                        shapes += added
                    }
                    if (!token.selfClosing) {
                        if (stack.size >= MAX_DEPTH) throw OverBudget()
                        stack.add(name to style)
                        openCount[name] = (openCount[name] ?: 0) + 1
                    } else if (name == "text") textStart = null
                }
                is XmlScanner.Token.Close -> {
                    val t = textStart
                    if (token.name == "text" && t != null) {
                        val content = Unicode.trimSpacesAndNewlines(textContent.toString())
                        if (content.isNotEmpty()) {
                            val x = SvgNumbers.length(t.second["x"]) ?: 0.0
                            val y = SvgNumbers.length(t.second["y"]) ?: 0.0
                            val size = SvgNumbers.length(t.second["font-size"]) ?: 1000.0
                            val s = t.first.transform.scaleFactor
                            shapes.add(Shape.Text(content, t.first.transform.apply(Point(x, y)), size * s, t.first.fill))
                        }
                        textStart = null
                    }
                    if ((openCount[token.name] ?: 0) > 0) {
                        while (stack.isNotEmpty()) {
                            val top = stack.removeAt(stack.size - 1)
                            openCount[top.first] = (openCount[top.first] ?: 1) - 1
                            if (top.first == token.name) break
                        }
                    }
                }
                is XmlScanner.Token.Text -> if (textStart != null) textContent.append(token.text)
            }
        }
        val r = root ?: return null
        return Document(r, shapes)
    }

    private fun apply(attrs: Map<String, String>, style: Style) {
        attrs["transform"]?.let { t -> SvgNumbers.transform(t)?.let { style.transform = it.concatenating(style.transform) } }
        attrs["fill"]?.let { style.fill = if (it == "none") null else it }
        attrs["stroke"]?.let { style.stroke = if (it == "none") null else it }
        attrs["stroke-width"]?.let { w -> SvgNumbers.length(w)?.let { style.strokeWidth = it } }
    }

    private fun shapesOf(name: String, a: Map<String, String>, style: Style): List<Shape> {
        var path: VectorPath? = null
        var fillable = true
        when (name) {
            "path" -> path = a["d"]?.let { SvgPathParser.parse(it) }
            "rect" -> {
                val x = SvgNumbers.length(a["x"]) ?: 0.0
                val y = SvgNumbers.length(a["y"]) ?: 0.0
                val w = SvgNumbers.length(a["width"]) ?: 0.0
                val h = SvgNumbers.length(a["height"]) ?: 0.0
                if (w > 0 && h > 0) path = VectorPath.polygon(listOf(Point(x, y), Point(x + w, y), Point(x + w, y + h), Point(x, y + h)))
            }
            "line" -> {
                val p0 = Point(SvgNumbers.length(a["x1"]) ?: 0.0, SvgNumbers.length(a["y1"]) ?: 0.0)
                val p1 = Point(SvgNumbers.length(a["x2"]) ?: 0.0, SvgNumbers.length(a["y2"]) ?: 0.0)
                path = VectorPath(listOf(PathCommand.Move(p0), PathCommand.Line(p1)))
                fillable = false
            }
            "circle", "ellipse" -> {
                val cx = SvgNumbers.length(a["cx"]) ?: 0.0
                val cy = SvgNumbers.length(a["cy"]) ?: 0.0
                val rx = SvgNumbers.length(a["rx"] ?: a["r"]) ?: 0.0
                val ry = SvgNumbers.length(a["ry"] ?: a["r"]) ?: 0.0
                if (rx > 0 && ry > 0) {
                    val k = PaperGeometry.KAPPA
                    path = VectorPath(
                        listOf(
                            PathCommand.Move(Point(cx + rx, cy)),
                            PathCommand.Cubic(Point(cx + rx, cy + k * ry), Point(cx + k * rx, cy + ry), Point(cx, cy + ry)),
                            PathCommand.Cubic(Point(cx - k * rx, cy + ry), Point(cx - rx, cy + k * ry), Point(cx - rx, cy)),
                            PathCommand.Cubic(Point(cx - rx, cy - k * ry), Point(cx - k * rx, cy - ry), Point(cx, cy - ry)),
                            PathCommand.Cubic(Point(cx + k * rx, cy - ry), Point(cx + rx, cy - k * ry), Point(cx + rx, cy)),
                            PathCommand.Close,
                        ),
                    )
                }
            }
            "polygon", "polyline" -> {
                val n = SvgNumbers.list(a["points"] ?: "")
                val pts = ArrayList<Point>()
                var i = 0
                while (i + 1 < n.size) { pts.add(Point(n[i], n[i + 1])); i += 2 }
                if (pts.size >= 2) {
                    path = if (name == "polygon") VectorPath.polygon(pts) else {
                        VectorPath(listOf<PathCommand>(PathCommand.Move(pts[0])) + pts.drop(1).map { PathCommand.Line(it) })
                    }
                }
            }
            else -> return emptyList()
        }
        val p = path
        if (p == null || p.isEmpty) return emptyList()
        val placed = transformed(p, style.transform)
        val out = ArrayList<Shape>()
        if (fillable && style.fill != null) out.add(Shape.Fill(placed, style.fill))
        val s = style.stroke
        if (s != null && style.strokeWidth > 0) out.add(Shape.Stroke(placed, s, style.strokeWidth * style.transform.scaleFactor))
        return out
    }
}

/** Number lists, lengths and transforms of SVG attributes. */
internal object SvgNumbers {
    fun list(s: String): List<Double> {
        val p = SvgPathParser.Cursor(s.toByteArray(Charsets.UTF_8))
        val out = ArrayList<Double>()
        while (true) {
            p.skipSeparators()
            out.add(p.number() ?: break)
        }
        return out
    }

    fun length(s: String?): Double? {
        if (s == null) return null
        var v = Unicode.trimSpaces(s)
        if (v.isEmpty()) return null
        if (v.endsWith("px")) v = v.dropLast(2)
        val c = SvgPathParser.Cursor(v.toByteArray(Charsets.UTF_8))
        val n = c.number() ?: return null
        return if (c.atEnd) n else null
    }

    fun transform(s: String): AffineTransform? {
        var result = AffineTransform.identity
        var rest = s
        while (true) {
            val open = rest.indexOf('(')
            if (open < 0) break
            val name = rest.substring(0, open).trim { it == ' ' || it == ',' || it == '\t' || it == '\n' || it == '\r' }
            val close = rest.indexOf(')', open)
            if (close < 0) return null
            val args = list(rest.substring(open + 1, close))
            rest = rest.substring(close + 1)
            val m: AffineTransform = when (name) {
                "matrix" -> {
                    if (args.size != 6) return null
                    AffineTransform(args[0], args[1], args[2], args[3], args[4], args[5])
                }
                "translate" -> {
                    if (args.isEmpty()) return null
                    AffineTransform.translation(args[0], if (args.size > 1) args[1] else 0.0)
                }
                "scale" -> {
                    if (args.isEmpty()) return null
                    AffineTransform.scale(args[0], if (args.size > 1) args[1] else args[0])
                }
                "rotate" -> {
                    if (args.isEmpty()) return null
                    val r = AffineTransform.rotation(args[0] * Math.PI / 180)
                    if (args.size == 3) {
                        AffineTransform.translation(-args[1], -args[2]).concatenating(r).concatenating(AffineTransform.translation(args[1], args[2]))
                    } else r
                }
                "skewX" -> {
                    if (args.size != 1) return null
                    AffineTransform(1.0, 0.0, tan(args[0] * Math.PI / 180), 1.0, 0.0, 0.0)
                }
                "skewY" -> {
                    if (args.size != 1) return null
                    AffineTransform(1.0, tan(args[0] * Math.PI / 180), 0.0, 1.0, 0.0, 0.0)
                }
                else -> return null
            }
            result = m.concatenating(result)
        }
        return result
    }
}

/** SVG path data (`d`) → [VectorPath] (LibretaCore `SVGPathParser`). */
internal object SvgPathParser {
    class Cursor(val b: ByteArray) {
        var i = 0
        val atEnd: Boolean get() = i >= b.size
        private fun at(k: Int) = b[k].toInt() and 0xFF

        fun skipSeparators() {
            while (i < b.size) {
                val c = at(i)
                if (c == 0x20 || c == 0x2C || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x0C) i++ else break
            }
        }

        fun number(): Double? {
            val start = i
            var j = i
            if (j < b.size && (at(j) == 0x2B || at(j) == 0x2D)) j++
            var digits = 0
            while (j < b.size && at(j) in 0x30..0x39) { j++; digits++ }
            if (j < b.size && at(j) == 0x2E) {
                j++
                while (j < b.size && at(j) in 0x30..0x39) { j++; digits++ }
            }
            if (digits == 0) return null
            if (j < b.size && (at(j) == 0x65 || at(j) == 0x45)) {
                var k = j + 1
                if (k < b.size && (at(k) == 0x2B || at(k) == 0x2D)) k++
                var ed = 0
                while (k < b.size && at(k) in 0x30..0x39) { k++; ed++ }
                if (ed > 0) j = k
            }
            val v = String(b, start, j - start, Charsets.US_ASCII).toDoubleOrNull() ?: return null
            if (!v.isFinite()) return null
            i = j
            return v
        }

        fun flag(): Boolean? {
            skipSeparators()
            if (i >= b.size || (at(i) != 0x30 && at(i) != 0x31)) return null
            val v = at(i) == 0x31
            i++
            return v
        }
    }

    fun parse(d: String): VectorPath {
        val c = Cursor(d.toByteArray(Charsets.UTF_8))
        val cmds = ArrayList<PathCommand>()
        var cur = Point.zero
        var start = Point.zero
        var lastCubic: Point? = null
        var lastQuad: Point? = null
        var command = 0
        fun nums(n: Int): DoubleArray? {
            val out = DoubleArray(n)
            for (k in 0 until n) {
                c.skipSeparators()
                out[k] = c.number() ?: return null
            }
            return out
        }
        while (true) {
            c.skipSeparators()
            if (c.atEnd) break
            val ch = c.b[c.i].toInt() and 0xFF
            if (ch in 0x41..0x5A || ch in 0x61..0x7A) {
                command = ch
                c.i++
                if (ch == 0x5A || ch == 0x7A) {
                    cmds.add(PathCommand.Close); cur = start; lastCubic = null; lastQuad = null
                    continue
                }
            } else if (command == 0 || command == 0x5A || command == 0x7A) {
                break
            }
            val rel = command >= 0x61
            fun pt(x: Double, y: Double) = if (rel) Point(cur.x + x, cur.y + y) else Point(x, y)
            when (command or 0x20) {
                0x6D -> {
                    val n = nums(2) ?: return VectorPath(cmds)
                    cur = pt(n[0], n[1]); start = cur
                    cmds.add(PathCommand.Move(cur))
                    command = if (rel) 0x6C else 0x4C
                    lastCubic = null; lastQuad = null
                }
                0x6C -> {
                    val n = nums(2) ?: return VectorPath(cmds)
                    cur = pt(n[0], n[1]); cmds.add(PathCommand.Line(cur)); lastCubic = null; lastQuad = null
                }
                0x68 -> {
                    val n = nums(1) ?: return VectorPath(cmds)
                    cur = Point(if (rel) cur.x + n[0] else n[0], cur.y); cmds.add(PathCommand.Line(cur)); lastCubic = null; lastQuad = null
                }
                0x76 -> {
                    val n = nums(1) ?: return VectorPath(cmds)
                    cur = Point(cur.x, if (rel) cur.y + n[0] else n[0]); cmds.add(PathCommand.Line(cur)); lastCubic = null; lastQuad = null
                }
                0x63 -> {
                    val n = nums(6) ?: return VectorPath(cmds)
                    val c1 = pt(n[0], n[1])
                    val c2 = pt(n[2], n[3])
                    val p = pt(n[4], n[5])
                    cmds.add(PathCommand.Cubic(c1, c2, p)); cur = p; lastCubic = c2; lastQuad = null
                }
                0x73 -> {
                    val n = nums(4) ?: return VectorPath(cmds)
                    val lc = lastCubic
                    val c1 = if (lc != null) Point(2 * cur.x - lc.x, 2 * cur.y - lc.y) else cur
                    val c2 = pt(n[0], n[1])
                    val p = pt(n[2], n[3])
                    cmds.add(PathCommand.Cubic(c1, c2, p)); cur = p; lastCubic = c2; lastQuad = null
                }
                0x71 -> {
                    val n = nums(4) ?: return VectorPath(cmds)
                    val c1 = pt(n[0], n[1])
                    val p = pt(n[2], n[3])
                    cmds.add(PathCommand.Quad(c1, p)); cur = p; lastQuad = c1; lastCubic = null
                }
                0x74 -> {
                    val n = nums(2) ?: return VectorPath(cmds)
                    val lq = lastQuad
                    val c1 = if (lq != null) Point(2 * cur.x - lq.x, 2 * cur.y - lq.y) else cur
                    val p = pt(n[0], n[1])
                    cmds.add(PathCommand.Quad(c1, p)); cur = p; lastQuad = c1; lastCubic = null
                }
                0x61 -> {
                    val r = nums(3) ?: return VectorPath(cmds)
                    val large = c.flag() ?: return VectorPath(cmds)
                    val sweep = c.flag() ?: return VectorPath(cmds)
                    val e = nums(2) ?: return VectorPath(cmds)
                    val p = pt(e[0], e[1])
                    cmds += arc(cur, p, r[0], r[1], r[2], large, sweep)
                    cur = p; lastCubic = null; lastQuad = null
                }
                else -> return VectorPath(cmds)
            }
        }
        return VectorPath(cmds)
    }

    fun arc(p0: Point, p1: Point, rxIn: Double, ryIn: Double, rotation: Double, large: Boolean, sweep: Boolean): List<PathCommand> {
        var rx = abs(rxIn)
        var ry = abs(ryIn)
        if (p0 == p1) return emptyList()
        if (rx == 0.0 || ry == 0.0) return listOf(PathCommand.Line(p1))
        val phi = rotation * Math.PI / 180
        val cphi = cos(phi)
        val sphi = sin(phi)
        val dx = (p0.x - p1.x) / 2
        val dy = (p0.y - p1.y) / 2
        val x1 = cphi * dx + sphi * dy
        val y1 = -sphi * dx + cphi * dy
        val lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
        if (lambda > 1) { val s = sqrt(lambda); rx *= s; ry *= s }
        val num = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        val den = rx * rx * y1 * y1 + ry * ry * x1 * x1
        var coef = if (den == 0.0) 0.0 else sqrt(swiftMax(0.0, num / den))
        if (large == sweep) coef = -coef
        val cxp = coef * rx * y1 / ry
        val cyp = -coef * ry * x1 / rx
        val cx = cphi * cxp - sphi * cyp + (p0.x + p1.x) / 2
        val cy = sphi * cxp + cphi * cyp + (p0.y + p1.y) / 2
        fun angle(ux: Double, uy: Double, vx: Double, vy: Double) = atan2(ux * vy - uy * vx, ux * vx + uy * vy)
        val theta1 = angle(1.0, 0.0, (x1 - cxp) / rx, (y1 - cyp) / ry)
        var delta = angle((x1 - cxp) / rx, (y1 - cyp) / ry, (-x1 - cxp) / rx, (-y1 - cyp) / ry)
        if (!sweep && delta > 0) delta -= 2 * Math.PI else if (sweep && delta < 0) delta += 2 * Math.PI
        val segments = maxOf(1, ceil(abs(delta) / (Math.PI / 2)).toInt())
        val step = delta / segments.toDouble()
        val t = 4.0 / 3.0 * tan(step / 4)
        val out = ArrayList<PathCommand>()
        var a = theta1
        fun point(ang: Double): Point {
            val x = rx * cos(ang)
            val y = ry * sin(ang)
            return Point(cx + cphi * x - sphi * y, cy + sphi * x + cphi * y)
        }
        fun deriv(ang: Double): Point {
            val x = -rx * sin(ang)
            val y = ry * cos(ang)
            return Point(cphi * x - sphi * y, sphi * x + cphi * y)
        }
        for (i in 0 until segments) {
            val b = a + step
            val pa = point(a)
            val pb = if (i == segments - 1) p1 else point(b)
            val da = deriv(a)
            val db = deriv(b)
            out.add(PathCommand.Cubic(Point(pa.x + t * da.x, pa.y + t * da.y), Point(pb.x - t * db.x, pb.y - t * db.y), pb))
            a = b
        }
        return out
    }
}

/** A minimal XML tokenizer for MathJax's SVG (LibretaCore `XMLScanner`). */
internal class XmlScanner(text: String) {
    sealed class Token {
        class Open(val name: String, val attrs: Map<String, String>, val selfClosing: Boolean) : Token()
        class Close(val name: String) : Token()
        class Text(val text: String) : Token()
    }

    private val s = text.toByteArray(Charsets.UTF_8)
    private var i = 0
    private fun at(k: Int) = s[k].toInt() and 0xFF

    fun next(): Token? {
        while (i < s.size) {
            if (at(i) == 0x3C) {
                if (hasPrefix("<!--")) { skipPast("-->"); continue }
                if (hasPrefix("<![CDATA[")) { skipPast("]]>"); continue }
                if (hasPrefix("<?") || hasPrefix("<!")) { skipPast(">"); continue }
                if (i + 1 < s.size && at(i + 1) == 0x2F) {
                    i += 2
                    val name = readName()
                    skipPast(">")
                    return Token.Close(name)
                }
                i++
                val name = readName()
                val attrs = HashMap<String, String>()
                var selfClosing = false
                while (i < s.size) {
                    skipSpace()
                    if (i >= s.size) break
                    if (at(i) == 0x3E) { i++; break }
                    if (at(i) == 0x2F) { selfClosing = true; i++; continue }
                    val key = readName()
                    if (key.isEmpty()) { i++; continue }
                    skipSpace()
                    var value = ""
                    if (i < s.size && at(i) == 0x3D) {
                        i++
                        skipSpace()
                        if (i < s.size && (at(i) == 0x22 || at(i) == 0x27)) {
                            val q = at(i)
                            i++
                            val start = i
                            while (i < s.size && at(i) != q) i++
                            value = decodeEntities(String(s, start, minOf(i, s.size) - start, Charsets.UTF_8))
                            i++
                        }
                    }
                    attrs[key] = value
                }
                return Token.Open(name, attrs, selfClosing)
            }
            val start = i
            while (i < s.size && at(i) != 0x3C) i++
            return Token.Text(decodeEntities(String(s, start, i - start, Charsets.UTF_8)))
        }
        return null
    }

    /** ASCII prefix at the cursor (no allocation). */
    private fun hasPrefix(p: String): Boolean {
        if (i + p.length > s.size) return false
        for (k in p.indices) if (s[i + k].toInt() != p[k].code) return false
        return true
    }

    private fun skipPast(p: String) {
        while (i < s.size) {
            if (hasPrefix(p)) { i += p.length; return }
            i++
        }
    }

    private fun skipSpace() {
        while (i < s.size && (at(i) == 0x20 || at(i) == 0x09 || at(i) == 0x0A || at(i) == 0x0D)) i++
    }

    private fun readName(): String {
        val start = i
        while (i < s.size) {
            val c = at(i)
            if (c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x3E || c == 0x2F || c == 0x3D) break
            i++
        }
        return String(s, start, i - start, Charsets.UTF_8)
    }

    companion object {
        /** LibretaCore `XMLScanner.decodeEntities`: names are at most 10 characters, so `;` is looked for only that far (linear). */
        fun decodeEntities(t: String): String {
            if (!t.contains('&')) return t
            val out = StringBuilder(t.length)
            var i = 0
            while (i < t.length) {
                val c = t[i]
                if (c != '&') { out.append(c); i++; continue }
                var semi = -1
                var j = i + 1
                while (j < t.length && j <= i + 11) {
                    if (t[j] == ';') { semi = j; break }
                    j++
                }
                val replacement = if (semi >= 0) entity(t.substring(i + 1, semi)) else null
                if (replacement != null) { out.append(replacement); i = semi + 1 } else { out.append('&'); i++ }
            }
            return out.toString()
        }

        private fun entity(name: String): String? = when (name) {
            "amp" -> "&"
            "lt" -> "<"
            "gt" -> ">"
            "quot" -> "\""
            "apos" -> "'"
            else -> {
                val v = when {
                    name.startsWith("#x") || name.startsWith("#X") -> parseUnsigned(name.substring(2), 16)
                    name.startsWith("#") -> parseUnsigned(name.substring(1), 10)
                    else -> null
                }
                if (v != null && v <= 0x10FFFF && v !in 0xD800..0xDFFF) String(Character.toChars(v.toInt())) else null
            }
        }

        /** Swift `UInt32(_:radix:)`: optional `+`, digits only, ≤ 0xFFFFFFFF. */
        private fun parseUnsigned(s: String, radix: Int): Long? {
            val body = if (s.startsWith("+")) s.substring(1) else s
            if (body.isEmpty() || !body.all { Character.digit(it, radix) >= 0 && it.code < 0x80 }) return null
            val v = body.toBigInteger(radix)
            return if (v > java.math.BigInteger.valueOf(0xFFFFFFFFL)) null else v.toLong()
        }
    }
}
