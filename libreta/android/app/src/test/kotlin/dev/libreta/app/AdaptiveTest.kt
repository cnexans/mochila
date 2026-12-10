package dev.libreta.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Review round 2: the layout breakpoints for phones, foldables and tablets (Material 3 window size classes). */
class AdaptiveTest {
    @Test
    fun widthClasses() {
        // Galaxy S26 Ultra ≈ 412 dp, Pixel 9 Pro XL 448 dp: phones.
        assertEquals(WidthClass.COMPACT, WidthClass.of(412))
        assertEquals(WidthClass.COMPACT, WidthClass.of(599))
        // Unfolded foldables (≈ 673–720 dp) and tablets in portrait (≈ 800 dp).
        assertEquals(WidthClass.MEDIUM, WidthClass.of(600))
        assertEquals(WidthClass.MEDIUM, WidthClass.of(800))
        assertEquals(WidthClass.MEDIUM, WidthClass.of(839))
        // Tablets in landscape.
        assertEquals(WidthClass.EXPANDED, WidthClass.of(840))
        assertEquals(WidthClass.EXPANDED, WidthClass.of(1280))
    }

    @Test
    fun coversGrowWithTheWindow() {
        val sizes = WidthClass.values().map { WidthClass.coverMinWidth(it).value }
        assertTrue(sizes.zipWithNext().all { (a, b) -> a < b })
        assertTrue("one-row tool bar only on expanded windows", WidthClass.ONE_ROW_TOOLBAR_DP > WidthClass.EXPANDED_DP)
    }
}
