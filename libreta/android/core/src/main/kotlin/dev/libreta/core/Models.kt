package dev.libreta.core

import java.util.Base64

/** Strict typed access to a JSON object with Spanish errors (LibretaCore `JSONReader`). Unknown keys are ignored. */
class JsonReader(value: JsonValue?, val context: String) {
    val obj: Map<String, JsonValue> = value?.objectValue ?: invalid("$context: se esperaba un objeto JSON")

    fun fail(key: String, what: String) = LibretaException.invalid("$context: $key $what")

    fun has(key: String): Boolean {
        val v = obj[key] ?: return false
        return !v.isNull
    }

    fun string(key: String): String = obj[key]?.stringValue ?: throw fail(key, "debe ser un texto")
    fun optionalString(key: String): String? = if (has(key)) string(key) else null

    fun double(key: String): Double {
        val d = obj[key]?.doubleValue
        if (d == null || !d.isFinite()) throw fail(key, "debe ser un número")
        return d
    }

    fun double(key: String, range: ClosedFloatingPointRange<Double>): Double {
        val d = double(key)
        if (!range.contains(d)) throw fail(key, "fuera de rango (${CanonicalJson.number(d)})")
        return d
    }

    fun optionalDouble(key: String): Double? = if (has(key)) double(key) else null

    /** Swift `Int` (64-bit, within ±2^53). */
    fun long(key: String): Long = obj[key]?.longValue ?: throw fail(key, "debe ser un entero")
    fun optionalLong(key: String): Long? = if (has(key)) long(key) else null

    fun bool(key: String): Boolean = obj[key]?.boolValue ?: throw fail(key, "debe ser verdadero o falso")
    fun bool(key: String, default: Boolean): Boolean = if (has(key)) bool(key) else default

    fun array(key: String): List<JsonValue> = obj[key]?.arrayValue ?: throw fail(key, "debe ser una lista")
    fun value(key: String): JsonValue? = obj[key]

    fun rect(key: String): Rect {
        val r = JsonReader(obj[key], "$context.$key")
        val lim = Limits.MAX_COORDINATE
        return Rect(r.double("x", -lim..lim), r.double("y", -lim..lim), r.double("w", 0.0..lim), r.double("h", 0.0..lim))
    }

    fun <E> enumValue(key: String, parse: (String) -> E?): E {
        val s = string(key)
        return parse(s) ?: throw fail(key, "no válido: $s")
    }
}

/** Global caps of the core. */
object Limits {
    const val MAX_COORDINATE = 1_000_000.0
    const val MAX_TITLE_LENGTH = 200
    const val MAX_TEXT_BYTES = 1_000_000
    const val MAX_MATH_SVG_BYTES = 2_000_000
    /** Formulas cached in one text box (`TextData.math`): more are shown as TeX ([MathTypesetter.TOO_MANY_FORMULAS]). */
    const val MAX_FORMULAS_PER_TEXT = 500
    /** SVG bytes cached in one text box, all formulas together. */
    const val MAX_MATH_BYTES_PER_TEXT = 8_000_000
    val strokeWidthRange = 0.05..500.0
    val textSizeRange = 1.0..1000.0
}

/** Enums stored by their raw string. */
interface RawEnum {
    val raw: String
}

inline fun <reified E> rawEnum(s: String): E? where E : Enum<E>, E : RawEnum =
    enumValues<E>().firstOrNull { it.raw == s }

// MARK: - Paper

enum class PaperTemplate(override val raw: String, val displayName: String) : RawEnum {
    BLANK("blank", "Lisa"),
    RULED_NARROW("ruled-narrow", "Angosta"),
    RULED_MEDIUM("ruled-medium", "Media"),
    RULED_WIDE("ruled-wide", "Ancha"),
    GRID_5("grid-5", "Cuadros 5"),
    GRID_10("grid-10", "Cuadros 10"),
    DOTS("dots", "Punteada"),
    CORNELL("cornell", "Cornell"),
    STAFF("staff", "Pentagrama"),
    ISOMETRIC("isometric", "Isométrica"),
    FLASHCARDS("flashcards", "Fichas"),
    COLUMNS_2("columns-2", "2 columnas"),
    COLUMNS_3("columns-3", "3 columnas"),
    LEGAL_PAD("legal-pad", "Bloc legal"),
    CALLIGRAPHY("calligraphy", "Caligrafía"),
    GUITAR_TAB("guitar-tab", "Tablatura");

