package dev.lienzo.core

import java.text.Normalizer
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.min

/**
 * How a note is drawn (`ItemContent.look`; null = the plain card). Sticky notes, free text and diagram shapes are all
 * notes: they share the text, links, search, columns and connections, and one can be turned into another.
 * Twin of the Swift `ElementLook` (pinned by `conformance/pure/elements.json`).
 */
enum class ElementLook(override val raw: String) : RawEnum {
    /** Square of vivid color with large text; grows with it. */
    STICKY("sticky"),

    /** Text without a card. */
    TEXT("text"),
    RECTANGLE("rectangle"), PILL("pill"), ELLIPSE("ellipse"), DIAMOND("diamond"), PARALLELOGRAM("parallelogram"),
    HEXAGON("hexagon"), CYLINDER("cylinder"),

    /** Cylinder lying on its side. */
    QUEUE("queue"),
    CLOUD("cloud");

    /** Shapes center their text and icon; sticky and text do not. */
    val isShape: Boolean get() = this != STICKY && this != TEXT

    /** Height of an element whose text fits, for its width (`h == null`). */
    fun minHeight(w: Double, fontScale: Double = 1.0): Double = when (this) {
        STICKY -> w
        TEXT -> 36 * fontScale
        PILL -> 60.0
        RECTANGLE, PARALLELOGRAM, QUEUE -> 84.0
        HEXAGON -> 96.0
        ELLIPSE -> 100.0
        CYLINDER -> 112.0
        DIAMOND, CLOUD -> 120.0
    }

    /** Share of the width taken by the text box inside the outline. */
    val textWidth: Double
        get() = when (this) {
            STICKY, TEXT, RECTANGLE, CYLINDER -> 1.0
            PILL -> 0.84
            ELLIPSE, PARALLELOGRAM, HEXAGON -> 0.76
            DIAMOND -> 0.62
            QUEUE -> 0.8
            CLOUD -> 0.72
        }

    /** Share of the height taken by the text box inside the outline. */
    val textHeight: Double
        get() = when (this) {
            ELLIPSE -> 0.76
            DIAMOND -> 0.6
            CYLINDER -> 0.72
            CLOUD -> 0.68
            else -> 1.0
        }

    /**
     * Height estimated for a text, before it is drawn. [icon]: one goes above the text. [fontScale]: a text element drawn
     * at another size ([TextScale.factor]) has its letters, lines and padding scaled by it; other looks ignore it.
     */
    fun estimatedHeight(text: String, w: Double, icon: Boolean, fontScale: Double = 1.0): Double {
        val k = if (this == TEXT) fontScale else 1.0
        val (char, line, pad) = when (this) {
            STICKY -> Triple(8.8, 22.0, 32.0)
            TEXT -> Triple(10.4 * k, 27 * k, 9 * k)
            else -> Triple(7.2, 18.0, 24.0)
        }
        val perLine = max(4.0, floor((w * textWidth - pad) / char))
        val lines = text.splitLines(omittingEmpty = false).fold(0.0) { acc, l -> acc + max(1.0, ceil(l.graphemeCount() / perLine)) }
        val content = pad + lines * line + (if (icon) 40.0 else 0.0)
        return max(minHeight(w, k), ceil(content / textHeight))
    }

