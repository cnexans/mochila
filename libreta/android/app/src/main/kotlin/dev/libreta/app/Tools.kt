package dev.libreta.app

import android.content.Context
import dev.libreta.core.CanonicalJson
import dev.libreta.core.EraserMode
import dev.libreta.core.EraserSize
import dev.libreta.core.InkGeometry
import dev.libreta.core.InkTool
import dev.libreta.core.JsonValue
import dev.libreta.core.LassoFilter
import dev.libreta.core.PaperColor
import dev.libreta.core.PaperPalette
import dev.libreta.core.RGBAColor
import dev.libreta.core.FittedShape
import dev.libreta.core.Point
import dev.libreta.core.ShapeFitter
import dev.libreta.core.ShapeKind
import dev.libreta.core.json
import dev.libreta.core.jsonObj
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

/**
 * Editor tools of the toolbar (docs/SPEC.md "UI": mano, bolígrafo, pluma, lápiz, marcador, resaltador, goma, lazo,
 * escritura a texto, formas, texto, fórmula, imagen). Fórmula and Imagen are actions, not modes.
 */
enum class EditorTool(val raw: String, val displayName: String) {
    /**
     * «Mano»: every pointer (S Pen, finger, mouse) only navigates — drag scrolls, pinch zooms; it never creates, selects,
     * moves or edits anything (docs/SPEC.md "UI", **Mano**). First in the tool bar.
     */
    HAND("hand", "Mano"),
    BALLPOINT("ballpoint", "Bolígrafo"),
    FOUNTAIN("fountain", "Pluma"),
    PENCIL("pencil", "Lápiz"),
    MARKER("marker", "Marcador"),
    HIGHLIGHTER("highlighter", "Resaltador"),
    ERASER("eraser", "Goma"),
    LASSO("lasso", "Lazo"),
    /** «Escritura a texto»: writes with the ballpoint; after a pause the ink becomes typed text (ML Kit, on device). */
    HANDWRITING("handwriting", "Escritura a texto"),
    SHAPES("shapes", "Formas"),
    TEXT("text", "Texto");

    /** The ink tool of pen tools (shapes draw with the ballpoint's look). */
    val inkTool: InkTool?
        get() = when (this) {
            BALLPOINT -> InkTool.BALLPOINT
            FOUNTAIN -> InkTool.FOUNTAIN
            PENCIL -> InkTool.PENCIL
            MARKER -> InkTool.MARKER
            HIGHLIGHTER -> InkTool.HIGHLIGHTER
            SHAPES -> InkTool.BALLPOINT
            HANDWRITING -> InkTool.BALLPOINT
            else -> null
        }

    val drawsInk: Boolean get() = inkTool != null

    /** What TalkBack reads for the tool's button (the label, or more for «Mano»). */
    val accessibilityLabel: String get() = if (this == HAND) "Mano: desplazar y ampliar" else displayName

    companion object {
        fun of(raw: String?) = values().firstOrNull { it.raw == raw }
    }
}

enum class LassoMode(val raw: String, val displayName: String) {
    FREEFORM("freeform", "Lazo libre"), RECTANGLE("rectangle", "Rectangular");

    companion object {
        fun of(raw: String?) = values().firstOrNull { it.raw == raw }
    }
}

/** A saved pen («Plumas favoritas»): tool + color + width. */
data class PenPreset(val tool: EditorTool, val color: String, val width: Double) {
    val label: String get() = "${tool.displayName} ${InkPalette.name(color).lowercase()} ${Formatting.points(width)}"
}

data class NamedColor(val name: String, val hex: String)