    /**
     * True for the templates added with the template bank (2027-01). Earlier versions cannot read them, so files and
     * synced records that use one are marked as newer ([LibretaVersion.exchange], [SyncStructure.syncTypeID]) and those
     * versions ask for an update.
     */
    val isSecondGeneration: Boolean get() = this !in firstGeneration

    companion object {
        fun of(s: String) = rawEnum<PaperTemplate>(s)

        /** The templates every version of Libreta knows. */
        val firstGeneration: List<PaperTemplate> =
            listOf(BLANK, RULED_NARROW, RULED_MEDIUM, RULED_WIDE, GRID_5, GRID_10, DOTS, CORNELL, STAFF, ISOMETRIC)
    }
}

/** The sections of the template pickers, in order (LibretaCore `PaperGroup`). Every template is in exactly one. */
enum class PaperGroup(val displayName: String, val templates: List<PaperTemplate>) {
    ESSENTIALS(
        "Esenciales",
        listOf(
            PaperTemplate.BLANK, PaperTemplate.RULED_NARROW, PaperTemplate.RULED_MEDIUM, PaperTemplate.RULED_WIDE, PaperTemplate.GRID_5,
            PaperTemplate.GRID_10, PaperTemplate.DOTS, PaperTemplate.ISOMETRIC, PaperTemplate.FLASHCARDS,
        ),
    ),
    WRITING(
        "Escritura",
        listOf(
            PaperTemplate.CORNELL, PaperTemplate.COLUMNS_2, PaperTemplate.COLUMNS_3, PaperTemplate.LEGAL_PAD, PaperTemplate.CALLIGRAPHY,
        ),
    ),
    MUSIC("Música", listOf(PaperTemplate.STAFF, PaperTemplate.GUITAR_TAB)),
}

enum class PaperColor(override val raw: String, val displayName: String) : RawEnum {
    WHITE("white", "Blanca"), ORGANIC("organic", "Orgánica"), YELLOW("yellow", "Amarilla"), BLACK("black", "Negra");

    companion object {
        fun of(s: String) = rawEnum<PaperColor>(s)
    }
}

enum class PaperSize(override val raw: String, val displayName: String, val portraitSize: Size?) : RawEnum {
    A4("a4", "A4", Size(595.28, 841.89)),
    LETTER("letter", "Carta", Size(612.0, 792.0)),
    A5("a5", "A5", Size(419.53, 595.28)),
    LEGAL("legal", "Legal", Size(612.0, 1008.0)),
    CUSTOM("custom", "Personalizado", null);

    companion object {
        fun of(s: String) = rawEnum<PaperSize>(s)
        val standard = listOf(A4, LETTER, A5, LEGAL)
    }
}

enum class PaperOrientation(override val raw: String) : RawEnum {
    PORTRAIT("portrait"), LANDSCAPE("landscape");

    val displayName get() = if (this == PORTRAIT) "Vertical" else "Horizontal"

    companion object {
        fun of(s: String) = rawEnum<PaperOrientation>(s)
    }
}

