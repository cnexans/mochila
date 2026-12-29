package dev.lienzo.app

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import dev.lienzo.core.ItemColor

/** Lienzo's own palette (docs/SPEC.md "Visual style"), the same values as the Apple apps' Theme.swift. */
@Immutable
data class LienzoColors(
    val canvas: Color,
    val canvasDot: Color,
    val card: Color,
    val cardBorder: Color,
    val column: Color,
    val connection: Color,
    val selection: Color,
    val agent: Color,
    val agentText: Color,
    val reference: Color,
    val dark: Boolean,
) {
    /** Card background for a named color (null = default white card). */
    fun tint(color: ItemColor?): Color = when (color) {
        null, ItemColor.WHITE -> card
        ItemColor.YELLOW -> if (dark) Color(0xFF463F1E) else Color(0xFFFFF5C7)
        ItemColor.GREEN -> if (dark) Color(0xFF1F3A27) else Color(0xFFDDF4E1)
        ItemColor.BLUE -> if (dark) Color(0xFF1E2F4A) else Color(0xFFDDEAFF)
        ItemColor.RED -> if (dark) Color(0xFF4A2523) else Color(0xFFFFE1DE)
        ItemColor.PURPLE -> if (dark) Color(0xFF33284B) else Color(0xFFECE4FF)
    }

    /** Sticky notes have a palette of their own, more vivid; yellow unless a color was chosen. */
    fun sticky(color: ItemColor?): Color = when (color) {
        null, ItemColor.YELLOW -> if (dark) Color(0xFF6B5A14) else Color(0xFFFFE88A)
        ItemColor.GREEN -> if (dark) Color(0xFF245C36) else Color(0xFFB7EBC0)
        ItemColor.BLUE -> if (dark) Color(0xFF1F4A80) else Color(0xFFB5D8FF)
        ItemColor.RED -> if (dark) Color(0xFF7A332E) else Color(0xFFFFB8B0)
        ItemColor.PURPLE -> if (dark) Color(0xFF4B3A80) else Color(0xFFD9C6FF)
        ItemColor.WHITE -> if (dark) Color(0xFF3A3A3E) else Color(0xFFFFFFFF)
    }

    /** Swatch / connection stroke for a named color. */
    fun accent(color: ItemColor?): Color = when (color) {
        null -> if (dark) Color(0xFF55555A) else Color(0xFFC9C5BD)
        ItemColor.WHITE -> if (dark) Color(0xFF6A6A70) else Color(0xFFD9D6CF)
        ItemColor.YELLOW -> if (dark) Color(0xFFE0B530) else Color(0xFFF2C230)
        ItemColor.GREEN -> if (dark) Color(0xFF4CC26B) else Color(0xFF34A853)
        ItemColor.BLUE -> if (dark) Color(0xFF4A94FF) else Color(0xFF0A66D9)
        ItemColor.RED -> if (dark) Color(0xFFFF6B63) else Color(0xFFE5534B)
        ItemColor.PURPLE -> if (dark) Color(0xFF9B7BFF) else Color(0xFF6E4BD8)
    }

    companion object {
        val Light = LienzoColors(
            canvas = Color(0xFFF5F4F1), canvasDot = Color(0xFFD4D2CC), card = Color.White, cardBorder = Color(0xFFE4E1DA),
            column = Color(0xFFEBE9E4), connection = Color(0xFF8E8A82), selection = Color(0xFF0A66D9),
            agent = Color(0xFF6E4BD8), agentText = Color(0xFF4A2FA8), reference = Color(0xFF0A66D9), dark = false,
        )
        val Dark = LienzoColors(
            canvas = Color(0xFF1C1C1E), canvasDot = Color(0xFF3A3A3D), card = Color(0xFF2B2B2E), cardBorder = Color(0xFF3D3D41),
            column = Color(0xFF252527), connection = Color(0xFF8D8D93), selection = Color(0xFF4A94FF),
            agent = Color(0xFF9B7BFF), agentText = Color(0xFFC9B8FF), reference = Color(0xFF5AA0FF), dark = true,
        )
    }
}

val LocalLienzoColors = staticCompositionLocalOf { LienzoColors.Light }

private val LightScheme = lightColorScheme(
    primary = Color(0xFF0A66D9), onPrimary = Color.White,
    primaryContainer = Color(0xFFDCE7FB), onPrimaryContainer = Color(0xFF0A3F8F),
    secondaryContainer = Color(0xFFDCE7FB), onSecondaryContainer = Color(0xFF0A3F8F),
    tertiary = Color(0xFF6E4BD8), tertiaryContainer = Color(0xFFECE4FF), onTertiaryContainer = Color(0xFF4A2FA8),
    background = Color(0xFFF5F4F1), surface = Color(0xFFF5F4F1), onSurface = Color(0xFF1D1B20),
    surfaceContainer = Color(0xFFF0EEF3), surfaceContainerLow = Color(0xFFF7F5F2), surfaceContainerHigh = Color(0xFFECEAEE),
    onSurfaceVariant = Color(0xFF5F5C66), outline = Color(0xFFC9C6CF), outlineVariant = Color(0xFFE4E1DA),
)

private val DarkScheme = darkColorScheme(
    primary = Color(0xFF8AB4FF), onPrimary = Color(0xFF00315F),
    primaryContainer = Color(0xFF0A3F8F), onPrimaryContainer = Color(0xFFDCE7FB),
    secondaryContainer = Color(0xFF243A5E), onSecondaryContainer = Color(0xFFDCE7FB),
    tertiary = Color(0xFF9B7BFF), tertiaryContainer = Color(0xFF33284B), onTertiaryContainer = Color(0xFFE5DBFF),
    background = Color(0xFF1C1C1E), surface = Color(0xFF1C1C1E), onSurface = Color(0xFFE6E1E5),
    surfaceContainer = Color(0xFF242427), surfaceContainerLow = Color(0xFF202022), surfaceContainerHigh = Color(0xFF2B2B2E),
    onSurfaceVariant = Color(0xFFC9C5D0), outline = Color(0xFF55555A), outlineVariant = Color(0xFF3D3D41),
)

/** Material 3 with Lienzo's colors (follows the system light/dark setting). */
@Composable
fun LienzoTheme(dark: Boolean = isSystemInDarkTheme(), content: @Composable () -> Unit) {
    androidx.compose.runtime.CompositionLocalProvider(LocalLienzoColors provides if (dark) LienzoColors.Dark else LienzoColors.Light) {
        MaterialTheme(colorScheme = if (dark) DarkScheme else LightScheme, content = content)
    }
}