/** The 12-color palette and the default favorites (same as the Apple apps). */
object InkPalette {
    val colors = listOf(
        NamedColor("Negro", "#1C1C1E"),
        NamedColor("Gris", "#8E8E93"),
        NamedColor("Azul tinta", "#1F2A44"),
        NamedColor("Azul", "#2B59C3"),
        NamedColor("Celeste", "#4FA3D9"),
        NamedColor("Verde", "#2E7D4F"),
        NamedColor("Verde lima", "#8BC34A"),
        NamedColor("Amarillo", "#F4C842"),
        NamedColor("Naranja", "#E8833A"),
        NamedColor("Rojo", "#C8352E"),
        NamedColor("Rosa", "#E0679A"),
        NamedColor("Violeta", "#7A4BC8"),
    )

    val defaultFavorites = listOf("#1C1C1E", "#1F2A44", "#2B59C3", "#C8352E", "#2E7D4F", "#F4C842")

    fun name(hex: String): String {
        val key = hex.take(7).uppercase()
        colors.firstOrNull { it.hex == key }?.let { return it.name }
        if (key == "#F5F5F5") return "Blanco"
        return "Color $key"
    }

    /** `#RRGGBB` (uppercase) of any accepted hex, null if invalid. */
    fun normalized(hex: String): String? {
        var s = hex.trim().uppercase()
        if (!s.startsWith("#")) s = "#$s"
        return RGBAColor.parse(s)?.hexRGB
    }
}