/** `paper_json`: `{template, color, size, orientation, margin, width, height}`. */
data class PaperSpec(
    val template: PaperTemplate,
    val color: PaperColor,
    val size: PaperSize,
    val orientation: PaperOrientation,
    val margin: Boolean,
    val width: Double,
    val height: Double,
) {
    val pageSize get() = Size(width, height)

    /** The same paper with other fields; a `custom` page keeps its size. */
    fun with(
        template: PaperTemplate? = null, color: PaperColor? = null, size: PaperSize? = null,
        orientation: PaperOrientation? = null, margin: Boolean? = null,
    ): PaperSpec {
        val t = template ?: this.template
        val c = color ?: this.color
        val m = margin ?: this.margin
        val newSize = size ?: this.size
        if (newSize == PaperSize.CUSTOM) {
            var p = custom(t, c, width, height, m)
            if (orientation != null && orientation != p.orientation) p = custom(t, c, height, width, m)
            return p
        }
        return standard(t, c, newSize, orientation ?: this.orientation, m)
    }

    val json: JsonValue
        get() = jsonObj(
            "template" to template.raw.json, "color" to color.raw.json, "size" to size.raw.json,
            "orientation" to orientation.raw.json, "margin" to margin.json, "width" to width.json, "height" to height.json,
        )

    companion object {
        /** A standard-size paper (width/height from the table and the orientation). */
        fun standard(
            template: PaperTemplate, color: PaperColor, size: PaperSize,
            orientation: PaperOrientation = PaperOrientation.PORTRAIT, margin: Boolean = false,
        ): PaperSpec {
            val s = size.portraitSize ?: PaperSize.A4.portraitSize!!
            val portrait = orientation == PaperOrientation.PORTRAIT
            return PaperSpec(
                template, color, if (size == PaperSize.CUSTOM) PaperSize.A4 else size, orientation, margin,
                if (portrait) s.width else s.height, if (portrait) s.height else s.width,
            )
        }

        /** A custom-size paper (orientation derived from the size). */
        fun custom(template: PaperTemplate, color: PaperColor, width: Double, height: Double, margin: Boolean = false) =
            PaperSpec(
                template, color, PaperSize.CUSTOM,
                if (width > height) PaperOrientation.LANDSCAPE else PaperOrientation.PORTRAIT, margin, width, height,
            )

        val default = standard(PaperTemplate.RULED_MEDIUM, PaperColor.ORGANIC, PaperSize.A4)

        /** Validates `paper_json`; standard sizes get width/height from the table. */
        fun fromJson(json: JsonValue?): PaperSpec {
            val r = JsonReader(json, "papel")
            val template = r.enumValue("template", PaperTemplate::of)
            val color = r.enumValue("color", PaperColor::of)
            val size = r.enumValue("size", PaperSize::of)
            val margin = r.bool("margin", false)
            return if (size == PaperSize.CUSTOM) {
                val w = r.double("width", 1.0..14_400.0)
                val h = r.double("height", 1.0..14_400.0)
                custom(template, color, w, h, margin)
            } else {
                val o = r.enumValue("orientation", PaperOrientation::of)
                standard(template, color, size, o, margin)
            }
        }
    }
}

// MARK: - Cover

enum class CoverDesign(override val raw: String, val displayName: String, val classicColor: String? = null) : RawEnum {
    CLASSIC_GREEN("classic-green", "Clásica", "#2F4A3A"),
    CLASSIC_BLUE("classic-blue", "Clásica", "#23395B"),
    CLASSIC_RED("classic-red", "Clásica", "#8E2C2C"),
    CLASSIC_MUSTARD("classic-mustard", "Clásica", "#C99A2E"),
    CLASSIC_GRAY("classic-gray", "Clásica", "#4A4A4F"),
    CLASSIC_PINK("classic-pink", "Clásica", "#D99AA5"),
    LINEN("linen", "Lino"),
    KRAFT("kraft", "Kraft"),
    LEATHER("leather", "Cuero"),
    GEOMETRIC("geometric", "Geométrico"),
    WAVES("waves", "Ondas"),
    DOTS("dots", "Lunares"),
    STRIPES("stripes", "Rayas"),
    TERRAZZO("terrazzo", "Terrazo"),
    GINGHAM("gingham", "Cuadrillé"),
    GRADIENT("gradient", "Degradado"),
    PHOTO("photo", "Foto"),
    NONE("none", "Sin portada");

    val isClassic get() = raw.startsWith("classic-")

    companion object {
        fun of(s: String) = rawEnum<CoverDesign>(s)

        /** The 16 vector designs in picker order. */
        val vectorDesigns = values().filter { it != PHOTO && it != NONE }
    }
}

/** `cover_json`: `{design, color, showTitle, imageAssetId?}`. */
data class CoverSpec(
    val design: CoverDesign,
    val color: String = design.classicColor ?: "#2F4A3A",
    val showTitle: Boolean = true,
    val imageAssetId: String? = null,
) {
    val json: JsonValue
        get() {
            val o = linkedMapOf("design" to design.raw.json, "color" to color.json, "showTitle" to showTitle.json)
            imageAssetId?.let { o["imageAssetId"] = it.json }
            return JsonValue.Obj(o)
        }

    fun validate() {
        fromJson(json)
    }

    companion object {
        val default = CoverSpec(CoverDesign.CLASSIC_GREEN)

        /** Swift `CoverSpec(design:color:)` with a nil color. */
        fun of(design: CoverDesign, color: String? = null, showTitle: Boolean = true, imageAssetId: String? = null) =
            CoverSpec(design, color ?: design.classicColor ?: "#2F4A3A", showTitle, imageAssetId)

        fun fromJson(json: JsonValue?): CoverSpec {
            val r = JsonReader(json, "portada")
            val design = r.enumValue("design", CoverDesign::of)
            val c = r.string("color")
            val rgba = RGBAColor.parse(c) ?: throw r.fail("color", "no es un color #RRGGBB: $c")
            val showTitle = r.bool("showTitle", true)
            var image = r.optionalString("imageAssetId")
            if (image != null && !IdGenerator.isAssetId(image)) throw r.fail("imageAssetId", "no es un sha256")
            if (design == CoverDesign.PHOTO && image == null) throw r.fail("imageAssetId", "es obligatorio con la portada foto")
            if (design != CoverDesign.PHOTO) image = null
            return CoverSpec(design, rgba.hexRGB, showTitle, image)
        }
    }
}

