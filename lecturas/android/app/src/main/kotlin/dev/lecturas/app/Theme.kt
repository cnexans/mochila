package dev.lecturas.app

import android.content.Context
import android.graphics.Typeface
import android.graphics.fonts.FontVariationAxis
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp

/**
 * Lecturas' look (docs/SPEC.md «Architecture» Look, in tune with Libreta and Lienzo): warm paper ground, light bars,
 * the blue accent; Inter for the chrome, STIX Two Text for titles and book text, Caveat for handwriting text boxes.
 */
@Immutable
data class Palette(
    val ground: Color, val bar: Color, val surface: Color, val chip: Color, val border: Color, val text: Color,
    val secondary: Color, val accent: Color, val accentText: Color, val accentSoft: Color, val dark: Boolean,
)

val LightPalette = Palette(
    ground = Color(0xFFE9E6E0), bar = Color(0xFFFBFAF7), surface = Color(0xFFF4F1EB), chip = Color(0xFFECE8E0),
    border = Color(0xFFDDD8CF), text = Color(0xFF1D1D1F), secondary = Color(0xFF5F5C58), accent = Color(0xFF2B59C3),
    accentText = Color(0xFF1E428F), accentSoft = Color(0xFFE3EAF8), dark = false,
)

val DarkPalette = Palette(
    ground = Color(0xFF1C1B19), bar = Color(0xFF262523), surface = Color(0xFF2C2B28), chip = Color(0xFF34322F),
    border = Color(0xFF3A3835), text = Color(0xFFF2EFE9), secondary = Color(0xFFA8A39A), accent = Color(0xFF6E93E6),
    accentText = Color(0xFFA9C1F2), accentSoft = Color(0xFF2A3450), dark = true,
)

val LocalPalette = staticCompositionLocalOf { LightPalette }

/** The bundled fonts (shared/fonts, OFL-1.1; Caveat from ../libreta/shared/fonts), loaded from assets. */
object Fonts {
    private lateinit var appContext: Context
    private val cache = HashMap<String, Typeface>()

    fun init(context: Context) {
        appContext = context.applicationContext
    }

    /** A bundled typeface (`wght` axis for the variable files). */
    fun typeface(file: String, weight: Int = 400, italic: Boolean = false): Typeface {
        val key = "$file|$weight|$italic"
        synchronized(cache) { cache[key]?.let { return it } }
        val tf = if (!::appContext.isInitialized) Typeface.create(Typeface.SERIF, weight, italic) else runCatching {
            Typeface.Builder(appContext.assets, "fonts/$file")
                .setFontVariationSettings(arrayOf(FontVariationAxis("wght", weight.toFloat())))
                .setWeight(weight).setItalic(italic).build()
        }.getOrNull() ?: Typeface.create(Typeface.SERIF, weight, italic)
        synchronized(cache) { cache[key] = tf }
        return tf
    }

    fun serif(weight: Int = 500, italic: Boolean = false) =
        typeface(if (italic) "STIXTwoText-Italic-Variable.ttf" else "STIXTwoText-Variable.ttf", weight, italic)

    fun sans(weight: Int = 400) = typeface("InterVariable.ttf", weight)

    /** The static cover fonts whose metrics the core's cover layout uses (shared/fonts/metrics). */
    val coverTitle: Typeface get() = typeface("STIXTwoText-SemiBold.ttf", 600)
    val coverAuthor: Typeface get() = typeface("Inter-Medium.ttf", 500)
    val hand: Typeface get() = typeface("Caveat-Variable.ttf", 500)

    val Inter: FontFamily by lazy { FontFamily(androidx.compose.ui.text.font.Typeface(sans(400))) }
    val InterMedium: FontFamily by lazy { FontFamily(androidx.compose.ui.text.font.Typeface(sans(500))) }
    val InterSemiBold: FontFamily by lazy { FontFamily(androidx.compose.ui.text.font.Typeface(sans(600))) }
    val Stix: FontFamily by lazy { FontFamily(androidx.compose.ui.text.font.Typeface(serif(500))) }
    val StixSemiBold: FontFamily by lazy { FontFamily(androidx.compose.ui.text.font.Typeface(serif(600))) }
}