/** Current tool and its settings, persisted in the app's preferences (in memory only under tests). */
data class ToolSettings(
    val tool: EditorTool = EditorTool.BALLPOINT,
    val previousTool: EditorTool = EditorTool.ERASER,
    /** Width per ink tool (points). */
    val widths: Map<String, Double> = emptyMap(),
    /** Color per ink tool (`#RRGGBB`); absent = automatic (the paper's default ink: black, white on «Negra»). */
    val colors: Map<String, String> = emptyMap(),
    val favoriteColors: List<String> = InkPalette.defaultFavorites,
    val recentColors: List<String> = emptyList(),
    val favoritePens: List<PenPreset> = emptyList(),
    val eraserMode: EraserMode = EraserMode.STROKE,
    val eraserSize: EraserSize = EraserSize.M,
    val lassoMode: LassoMode = LassoMode.FREEFORM,
    val lassoFilter: LassoFilter = LassoFilter.ALL,
    val highlighterStraight: Boolean = false,
    /** «Formas»: the shape drawn by dragging (null = «Ajustar al trazo», the drawn ink is fitted). */
    val shapeKind: ShapeKind? = null,
    /** «Dibujar con el dedo»: null = automatic (fingers draw until a stylus is seen). */
    val fingerDrawing: Boolean? = null,
    val stylusSeen: Boolean = false,
    /** «Ajustar a los renglones» («Texto»): new boxes on ruled paper write on the rule of the line tapped (`RuledText`). */
    val snapTextToRules: Boolean = true,
) {
    val fingerDraws: Boolean get() = fingerDrawing ?: !stylusSeen

    fun width(tool: InkTool): Double = widths[tool.raw] ?: InkGeometry.widthPresets(tool)[1]

    /** `#RRGGBB` of the tool on paper of `paper` color. */
    fun color(tool: InkTool, paper: PaperColor): String {
        colors[tool.raw]?.let { return it }
        if (tool == InkTool.HIGHLIGHTER) return "#F4C842"
        return PaperPalette.colors(paper).defaultInk.hexRGB
    }

    val json: JsonValue
        get() = jsonObj(
            "tool" to tool.raw.json, "previousTool" to previousTool.raw.json,
            "widths" to JsonValue.Obj(widths.mapValues { it.value.json }),
            "colors" to JsonValue.Obj(colors.mapValues { it.value.json }),
            "favoriteColors" to JsonValue.Arr(favoriteColors.map { it.json }),
            "recentColors" to JsonValue.Arr(recentColors.map { it.json }),
            "favoritePens" to JsonValue.Arr(favoritePens.map { jsonObj("tool" to it.tool.raw.json, "color" to it.color.json, "width" to it.width.json) }),
            "eraserMode" to eraserMode.raw.json, "eraserSize" to eraserSize.raw.json, "lassoMode" to lassoMode.raw.json,
            "lassoFilter" to JsonValue.Arr(lassoFilter.names.map { it.json }), "highlighterStraight" to highlighterStraight.json,
            "shapeKind" to (shapeKind?.raw?.json ?: JsonValue.Null),
            "fingerDrawing" to (fingerDrawing?.json ?: JsonValue.Null), "stylusSeen" to stylusSeen.json,
            "snapTextToRules" to snapTextToRules.json,
        )

    companion object {
        fun fromJson(v: JsonValue): ToolSettings = runCatching {
            ToolSettings(
                tool = EditorTool.of(v["tool"]?.stringValue) ?: EditorTool.BALLPOINT,
                previousTool = EditorTool.of(v["previousTool"]?.stringValue) ?: EditorTool.ERASER,
                widths = v["widths"]?.objectValue?.mapNotNull { (k, x) -> x.doubleValue?.let { k to it } }?.toMap() ?: emptyMap(),
                colors = v["colors"]?.objectValue?.mapNotNull { (k, x) -> x.stringValue?.let { k to it } }?.toMap() ?: emptyMap(),
                favoriteColors = v["favoriteColors"]?.arrayValue?.mapNotNull { it.stringValue }?.takeIf { it.isNotEmpty() }
                    ?: InkPalette.defaultFavorites,
                recentColors = v["recentColors"]?.arrayValue?.mapNotNull { it.stringValue } ?: emptyList(),
                favoritePens = v["favoritePens"]?.arrayValue?.mapNotNull { p ->
                    val t = EditorTool.of(p["tool"]?.stringValue) ?: return@mapNotNull null
                    PenPreset(t, p["color"]?.stringValue ?: return@mapNotNull null, p["width"]?.doubleValue ?: return@mapNotNull null)
                } ?: emptyList(),
                eraserMode = EraserMode.of(v["eraserMode"]?.stringValue ?: "") ?: EraserMode.STROKE,
                eraserSize = EraserSize.of(v["eraserSize"]?.stringValue ?: "") ?: EraserSize.M,
                lassoMode = LassoMode.of(v["lassoMode"]?.stringValue) ?: LassoMode.FREEFORM,
                lassoFilter = v["lassoFilter"]?.arrayValue?.mapNotNull { it.stringValue }?.let { LassoFilter.of(it) } ?: LassoFilter.ALL,
                highlighterStraight = v["highlighterStraight"]?.boolValue ?: false,
                shapeKind = v["shapeKind"]?.stringValue?.let { ShapeKind.of(it) }?.takeIf { it in ExplicitShapes.kinds },
                fingerDrawing = v["fingerDrawing"]?.boolValue,
                stylusSeen = v["stylusSeen"]?.boolValue ?: false,
                snapTextToRules = v["snapTextToRules"]?.boolValue ?: true,
            )
        }.getOrDefault(ToolSettings())
    }
}

/** The process-wide tool settings (shared by every editor, like a pen case). */
object Tools {
    private val _state = MutableStateFlow(ToolSettings())
    val state: StateFlow<ToolSettings> = _state
    private var context: Context? = null
    private var loaded = false

    fun load(context: Context) {
        this.context = context.applicationContext
        if (loaded) return
        loaded = true
        if (LibraryConfig.ephemeralSettings) return
        val raw = prefs()?.getString("tools", null) ?: return
        _state.value = ToolSettings.fromJson(runCatching { JsonValue.parse(raw) }.getOrNull() ?: return)
    }

    /** Back to the defaults (tests). */
    fun reset() {
        _state.value = ToolSettings()
    }

    private fun prefs() = context?.getSharedPreferences("libreta", Context.MODE_PRIVATE)

    fun update(change: (ToolSettings) -> ToolSettings) {
        val old = _state.value
        var new = change(old)
        if (new.tool != old.tool) new = new.copy(previousTool = old.tool)
        if (new == old) return
        _state.value = new
        if (!LibraryConfig.ephemeralSettings) prefs()?.edit()?.putString("tools", CanonicalJson.string(new.json))?.apply()
    }