/** `background_json`: `null | {kind:"pdf", assetId, pageIndex} | {kind:"image", assetId}`. */
sealed class PageBackground {
    object None : PageBackground() {
        override val assetId: String? get() = null
        override fun toString() = "none"
    }
    data class Pdf(override val assetId: String, val pageIndex: Int) : PageBackground()
    data class Image(override val assetId: String) : PageBackground()

    /** The asset drawn behind the page (null for none). */
    abstract val assetId: String?

    val json: JsonValue
        get() = when (this) {
            None -> JsonValue.Null
            is Pdf -> jsonObj("kind" to "pdf".json, "assetId" to assetId.json, "pageIndex" to pageIndex.json)
            is Image -> jsonObj("kind" to "image".json, "assetId" to assetId.json)
        }

    companion object {
        fun fromJson(json: JsonValue?): PageBackground {
            if (json == null || json.isNull) return None
            val r = JsonReader(json, "fondo")
            val asset = r.string("assetId")
            if (!IdGenerator.isAssetId(asset)) throw r.fail("assetId", "no es un sha256")
            return when (val k = r.string("kind")) {
                "pdf" -> {
                    val i = r.long("pageIndex")
                    if (i !in 0 until 100_000) throw r.fail("pageIndex", "fuera de rango")
                    Pdf(asset, i.toInt())
                }
                "image" -> Image(asset)
                else -> throw r.fail("kind", "no válido: $k")
            }
        }
    }
}

// MARK: - Elements

enum class ElementKind(override val raw: String) : RawEnum {
    STROKE("stroke"), TEXT("text"), IMAGE("image");

    companion object {
        fun of(s: String) = rawEnum<ElementKind>(s)
    }
}

enum class InkTool(override val raw: String, val displayName: String) : RawEnum {
    BALLPOINT("ballpoint", "Bolígrafo"),
    FOUNTAIN("fountain", "Pluma"),
    PENCIL("pencil", "Lápiz"),
    MARKER("marker", "Marcador"),
    HIGHLIGHTER("highlighter", "Resaltador");

    companion object {
        fun of(s: String) = rawEnum<InkTool>(s)
    }
}

/** A fitted shape (`data_json.shape`): `{kind, params}`. */
data class StrokeShape(val kind: String, val params: JsonValue) {
    val json: JsonValue get() = jsonObj("kind" to kind.json, "params" to params)
}

/** `data_json` of a stroke: `{tool, color:"#RRGGBBAA", width, shape?}`. */
/**
 * Stroke style (LibretaCore `StrokeStyle`). `grain`: pencil grain seed carried by strokes that are not their original
 * element (eraser pieces, duplicates, pastes, copied pages, imported notebooks), so they keep the grain they were
 * drawn with; null → the element id's seed. Stored as `"grain"`: 16 lowercase hex digits (an unsigned 64-bit value).
 */
