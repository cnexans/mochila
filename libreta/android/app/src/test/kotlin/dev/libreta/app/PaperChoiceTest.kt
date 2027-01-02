package dev.libreta.app

import dev.libreta.core.PaperColor
import dev.libreta.core.PaperSize
import dev.libreta.core.PaperSpec
import dev.libreta.core.PaperTemplate
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Review round 2: «Línea de margen» belongs to ruled paper (as on Mac and iPad). */
class PaperChoiceTest {
    @Test
    fun marginStaysOnlyOnRuledPaper() {
        val ruled = PaperSpec.standard(PaperTemplate.RULED_MEDIUM, PaperColor.WHITE, PaperSize.A4).with(margin = true)
        assertTrue(ruled.margin)
        assertTrue("ruled to ruled keeps it", ruled.choosingTemplate(PaperTemplate.RULED_NARROW).margin)
        val grid = ruled.choosingTemplate(PaperTemplate.GRID_5)
        assertFalse("stored off for other templates", grid.margin)
        assertEquals(PaperTemplate.GRID_5, grid.template)
        // Columns and legal pad have rules (text snaps to them) but not the optional margin.
        for (t in listOf(PaperTemplate.COLUMNS_2, PaperTemplate.COLUMNS_3, PaperTemplate.LEGAL_PAD)) assertFalse(t.raw, ruled.choosingTemplate(t).margin)
        assertFalse("and does not come back by itself", grid.choosingTemplate(PaperTemplate.RULED_WIDE).margin)
    }
}