    /** Outline to fill and stroke, and lines only stroked over it (the lid of a cylinder). [scale]: points per board unit. */
    fun paths(w: Double, h: Double, scale: Double = 1.0): Paths = when (this) {
        TEXT, RECTANGLE -> Paths(rounded(w, h, min(10 * scale, min(w, h) / 2)))
        STICKY -> Paths(rounded(w, h, min(3 * scale, min(w, h) / 2)))
        PILL -> Paths(rounded(w, h, min(w, h) / 2))
        ELLIPSE -> {
            val a = w / 2
            val b = h / 2
            Paths(
                path(
                    c('M', w, b), c('C', w, b + K * b, a + K * a, h, a, h), c('C', a - K * a, h, 0.0, b + K * b, 0.0, b),
                    c('C', 0.0, b - K * b, a - K * a, 0.0, a, 0.0), c('C', a + K * a, 0.0, w, b - K * b, w, b), c('Z'),
                ),
            )
        }
        DIAMOND -> Paths(path(c('M', w / 2, 0.0), c('L', w, h / 2), c('L', w / 2, h), c('L', 0.0, h / 2), c('Z')))
        PARALLELOGRAM -> {
            val s = slant(w, h)
            Paths(path(c('M', s, 0.0), c('L', w, 0.0), c('L', w - s, h), c('L', 0.0, h), c('Z')))
        }
        HEXAGON -> {
            val s = slant(w, h)
            Paths(path(c('M', s, 0.0), c('L', w - s, 0.0), c('L', w, h / 2), c('L', w - s, h), c('L', s, h), c('L', 0.0, h / 2), c('Z')))
        }
        CYLINDER -> {
            val a = w / 2
            val r = min(lid(h / scale) * scale, h / 2)
            Paths(
                path(
                    c('M', 0.0, r), c('C', 0.0, r - K * r, a - K * a, 0.0, a, 0.0), c('C', a + K * a, 0.0, w, r - K * r, w, r),
                    c('L', w, h - r), c('C', w, h - r + K * r, a + K * a, h, a, h), c('C', a - K * a, h, 0.0, h - r + K * r, 0.0, h - r), c('Z'),
                ),
                path(c('M', 0.0, r), c('C', 0.0, r + K * r, a - K * a, 2 * r, a, 2 * r), c('C', a + K * a, 2 * r, w, r + K * r, w, r)),
            )
        }
        QUEUE -> {
            val b = h / 2
            val r = min(lid(w / scale) * scale, w / 2)
            Paths(
                path(
                    c('M', r, 0.0), c('L', w - r, 0.0), c('C', w - r + K * r, 0.0, w, b - K * b, w, b), c('C', w, b + K * b, w - r + K * r, h, w - r, h),
                    c('L', r, h), c('C', r - K * r, h, 0.0, b + K * b, 0.0, b), c('C', 0.0, b - K * b, r - K * r, 0.0, r, 0.0), c('Z'),
                ),
                path(
                    c('M', w - r, 0.0), c('C', w - r - K * r, 0.0, w - 2 * r, b - K * b, w - 2 * r, b),
                    c('C', w - 2 * r, b + K * b, w - r - K * r, h, w - r, h),
                ),
            )
        }
        CLOUD -> {
            fun at(op: Char, vararg v: Double) = c(op, *DoubleArray(v.size) { if (it % 2 == 0) v[it] * w else v[it] * h })
            Paths(
                path(
                    at('M', 0.24, 1.0), at('C', 0.09, 1.0, 0.0, 0.87, 0.0, 0.7), at('C', 0.0, 0.53, 0.09, 0.4, 0.2, 0.4),
                    at('C', 0.2, 0.17, 0.33, 0.0, 0.5, 0.0), at('C', 0.65, 0.0, 0.77, 0.11, 0.81, 0.29),
                    at('C', 0.92, 0.31, 1.0, 0.45, 1.0, 0.64), at('C', 1.0, 0.85, 0.9, 1.0, 0.76, 1.0), c('Z'),
                ),
            )
        }
    }

    /** Whether arrows stop at the outline instead of at the box. */
    internal val hasOwnBorder: Boolean
        get() = when (this) {
            STICKY, TEXT, RECTANGLE, CYLINDER, QUEUE -> false
            PILL, ELLIPSE, DIAMOND, PARALLELOGRAM, HEXAGON, CLOUD -> true
        }

    /** Whether a point is inside the outline of a [w] × [h] box, measured from its center. */
    internal fun contains(x: Double, y: Double, w: Double, h: Double): Boolean {
        val a = w / 2
        val b = h / 2
        val ax = abs(x)
        val ay = abs(y)
        if (!(ax <= a && ay <= b && a > 0 && b > 0)) return false
        return when (this) {
            STICKY, TEXT, RECTANGLE, CYLINDER, QUEUE -> true
            PILL -> {
                val r = min(a, b)
                val dx = max(0.0, ax - (a - r))
                val dy = max(0.0, ay - (b - r))
                dx * dx + dy * dy <= r * r
            }
            ELLIPSE -> (x / a) * (x / a) + (y / b) * (y / b) <= 1
            DIAMOND -> ax / a + ay / b <= 1
            HEXAGON -> ax <= a - slant(w, h) * (ay / b)
            PARALLELOGRAM -> {
                // The top side starts `slant` further right than the bottom one.
                val shift = slant(w, h) * (b - y) / h
                x >= -a + shift && x <= a - (slant(w, h) - shift)
            }
            CLOUD -> {
                val u = ax / a
                val v = ay / b
                u * u * u + v * v * v <= 1
            }
        }
    }

    data class Paths(val outline: ElementPath, val detail: ElementPath? = null)