data class StrokeStyle(
    val tool: InkTool, val color: String, val width: Double, val shape: StrokeShape? = null, val grain: Long? = null,
) {
    val rgba: RGBAColor get() = RGBAColor.parse(color) ?: RGBAColor.black

    val json: JsonValue
        get() {
            val o = linkedMapOf("tool" to tool.raw.json, "color" to color.json, "width" to width.json)
            shape?.let { o["shape"] = it.json }
            grain?.let { o["grain"] = grainHex(it).json }
            return JsonValue.Obj(o)
        }

    companion object {
        /** Swift `StrokeStyle(tool:color:width:shape:)`: the color is normalized when it parses. */
        fun of(tool: InkTool, color: String, width: Double, shape: StrokeShape? = null) =
            StrokeStyle(tool, RGBAColor.parse(color)?.hex ?: color, width, shape)

        /** `grain` as stored: 16 lowercase hex digits. */
        fun grainHex(seed: Long): String = java.lang.Long.toUnsignedString(seed, 16).padStart(16, '0')

        fun fromJson(json: JsonValue?): StrokeStyle {
            val r = JsonReader(json, "trazo")
            val tool = r.enumValue("tool", InkTool::of)
            val c = r.string("color")
            val rgba = RGBAColor.parse(c) ?: throw r.fail("color", "no es un color: $c")
            val width = r.double("width", Limits.strokeWidthRange)
            val shape = if (r.has("shape")) {
                val s = JsonReader(r.value("shape"), "trazo.shape")
                StrokeShape(s.string("kind"), s.value("params") ?: JsonValue.Null)
            } else null
            val grain = if (r.has("grain")) {
                val g = r.string("grain")
                if (g.length != 16 || !g.all { it in '0'..'9' || it in 'a'..'f' }) throw r.fail("grain", "no es una semilla")
                java.lang.Long.parseUnsignedLong(g, 16)
            } else null
            return StrokeStyle(tool, rgba.hex, width, shape, grain)
        }
    }
}

/** One typeset formula cached in a text element (`math[]`). */
data class MathCache(
    val tex: String, val display: Boolean, val svg: String,
    val width: Double, val height: Double, val depth: Double,
) {
    val json: JsonValue
        get() = jsonObj(
            "tex" to tex.json, "display" to display.json, "svg" to svg.json,
            "width" to width.json, "height" to height.json, "depth" to depth.json,
        )

    companion object {
        fun fromJson(json: JsonValue?): MathCache {
            val r = JsonReader(json, "fórmula")
            val tex = r.string("tex")
            val display = r.bool("display", false)
            val svg = r.string("svg")
            if (utf8Length(svg) > Limits.MAX_MATH_SVG_BYTES) throw r.fail("svg", "demasiado grande")
            return MathCache(
                tex, display, svg,
                r.double("width", 0.0..Limits.MAX_COORDINATE), r.double("height", 0.0..Limits.MAX_COORDINATE),
                r.double("depth", -Limits.MAX_COORDINATE..Limits.MAX_COORDINATE),
            )
        }
    }
}

enum class TextMode(override val raw: String) : RawEnum { MARKDOWN("markdown"), PLAIN("plain") }
enum class TextFont(override val raw: String) : RawEnum { SYSTEM("system"), SERIF("serif"), MONO("mono"), HAND("hand") }
enum class TextAlign(override val raw: String) : RawEnum { LEFT("left"), CENTER("center"), RIGHT("right"), JUSTIFY("justify") }

/** `data_json` of a text element. */
data class TextData(
    val frame: Rect,
    val markdown: String,
    val mode: TextMode = TextMode.MARKDOWN,
    val font: TextFont = TextFont.SYSTEM,
    val size: Double = 14.0,
    val color: String = "#1C1C1EFF",
    val align: TextAlign = TextAlign.LEFT,
    val math: List<MathCache> = emptyList(),
) {
    val json: JsonValue
        get() = jsonObj(
            "frame" to frame.json, "markdown" to markdown.json, "mode" to mode.raw.json, "font" to font.raw.json,
            "size" to size.json, "color" to color.json, "align" to align.raw.json, "math" to JsonValue.Arr(math.map { it.json }),
        )

    /** Text indexed for search. */
    val searchText: String get() = if (mode == TextMode.PLAIN) markdown else MarkdownPlain.plainText(markdown)

    /** Cached formulas over the SVG parsing budget left out (LibretaCore `droppingOverBudgetMath`); applied when stored or imported. */
    fun droppingOverBudgetMath(): TextData =
        if (math.all { MathSvg.withinBudget(it.svg) }) this else copy(math = math.filter { MathSvg.withinBudget(it.svg) })

    companion object {
        fun of(
            frame: Rect, markdown: String, mode: TextMode = TextMode.MARKDOWN, font: TextFont = TextFont.SYSTEM,
            size: Double = 14.0, color: String = "#1C1C1EFF", align: TextAlign = TextAlign.LEFT, math: List<MathCache> = emptyList(),
        ) = TextData(frame, markdown, mode, font, size, RGBAColor.parse(color)?.hex ?: color, align, math)

        fun fromJson(json: JsonValue?): TextData {
            val r = JsonReader(json, "texto")
            val frame = r.rect("frame")
            val markdown = r.string("markdown")
            if (utf8Length(markdown) > Limits.MAX_TEXT_BYTES) throw r.fail("markdown", "demasiado largo")
            val mode = if (r.has("mode")) r.enumValue("mode") { rawEnum<TextMode>(it) } else TextMode.MARKDOWN
            val font = if (r.has("font")) r.enumValue("font") { rawEnum<TextFont>(it) } else TextFont.SYSTEM
            val size = if (r.has("size")) r.double("size", Limits.textSizeRange) else 14.0
            val c = if (r.has("color")) r.string("color") else "#1C1C1EFF"
            val rgba = RGBAColor.parse(c) ?: throw r.fail("color", "no es un color: $c")
            val align = if (r.has("align")) r.enumValue("align") { rawEnum<TextAlign>(it) } else TextAlign.LEFT
            val math = if (r.has("math")) r.array("math").map { MathCache.fromJson(it) } else emptyList()
            if (math.size > Limits.MAX_FORMULAS_PER_TEXT) {
                throw r.fail("math", "demasiadas fórmulas (máximo ${Limits.MAX_FORMULAS_PER_TEXT})")
            }
            if (math.sumOf { utf8Length(it.svg).toLong() } > Limits.MAX_MATH_BYTES_PER_TEXT) {
                throw r.fail("math", "las fórmulas ocupan demasiado")
            }
            return TextData(frame, markdown, mode, font, size, rgba.hex, align, math)
        }
    }
}