@Composable
fun LecturasTheme(content: @Composable () -> Unit) {
    val dark = isSystemInDarkTheme()
    val p = if (dark) DarkPalette else LightPalette
    val scheme = if (dark) darkColorScheme(
        primary = p.accent, onPrimary = Color.White, primaryContainer = p.accentSoft, onPrimaryContainer = p.accentText,
        background = p.ground, onBackground = p.text, surface = p.bar, onSurface = p.text, surfaceVariant = p.chip,
        onSurfaceVariant = p.secondary, outline = p.border, outlineVariant = p.border, surfaceContainer = p.surface,
        surfaceContainerHigh = p.surface, surfaceContainerLow = p.bar, secondaryContainer = p.accentSoft,
        onSecondaryContainer = p.accentText,
    ) else lightColorScheme(
        primary = p.accent, onPrimary = Color.White, primaryContainer = p.accentSoft, onPrimaryContainer = p.accentText,
        background = p.ground, onBackground = p.text, surface = p.bar, onSurface = p.text, surfaceVariant = p.chip,
        onSurfaceVariant = p.secondary, outline = p.border, outlineVariant = p.border, surfaceContainer = p.surface,
        surfaceContainerHigh = p.surface, surfaceContainerLow = p.bar, secondaryContainer = p.accentSoft,
        onSecondaryContainer = p.accentText,
    )
    val base = Typography()
    val inter = Fonts.Inter
    val typography = Typography(
        displayLarge = base.displayLarge.copy(fontFamily = Fonts.Stix), displayMedium = base.displayMedium.copy(fontFamily = Fonts.Stix),
        displaySmall = base.displaySmall.copy(fontFamily = Fonts.Stix), headlineLarge = base.headlineLarge.copy(fontFamily = Fonts.Stix),
        headlineMedium = base.headlineMedium.copy(fontFamily = Fonts.Stix), headlineSmall = base.headlineSmall.copy(fontFamily = Fonts.StixSemiBold),
        titleLarge = base.titleLarge.copy(fontFamily = Fonts.StixSemiBold), titleMedium = base.titleMedium.copy(fontFamily = Fonts.InterSemiBold),
        titleSmall = base.titleSmall.copy(fontFamily = Fonts.InterSemiBold), bodyLarge = base.bodyLarge.copy(fontFamily = inter),
        bodyMedium = base.bodyMedium.copy(fontFamily = inter), bodySmall = base.bodySmall.copy(fontFamily = inter),
        labelLarge = base.labelLarge.copy(fontFamily = Fonts.InterMedium), labelMedium = base.labelMedium.copy(fontFamily = Fonts.InterMedium),
        labelSmall = base.labelSmall.copy(fontFamily = Fonts.InterMedium),
    )
    // The system bars' icons follow the palette: the activity handles uiMode changes itself (no recreation), so the
    // style enableEdgeToEdge() picked at creation would keep dark icons on the dark bars (review round 2).
    val view = androidx.compose.ui.platform.LocalView.current
    if (!view.isInEditMode) {
        androidx.compose.runtime.SideEffect {
            val window = view.context.activity()?.window ?: return@SideEffect
            androidx.core.view.WindowCompat.getInsetsController(window, view).apply {
                isAppearanceLightStatusBars = !dark
                isAppearanceLightNavigationBars = !dark
            }
        }
    }
    CompositionLocalProvider(LocalPalette provides p) {
        MaterialTheme(colorScheme = scheme, typography = typography, content = content)
    }
}

object Type {
    val serifTitle = TextStyle(fontFamily = Fonts.StixSemiBold, fontSize = 22.sp)
    val small = TextStyle(fontFamily = Fonts.Inter, fontSize = 12.sp)
    val caption = TextStyle(fontFamily = Fonts.InterSemiBold, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, letterSpacing = 0.6.sp)
}

fun hexColor(hex: String, alpha: Float? = null): Color {
    val h = hex.removePrefix("#")
    val v = h.take(6).toLongOrNull(16) ?: 0x808080
    val a = if (h.length >= 8) (h.substring(6, 8).toIntOrNull(16) ?: 255) / 255f else 1f
    return Color((v or 0xFF000000).toInt()).copy(alpha = alpha ?: a)
}

fun hexArgb(hex: String, alpha: Int? = null): Int {
    val h = hex.removePrefix("#")
    val v = (h.take(6).toLongOrNull(16) ?: 0x808080).toInt()
    val a = alpha ?: if (h.length >= 8) (h.substring(6, 8).toIntOrNull(16) ?: 255) else 255
    return (a shl 24) or (v and 0xFFFFFF)
}