    companion object {
        fun from(raw: String?): ElementLook? = entries.firstOrNull { it.raw == raw }

        private const val K = 0.5522847498307936

        /** Slant of a parallelogram and corner of a hexagon, inside a box. */
        private fun slant(w: Double, h: Double) = min(w * 0.18, h * 0.5)

        /** Half the depth of the lid of a cylinder. */
        private fun lid(along: Double) = min(along * 0.14, 14.0)

        private fun c(op: Char, vararg values: Double) = ElementPath.Command(op, values.asList())
        private fun path(vararg commands: ElementPath.Command) = ElementPath(commands.asList())

        private fun rounded(w: Double, h: Double, r: Double): ElementPath {
            val k = r * (1 - K)
            return path(
                c('M', r, 0.0), c('L', w - r, 0.0), c('C', w - k, 0.0, w, k, w, r), c('L', w, h - r), c('C', w, h - k, w - k, h, w - r, h),
                c('L', r, h), c('C', k, h, 0.0, h - k, 0.0, h - r), c('L', 0.0, r), c('C', 0.0, k, k, 0.0, r, 0.0), c('Z'),
            )
        }
    }
}

/** Outline of a shape in a box, in absolute coordinates: M (2 numbers), L (2), C (6) and Z (0) commands. */
data class ElementPath(val commands: List<Command>) {
    data class Command(val op: Char, val values: List<Double>)

    companion object {
        /** Parses the generated icon paths (only M, L, C and Z, absolute, separated by spaces). */
        internal fun parse(d: String): ElementPath {
            val out = ArrayList<Command>()
            var values = ArrayList<Double>()
            for (token in d.split(' ')) {
                val v = token.toDoubleOrNull()
                if (v != null) values.add(v) else { values = ArrayList(); out.add(Command(token[0], values)) }
            }
            return ElementPath(out)
        }
    }
}

/** Icons an element may show, by name (`ItemContent.icon`). Paths live in a 48 × 48 box and are stroked, 2 wide. */
object ElementIcon {
    const val BOX = 48.0
    const val TINT_OPACITY = 0.18
    private val paths by lazy { GENERATED_ELEMENT_ICONS.mapValues { ElementPath.parse(it.value) } }
    private val tints by lazy { GENERATED_ELEMENT_TINTS.mapValues { ElementPath.parse(it.value) } }
    val names: List<String> get() = GENERATED_ELEMENT_ICONS.keys.sorted()

    /** Null for a name this version does not know: the element is drawn without icon. */
    fun path(name: String): ElementPath? = paths[name]

    /** Areas filled under the lines. */
    fun tint(name: String): ElementPath? = tints[name]
}

/**
 * An entry of the «Elementos» panel: a look with an icon and a starting width. [id] is what the CLI, plans and MCP call
 * `element`; a card stores only the look and the icon.
 */
data class ElementPreset(
    val id: String,
    /** Name shown by the apps (Spanish). */
    val title: String,
    val group: String,
    /** Null: the plain note. */
    val look: ElementLook?,
    val icon: String?,
    val width: Double,
    internal val keywords: String,
) {
    /** Content of a new card of this element. */
    fun content(text: String) = ItemContent(text = text, look = look?.raw, icon = icon)

    companion object {
        /** Every element, in the order of the panel. */
        val all: List<ElementPreset> get() = GENERATED_ELEMENTS

        /** Id and title of each group. */
        val groups: List<Pair<String, String>> get() = GENERATED_ELEMENT_GROUPS
        val ids: List<String> get() = all.map { it.id }

        fun named(raw: String): ElementPreset? {
            val id = raw.trimSwiftWhitespace().lowercase()
            return all.firstOrNull { it.id == id }
        }

        /** [named], or an `invalid` error that lists the elements. */
        fun required(raw: String): ElementPreset =
            named(raw) ?: throw LienzoException.invalid("unknown element '$raw'", hint = ids.joinToString(", "))

        /** Elements whose name, id or keywords contain every word of [query] (case and accents ignored). */
        fun search(query: String): List<ElementPreset> {
            val words = folded(query).split(Regex("\\s+")).filter { it.isNotEmpty() }
            return all.filter { e ->
                val text = folded("${e.title} ${e.id} ${e.keywords}")
                words.all { it in text }
            }
        }

        private val marks = Regex("\\p{Mn}+")
        private fun folded(s: String) = Normalizer.normalize(s, Normalizer.Form.NFD).replace(marks, "").lowercase()
    }
}