/** `data_json` of an image element. */
data class ImageData(val frame: Rect, val rotation: Double = 0.0, val crop: Rect? = null, val assetId: String) {
    val json: JsonValue
        get() {
            val o = linkedMapOf("frame" to frame.json, "rotation" to rotation.json, "assetId" to assetId.json)
            crop?.let { o["crop"] = it.json }
            return JsonValue.Obj(o)
        }

    /** Axis-aligned bounds of the rotated frame. */
    val bounds: Rect
        get() {
            if (rotation % 360.0 == 0.0) return frame
            val c = frame.center
            val t = AffineTransform.translation(-c.x, -c.y)
                .concatenating(AffineTransform.rotation(rotation * Math.PI / 180))
                .concatenating(AffineTransform.translation(c.x, c.y))
            val corners = listOf(
                Point(frame.minX, frame.minY), Point(frame.maxX, frame.minY),
                Point(frame.maxX, frame.maxY), Point(frame.minX, frame.maxY),
            ).map { t.apply(it) }
            return Rect.bounding(corners)!!
        }

    companion object {
        fun fromJson(json: JsonValue?): ImageData {
            val r = JsonReader(json, "imagen")
            val frame = r.rect("frame")
            val rotation = if (r.has("rotation")) r.double("rotation", -36_000.0..36_000.0) else 0.0
            val crop = if (r.has("crop")) r.rect("crop") else null
            val assetId = r.string("assetId")
            if (!IdGenerator.isAssetId(assetId)) throw r.fail("assetId", "no es un sha256")
            return ImageData(frame, rotation, crop, assetId)
        }
    }
}

/** What an element is. */
sealed class ElementContent {
    class Stroke(val style: StrokeStyle, val blob: ByteArray) : ElementContent() {
        override fun equals(other: Any?) = other is Stroke && other.style == style && other.blob.contentEquals(blob)
        override fun hashCode() = style.hashCode() * 31 + blob.contentHashCode()
        override fun toString() = "Stroke($style, ${blob.size} bytes)"
    }
    data class Text(val data: TextData) : ElementContent()
    data class Image(val data: ImageData) : ElementContent()

    val kind: ElementKind
        get() = when (this) {
            is Stroke -> ElementKind.STROKE
            is Text -> ElementKind.TEXT
            is Image -> ElementKind.IMAGE
        }

    val dataJson: JsonValue
        get() = when (this) {
            is Stroke -> style.json
            is Text -> data.json
            is Image -> data.json
        }

    val strokeBlob: ByteArray? get() = (this as? Stroke)?.blob
    val assetId: String? get() = (this as? Image)?.data?.assetId

