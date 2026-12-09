package dev.libreta.app

import androidx.test.ext.junit.runners.AndroidJUnit4
import dev.libreta.core.PaperChange
import dev.libreta.core.PaperColor
import dev.libreta.core.PaperGeometry
import dev.libreta.core.PaperOrientation
import dev.libreta.core.PaperPalette
import dev.libreta.core.PaperSize
import dev.libreta.core.PaperSpec
import dev.libreta.core.PaperTemplate
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

/** CA11: the 320 paper combinations render from the core's geometry; a paper change keeps content in place. */
@RunWith(AndroidJUnit4::class)
class PaperTest : EditorTestBase() {
    @Test
    fun ca11_all320PaperCombinationsRender() {
        openEditor()
        val render = model.render
        var n = 0
        for (t in PaperTemplate.values()) for (c in PaperColor.values()) for (s in PaperSize.standard) for (o in PaperOrientation.values()) {
            val spec = PaperSpec.standard(t, c, s, o)
            val bmp = render.renderPage(PaperGeometry.displayList(spec), spec, 300)
            assertEquals("$spec aspect", spec.height / spec.width, bmp.height.toDouble() / bmp.width, 0.02)
            val paper = PaperPalette.colors(c).paper.argb
            val pixels = IntArray(bmp.width * bmp.height).also { bmp.getPixels(it, 0, bmp.width, 0, 0, bmp.width, bmp.height) }
            val paperShare = pixels.count { it == paper }.toDouble() / pixels.size
            assertTrue("$t/$c/$s/$o: mostly paper ($paperShare)", paperShare > 0.2)
            if (t != PaperTemplate.BLANK) assertTrue("$t/$c: template lines drawn", pixels.any { it != paper })
            else assertTrue("blank is plain ($paperShare)", paperShare > 0.98)
            bmp.recycle()
            n++
        }
        assertEquals(320, n)
    }

    @Test
    fun ca11_changingPaperKeepsContentInPlace() {
        openEditor()
        val (p1, p2) = pageIds
        penLine(p1, 100.0, 100.0, 400.0, 300.0)
        penLine(p2, 120.0, 140.0, 380.0, 200.0)
        waitElements(p1, 1); waitElements(p2, 1)
        val before = (elements(p1) + elements(p2)).associate { it.id to it.bounds.json.toString() }
        // This page only.
        ui { model.setPaper(PaperChange(template = PaperTemplate.DOTS, color = PaperColor.BLACK), PaperScope.PAGE) }
        eventually(what = "page paper") { storePages().first { it.id == p1 }.paper.takeIf { it.template == PaperTemplate.DOTS } }
        assertEquals(PaperTemplate.BLANK, storePages().first { it.id == p2 }.paper.template)
        // The whole notebook, size and orientation too.
        ui { model.setPaper(PaperChange(template = PaperTemplate.GRID_5, size = PaperSize.LETTER, orientation = PaperOrientation.LANDSCAPE), PaperScope.ALL) }
        eventually(what = "notebook paper") {
            storePages().takeIf { ps -> ps.all { it.paper.template == PaperTemplate.GRID_5 && it.paper.orientation == PaperOrientation.LANDSCAPE } }
        }
        val after = (elements(p1) + elements(p2)).associate { it.id to it.bounds.json.toString() }
        assertEquals("content does not move", before, after)
        ui { model.undo() }
        eventually(what = "undo paper") { storePages().takeIf { ps -> ps.first { it.id == p2 }.paper.template == PaperTemplate.BLANK } }
    }
}