/** The look of a note; null for the plain card, for a look this version does not know and for the other cards. */
val Item.look: ElementLook? get() = if (kind == ItemKind.NOTE) ElementLook.from(content.look) else null

/** Size of the letters of a text element relative to the default ([TextScale.factor]); 1 for every other card. */
val Item.fontScale: Double get() = if (look == ElementLook.TEXT) TextScale.factor(content.fontSize) else 1.0

/**
 * Size of the letters of a text element (`ItemContent.fontSize`, board units at 100 % zoom; null = [DEFAULT_FONT_SIZE]).
 * Dragging the corner of a text element scales its letters and its width together, as in Excalidraw, so the text wraps
 * the same way; its side handle changes only the width. Only `text` elements store a size. Twin of the Swift `TextScale`.
 */
object TextScale {
    const val DEFAULT_FONT_SIZE = 18.0
    const val MIN_FONT_SIZE = 8.0
    const val MAX_FONT_SIZE = 400.0
    /** Width limits of a text element while it is resized in the apps (a scaled heading may be wider than a card). */
    const val MIN_WIDTH = 40.0
    const val MAX_WIDTH = 4000.0

    /** How much bigger than the default the letters are drawn (1 = default). */
    fun factor(fontSize: Double?): Double = (fontSize ?: DEFAULT_FONT_SIZE) / DEFAULT_FONT_SIZE

    /** One decimal: what is stored. */
    internal fun rounded(v: Double): Double = swiftRound(v * 10) / 10

    /** Stored form of a size given by the user or an agent: rounded to 0.1, null for the default; `invalid` out of range. */
    fun validated(v: Double): Double? {
        if (!v.isFinite() || v < MIN_FONT_SIZE || v > MAX_FONT_SIZE) {
            throw LienzoException.invalid(
                "fontSize must be between ${MIN_FONT_SIZE.toLong()} and ${MAX_FONT_SIZE.toLong()} (got ${swiftDouble(v)})",
                hint = "the default is ${DEFAULT_FONT_SIZE.toLong()}; 'default' resets it",
            )
        }
        return rounded(v).takeIf { it != DEFAULT_FONT_SIZE }
    }

    /** Size kept by a card read from an archive or another device: clamped and rounded; null for the default, a value that is not finite or a note that is not a text element. */
    fun sanitized(v: Double?, look: String?): Double? {
        if (v == null || !v.isFinite() || look != ElementLook.TEXT.raw) return null
        return rounded(min(max(v, MIN_FONT_SIZE), MAX_FONT_SIZE)).takeIf { it != DEFAULT_FONT_SIZE }
    }

    /** Width of a new text element of [presetWidth] whose letters are [fontSize]: scaled with them, whole units, within the limits. */
    fun width(presetWidth: Double, fontSize: Double?): Double {
        if (fontSize == null || !fontSize.isFinite() || fontSize <= 0) return presetWidth
        return min(max(swiftRound(presetWidth * factor(fontSize)), MIN_WIDTH), MAX_WIDTH)
    }

    /** Result of dragging the corner of a text element: new [width], new [fontSize] (null = default), [factor] for a stored height. */
    data class Scaled(val width: Double, val fontSize: Double?, val factor: Double)

    /** Corner drag of a text element from [width] × [height] to [toWidth] × [toHeight]: the larger ratio, within the limits. */
    fun scaled(width: Double, height: Double, fontSize: Double?, toWidth: Double, toHeight: Double): Scaled {
        val size = fontSize ?: DEFAULT_FONT_SIZE
        if (width <= 0 || height <= 0 || size <= 0) return Scaled(width, fontSize, 1.0)
        var k = max(toWidth / width, toHeight / height)
        if (!k.isFinite()) k = 1.0
        val lo = max(MIN_FONT_SIZE / size, MIN_WIDTH / width)
        val hi = min(MAX_FONT_SIZE / size, MAX_WIDTH / width)
        k = min(hi, max(lo, k))
        val w = swiftRound(width * k)
        val f = rounded(min(max(size * w / width, MIN_FONT_SIZE), MAX_FONT_SIZE))
        return Scaled(w, f.takeIf { it != DEFAULT_FONT_SIZE }, w / width)
    }
}

/** The catalogue entry this note matches (null for other cards). */
val Item.element: ElementPreset?
    get() = if (kind != ItemKind.NOTE) null else ElementPreset.all.firstOrNull { it.look?.raw == content.look && it.icon == content.icon }