    /**
     * The content of element `id` for a copy with another id: a pencil stroke without its own `grain` gets `id`'s
     * seed, so the copy keeps the grain it was drawn with (LibretaCore `keepingGrain(of:)`). Others unchanged.
     */
    fun keepingGrain(id: String): ElementContent {
        if (this !is Stroke || style.tool != InkTool.PENCIL || style.grain != null) return this
        return Stroke(style.copy(grain = InkGeometry.seed(id)), blob)
    }

    /** Over-budget cached formulas dropped ([TextData.droppingOverBudgetMath]); other content unchanged. */
    fun droppingOverBudgetMath(): ElementContent = if (this is Text) Text(data.droppingOverBudgetMath()) else this

    /** Decoded points of a stroke (null for text and images). */
    fun strokePoints(): List<StrokePoint>? = (this as? Stroke)?.let { StrokeBlob.decode(it.blob).points }

    /** Stored bounds: strokes = point bounds grown by 1.5 × width; text = frame; image = rotated frame's box. */
    fun bounds(): Rect = when (this) {
        is Stroke -> {
            val pts = StrokeBlob.decode(blob).points
            val r = Rect.bounding(pts.map { Point(it.x, it.y) })
            r?.outsetBy(StrokeBounds.inflation(style))?.extentStable ?: Rect.zero
        }
        is Text -> data.frame.extentStable
        is Image -> data.bounds.extentStable
    }

    companion object {
        fun stroke(style: StrokeStyle, points: List<StrokePoint>): ElementContent = Stroke(style, StrokeBlob.encode(points))

        /** Validates and decodes stored/imported data. */
        fun of(kind: ElementKind, data: JsonValue?, strokeBlob: ByteArray?): ElementContent = when (kind) {
            ElementKind.STROKE -> {
                val style = StrokeStyle.fromJson(data)
                val blob = strokeBlob ?: invalid("Trazo sin puntos")
                val points = StrokeBlob.decode(blob).points
                if (points.isEmpty()) invalid("Trazo sin puntos")
                Stroke(style, blob)
            }
            ElementKind.TEXT -> Text(TextData.fromJson(data))
            ElementKind.IMAGE -> Image(ImageData.fromJson(data))
        }
    }
}

object StrokeBounds {
    fun inflation(style: StrokeStyle): Double = style.width * 1.5
}

// MARK: - Rows

data class Folder(
    val id: String, val parentId: String?, val title: String, val sortKey: String,
    val createdAt: Long, val updatedAt: Long, val deletedAt: Long? = null,
) {
    val json: JsonValue
        get() = jsonObj(
            "id" to id.json, "parentId" to JsonValue.str(parentId), "title" to title.json, "sortKey" to sortKey.json,
            "createdAt" to createdAt.json, "updatedAt" to updatedAt.json, "deletedAt" to JsonValue.long(deletedAt),
        )
}

data class Notebook(
    val id: String, val folderId: String?, val title: String, val cover: CoverSpec, val defaultPaper: PaperSpec,
    val favorite: Boolean, val sortKey: String, val createdAt: Long, val updatedAt: Long, val openedAt: Long?,
    val deletedAt: Long?, val lastPageId: String?,
) {
    val json: JsonValue
        get() = jsonObj(
            "id" to id.json, "folderId" to JsonValue.str(folderId), "title" to title.json, "cover" to cover.json,
            "defaultPaper" to defaultPaper.json, "favorite" to favorite.json, "sortKey" to sortKey.json,
            "createdAt" to createdAt.json, "updatedAt" to updatedAt.json, "openedAt" to JsonValue.long(openedAt),
            "deletedAt" to JsonValue.long(deletedAt), "lastPageId" to JsonValue.str(lastPageId),
        )
}

data class Page(
    val id: String, val notebookId: String, val sortKey: String, val paper: PaperSpec,
    val background: PageBackground = PageBackground.None, val bookmarked: Boolean = false,
    val createdAt: Long, val updatedAt: Long, val deletedAt: Long? = null,
) {
    val json: JsonValue
        get() = jsonObj(
            "id" to id.json, "notebookId" to notebookId.json, "sortKey" to sortKey.json, "paper" to paper.json,
            "background" to background.json, "bookmarked" to bookmarked.json, "createdAt" to createdAt.json,
            "updatedAt" to updatedAt.json, "deletedAt" to JsonValue.long(deletedAt),
        )

    companion object {
        fun fromJson(json: JsonValue?): Page {
            val r = JsonReader(json, "página")
            return Page(
                r.string("id"), r.string("notebookId"), r.string("sortKey"), PaperSpec.fromJson(r.value("paper")),
                PageBackground.fromJson(r.value("background")), r.bool("bookmarked", false), r.long("createdAt"),
                r.long("updatedAt"), r.optionalLong("deletedAt"),
            )
        }
    }
}

