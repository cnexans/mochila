package dev.libreta.app

import dev.libreta.core.Folder
import dev.libreta.core.PaperColor
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.ZoneOffset

/** Pure layout and wording rules of the third Android review round (the instrumented side is RoundThreeTest). */
class RoundThreeLayoutTest {
    private fun argb(hex: String) = (0xFF shl 24) or hex.removePrefix("#").toInt(16)

    /** Finding «Dark theme swatches»: black and ink blue get a visible ring on the dark toolbar, colors do not. */
    @Test
    fun swatchesCloseToTheToolbarGetARing() {
        val darkToolbar = argb("#211F26")
        val lightToolbar = argb("#F3EDF7")
        assertTrue(SwatchRing.needsRing(argb("#1C1C1E"), darkToolbar))
        assertTrue(SwatchRing.needsRing(argb("#1F2A44"), darkToolbar))
        assertFalse(SwatchRing.needsRing(argb("#2B59C3"), darkToolbar))
        assertFalse(SwatchRing.needsRing(argb("#F5F5F5"), darkToolbar))
        assertTrue(SwatchRing.needsRing(argb("#FFFFFF"), lightToolbar))
        assertFalse(SwatchRing.needsRing(argb("#1C1C1E"), lightToolbar))
        assertEquals(21.0, SwatchRing.contrast(argb("#000000"), argb("#FFFFFF")), 0.01)
    }

    /** Finding «widths and ☆ off-screen on phones»: the pens' row keeps them in view at 360 dp and up. */
    @Test
    fun penRowFitsItsWidthsAndStar() {
        for (screenDp in listOf(360, 384, 412, 448, 599)) {
            val width = screenDp - 16f // the toolbar's padding
            val gap = 4f
            val n = ContextRowFit.swatches(width, gap)
            val used = n * 36f + 36f + 8f + 3 * 36f + 36f + (n + 5) * gap
            assertTrue("$screenDp dp: $n swatches need $used dp", used <= width)
            assertTrue(n >= 2)
        }
        assertEquals(3, ContextRowFit.swatches(344f, 4f))
        assertEquals(7, ContextRowFit.swatches(1000f, 6f))
    }

    /** Finding «selection menu not clamped»: the menu never crosses the canvas edges. */
    @Test
    fun selectionMenuIsKeptInsideTheCanvas() {
        // Selection at the right edge of a 1344 px canvas: the 1000 px menu moves left.
        assertEquals(1344 - 24 - 1000 to 300, SelectionMenuPlacement.place(1100f, 300f, 1000, 150, 1344, 2400, 24))
        // Off the left and the top.
        assertEquals(24 to 24, SelectionMenuPlacement.place(-80f, -500f, 400, 150, 1344, 2400, 24))
        // Below the bottom.
        assertEquals(100 to 2400 - 24 - 150, SelectionMenuPlacement.place(100f, 2390f, 400, 150, 1344, 2400, 24))
        // Wider than the canvas: from the left margin.
        assertEquals(24 to 10 + 14, SelectionMenuPlacement.place(500f, 10f, 2000, 150, 1344, 2400, 24))
    }

    /** Finding «library parity»: folder counts include subfolders; PDF notebooks say so, as on Mac and iPad. */
    @Test
    fun libraryCardsMatchTheAppleApps() {
        val folder = Folder("f", null, "Universidad", "a", 0, 0, null)
        assertEquals(1, FolderEntry(folder, 0, 1).count)
        assertEquals(5, FolderEntry(folder, 3, 2).count)
        val now = 1_765_000_000_000L
        val plain = Formatting.notebookSubtitle(now, 3, pdf = false, now = now, zone = ZoneOffset.UTC)
        val pdf = Formatting.notebookSubtitle(now, 3, pdf = true, now = now, zone = ZoneOffset.UTC)
        assertTrue(plain.endsWith("3 pág."))
        assertEquals("$plain · PDF", pdf)
    }

    /** Finding «Negra templates look alike»: template previews on black paper are drawn on white. */
    @Test
    fun templatePreviewsStayReadableOnBlackPaper() {
        assertEquals(PaperColor.WHITE, templatePreviewColor(PaperColor.BLACK))
        for (c in listOf(PaperColor.WHITE, PaperColor.ORGANIC, PaperColor.YELLOW)) assertEquals(c, templatePreviewColor(c))
    }
}