    fun select(tool: EditorTool) = update { it.copy(tool = tool) }

    fun setWidth(tool: InkTool, width: Double) = update { it.copy(widths = it.widths + (tool.raw to width.coerceIn(0.2, 24.0))) }

    fun setColor(tool: InkTool, hex: String) {
        val c = InkPalette.normalized(hex) ?: return
        update { s ->
            val recents = (listOf(c) + s.recentColors.filter { it != c }).take(8)
            s.copy(colors = s.colors + (tool.raw to c), recentColors = recents)
        }
    }

    fun toggleFavoriteColor(hex: String) {
        val c = InkPalette.normalized(hex) ?: return
        update { s -> s.copy(favoriteColors = if (c in s.favoriteColors) s.favoriteColors - c else (s.favoriteColors + c).take(10)) }
    }

    fun saveFavoritePen(paper: PaperColor) {
        update { s ->
            val ink = s.tool.inkTool ?: return@update s
            val pen = PenPreset(s.tool, s.color(ink, paper), s.width(ink))
            if (pen in s.favoritePens) s else s.copy(favoritePens = (s.favoritePens + pen).takeLast(8))
        }
    }

    fun removeFavoritePen(pen: PenPreset) = update { it.copy(favoritePens = it.favoritePens - pen) }

    fun applyPen(pen: PenPreset) {
        val ink = pen.tool.inkTool ?: return
        update { s -> s.copy(tool = pen.tool, colors = s.colors + (ink.raw to pen.color), widths = s.widths + (ink.raw to pen.width)) }
    }

    fun stylusSeen() {
        if (!_state.value.stylusSeen) update { it.copy(stylusSeen = true) }
    }
}

/**
 * «Formas» with a chosen shape (same as the Apple apps' `explicitShape`): the shape spans the drag from where the pen
 * landed to where it is, stored like a fitted shape (clean points + `shape {kind, params}`).
 */
object ExplicitShapes {
    val kinds = listOf(ShapeKind.LINE, ShapeKind.ARROW, ShapeKind.RECTANGLE, ShapeKind.ELLIPSE, ShapeKind.TRIANGLE)

    fun make(kind: ShapeKind, a: Point, b: Point): FittedShape? {
        fun pts(vararg p: Pair<Double, Double>) = JsonValue.Arr(p.map { JsonValue.Arr(listOf(it.first.json, it.second.json)) })
        val params: JsonValue = when (kind) {
            ShapeKind.LINE -> jsonObj("x1" to a.x.json, "y1" to a.y.json, "x2" to b.x.json, "y2" to b.y.json)
            ShapeKind.ARROW -> {
                val len = a.distance(b)
                jsonObj("x1" to a.x.json, "y1" to a.y.json, "x2" to b.x.json, "y2" to b.y.json, "head" to maxOf(6.0, minOf(24.0, len * 0.2)).json)
            }
            ShapeKind.RECTANGLE -> jsonObj("points" to pts(a.x to a.y, b.x to a.y, b.x to b.y, a.x to b.y))
            ShapeKind.TRIANGLE -> jsonObj("points" to pts((a.x + b.x) / 2 to a.y, b.x to b.y, a.x to b.y))
            ShapeKind.ELLIPSE, ShapeKind.CIRCLE -> jsonObj(
                "cx" to ((a.x + b.x) / 2).json, "cy" to ((a.y + b.y) / 2).json, "rx" to (kotlin.math.abs(b.x - a.x) / 2).json,
                "ry" to (kotlin.math.abs(b.y - a.y) / 2).json, "rotation" to 0.0.json,
            )
            ShapeKind.POLYGON -> return null
        }
        if (a.distance(b) < 2) return null
        val points = ShapeFitter.points(kind, params)
        if (points.size < 2) return null
        return FittedShape(kind, params, points)
    }
}