data class Element(
    val id: String, val pageId: String, val zKey: String, val content: ElementContent, val bounds: Rect,
    val createdAt: Long, val updatedAt: Long,
) {
    val kind: ElementKind get() = content.kind

    fun strokePoints(): List<StrokePoint> = content.strokeBlob?.let { StrokeBlob.decode(it).points } ?: emptyList()

    /** `{id, pageId, kind, zKey, data, stroke?(base64), createdAt, updatedAt}`. */
    val json: JsonValue
        get() {
            val o = linkedMapOf(
                "id" to id.json, "pageId" to pageId.json, "kind" to kind.raw.json, "zKey" to zKey.json,
                "data" to content.dataJson, "createdAt" to createdAt.json, "updatedAt" to updatedAt.json,
            )
            content.strokeBlob?.let { o["stroke"] = Base64.getEncoder().encodeToString(it).json }
            return JsonValue.Obj(o)
        }

    companion object {
        fun fromJson(json: JsonValue?): Element {
            val r = JsonReader(json, "elemento")
            val kind = r.enumValue("kind", ElementKind::of)
            var blob: ByteArray? = null
            if (kind == ElementKind.STROKE) {
                val b64 = r.string("stroke")
                if (!Base64Text.isCanonical(b64)) throw r.fail("stroke", "no es base64 válido")
                blob = Base64.getDecoder().decode(b64)
            }
            val content = ElementContent.of(kind, r.value("data"), blob)
            return Element(
                r.string("id"), r.string("pageId"), r.string("zKey"), content, content.bounds(),
                r.long("createdAt"), r.long("updatedAt"),
            )
        }
    }
}

data class Asset(
    val id: String, val mime: String, val byteSize: Long, val width: Int?, val height: Int?,
    val pageCount: Int?, val createdAt: Long,
) {
    val json: JsonValue
        get() = jsonObj(
            "id" to id.json, "mime" to mime.json, "byteSize" to byteSize.json, "width" to JsonValue.int(width),
            "height" to JsonValue.int(height), "pageCount" to JsonValue.int(pageCount), "createdAt" to createdAt.json,
        )
}

/** Canonical base64: standard alphabet, length multiple of 4, `=` padding only at the end (≤ 2). */
object Base64Text {
    fun isCanonical(s: String): Boolean {
        if (s.length % 4 != 0) return false
        var padding = 0
        for (c in s) {
            if (c == '=') {
                padding++
                if (padding > 2) return false
            } else if (padding > 0 || !isAlphabet(c)) {
                return false
            }
        }
        return true
    }

    private fun isAlphabet(c: Char) = c in 'A'..'Z' || c in 'a'..'z' || c in '0'..'9' || c == '+' || c == '/'

    fun encode(b: ByteArray): String = Base64.getEncoder().encodeToString(b)

    /** Decodes canonical base64 (null when not canonical or not decodable). */
    fun decode(s: String): ByteArray? = if (!isCanonical(s)) null else try {
        Base64.getDecoder().decode(s)
    } catch (e: IllegalArgumentException) {
        null
    }
}

enum class NotebookSort(override val raw: String) : RawEnum {
    MODIFIED("modified"), CREATED("created"), NAME("name"), MANUAL("manual");

    companion object {
        fun of(s: String) = rawEnum<NotebookSort>(s)
    }
}

sealed class NotebookFilter {
    object All : NotebookFilter()
    data class InFolder(val folderId: String?) : NotebookFilter()
    object Favorites : NotebookFilter()
    data class Recent(val limit: Int) : NotebookFilter()
    object Trash : NotebookFilter()
}

data class NotebookSummary(val notebook: Notebook, val pageCount: Int, val firstPage: Page?)

internal fun utf8Length(s: String): Int {
    var n = 0
    var i = 0
    while (i < s.length) {
        val c = s[i]
        n += when {
            c.code < 0x80 -> 1
            c.code < 0x800 -> 2
            Character.isHighSurrogate(c) && i + 1 < s.length && Character.isLowSurrogate(s[i + 1]) -> { i++; 4 }
            else -> 3
        }
        i++
    }
    return n
}
