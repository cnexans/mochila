package dev.libreta.app

import androidx.compose.runtime.Composable
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

/**
 * Window width classes (Material 3 breakpoints), so phones, foldables and tablets each get a layout made for them
 * (docs/SPEC.md "UI": foldable/large-screen adaptive):
 * - COMPACT (< 600 dp): phones — modal library drawer, thumbnails in a bottom sheet, actions in «Más opciones»;
 * - MEDIUM (600–839 dp): unfolded foldables, tablets in portrait — larger covers, the editor's actions in the top bar,
 *   the thumbnails rail on demand, the new-notebook sheet in two panes;
 * - EXPANDED (≥ 840 dp): tablets — permanent library sidebar, thumbnails rail shown, and from [ONE_ROW_TOOLBAR_DP]
 *   the tool bar and its contextual row side by side (more of the page stays visible).
 */
enum class WidthClass {
    COMPACT, MEDIUM, EXPANDED;

    companion object {
        const val MEDIUM_DP = 600
        const val EXPANDED_DP = 840
        /** Wide enough for the tools and the contextual row in one bar. */
        const val ONE_ROW_TOOLBAR_DP = 1100

        fun of(widthDp: Int): WidthClass = when {
            widthDp >= EXPANDED_DP -> EXPANDED
            widthDp >= MEDIUM_DP -> MEDIUM
            else -> COMPACT
        }

        /** Smallest width of a cover in the library grid. */
        fun coverMinWidth(c: WidthClass): Dp = when (c) {
            COMPACT -> 150.dp
            MEDIUM -> 172.dp
            EXPANDED -> 196.dp
        }
    }
}

/** The current window's width class. */
@Composable
fun widthClass(): WidthClass = WidthClass.of(LocalConfiguration.current.screenWidthDp)

/** The current window's width in dp. */
@Composable
fun widthDp(): Int = LocalConfiguration.current.screenWidthDp
