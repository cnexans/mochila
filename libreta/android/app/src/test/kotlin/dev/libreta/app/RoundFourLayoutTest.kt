package dev.libreta.app

import dev.libreta.core.DisplayItem
import dev.libreta.core.Folder
import dev.libreta.core.PaperColor
import dev.libreta.core.PaperGeometry
import dev.libreta.core.PaperSize
import dev.libreta.core.PaperSpec
import dev.libreta.core.PaperTemplate
import dev.libreta.core.RGBAColor
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Review round 4 (JVM): where Back goes in the library, and the legible paper swatches (the Apple apps' rule). */
class RoundFourLayoutTest {
    private fun folder(id: String, parent: String?) = Folder(id, parent, id, "a", 0, 0, null)

    @Test
    fun backGoesToTheParentFolderThenToAll() {
        val folders = listOf(folder("a", null), folder("b", "a"), folder("c", "b"))
        fun from(f: LibraryFilter) = parentFilter(LibraryState(filter = f, folders = folders))
        assertEquals(LibraryFilter.InFolder("b"), from(LibraryFilter.InFolder("c")))
        assertEquals(LibraryFilter.InFolder("a"), from(LibraryFilter.InFolder("b")))
        assertEquals(LibraryFilter.All, from(LibraryFilter.InFolder("a")))
        assertEquals(LibraryFilter.All, from(LibraryFilter.Favorites))
        assertEquals(LibraryFilter.All, from(LibraryFilter.Recent))
        assertEquals(LibraryFilter.All, from(LibraryFilter.Trash))
        // A folder whose parent is gone (trashed meanwhile) goes to «Todas».
        assertEquals(LibraryFilter.All, parentFilter(LibraryState(filter = LibraryFilter.InFolder("c"), folders = listOf(folder("c", "x")))))
    }

    private fun swatch(t: PaperTemplate, width: Double = 52.0) = PaperSwatch(PaperSpec.standard(t, PaperColor.ORGANIC, PaperSize.A5), width, 2.625)

    @Test
    fun smallSwatchesShowTheTopLeftThirdLegibly() {
        val dots = swatch(PaperTemplate.DOTS)
        assertEquals(PaperSwatch.MIN_ZOOM, dots.zoom, 1e-12)
        assertEquals(52.0 / 0.3, dots.region.w, 1e-9)
        assertEquals(dots.region.w * PaperSize.A5.portraitSize!!.height / PaperSize.A5.portraitSize!!.width, dots.region.h, 1e-9)
        // Dots at least 0.8 dp on screen (0.35 pt on paper would be 0.1 dp).
        val fill = dots.items.filterIsInstance<DisplayItem.Fill>().single()
        val xs = fill.path.commands.filterIsInstance<dev.libreta.core.PathCommand.Move>().size
        assertTrue("dots in the region: $xs", xs in 100..400)
        val first = dev.libreta.core.VectorPath(fill.path.commands.take(6)).controlBounds!!
        assertEquals("dot radius ${PaperSwatch.MIN_DOT} dp", 2 * PaperSwatch.MIN_DOT, first.w * dots.zoom, 1e-6)
        // Lines at least 0.75 dp.
        for (t in listOf(PaperTemplate.RULED_MEDIUM, PaperTemplate.GRID_5, PaperTemplate.GRID_10, PaperTemplate.STAFF) + PaperTemplate.entries.filter { it.isSecondGeneration }) {
            val s = swatch(t)
            val strokes = s.items.filterIsInstance<DisplayItem.Stroke>()
            assertTrue("$t has lines", strokes.isNotEmpty())
            for (st in strokes) assertTrue("$t line ${st.style.width * s.zoom} dp", st.style.width * s.zoom >= PaperSwatch.MIN_LINE - 1e-9)
        }
        // «Lisa» and «Cornell» show the whole page; a large preview may show it whole too.
        for (t in PaperSwatch.WHOLE_PAGE_TEMPLATES) assertEquals(PaperSize.A5.portraitSize!!.width, swatch(t).region.w, 1e-9)
        val large = PaperSwatch(PaperSpec.standard(PaperTemplate.DOTS, PaperColor.ORGANIC, PaperSize.A4), 120.0, 2.625, wholePage = true)
        assertEquals(PaperSize.A4.portraitSize!!.width, large.region.w, 1e-9)
        assertTrue(PaperGeometry.layout(PaperSpec.standard(PaperTemplate.BLANK, PaperColor.ORGANIC, PaperSize.A5)).lines.isEmpty())
    }

    @Test
    fun emphasizedMovesAwayFromThePaper() {
        val paper = RGBAColor(0xF5, 0xEF, 0xE0)
        assertEquals(RGBAColor(0xD2, 0xC2, 0xA4), PaperSwatch.emphasized(RGBAColor(0xD9, 0xCB, 0xB0), paper))
        // On «Negra» the lines get lighter; alpha is kept.
        val black = RGBAColor(0x1F, 0x1F, 0x21)
        val e = PaperSwatch.emphasized(RGBAColor(0x4A, 0x4A, 0x4E, 128), black)
        assertTrue(e.r > 0x4A && e.a == 128)
    }
}
