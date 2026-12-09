package dev.libreta.app

import androidx.test.ext.junit.runners.AndroidJUnit4
import dev.libreta.core.ElementContent
import dev.libreta.core.EraserMode
import dev.libreta.core.ElementKind
import dev.libreta.core.JsonValue
import dev.libreta.core.Rect
import dev.libreta.core.TextData
import dev.libreta.core.elements
import dev.libreta.core.exportNotebook
import dev.libreta.core.importNotebook
import dev.libreta.core.pages
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import kotlin.math.abs

/** CA5 (erasers; lasso over a mix of elements and every selection action, each one undo step) and CA8 (images). */
@RunWith(AndroidJUnit4::class)
class EditTest : EditorTestBase() {
    private fun undo() { ui { model.undo() }; settle() }
    private fun redo() { ui { model.redo() }; settle() }

    private fun addText(page: String, markdown: String, x: Double, y: Double) {
        ui {
            model.beginText(TextSession(null, page, TextData.of(Rect(x, y, 200.0, 24.0), markdown)))
            model.endText(markdown)
        }
    }

    private fun addImage(page: String, x: Double, y: Double) {
        ui { model.insertImage(page, TestLibrary.png(120, 80), dev.libreta.core.Point(x, y)) }
    }

    @Test
    fun ca5_strokeAndPreciseEraser() {
        openEditor()
        val page = pageIds[0]
        penLine(page, 100.0, 150.0, 450.0, 150.0)
        penLine(page, 100.0, 300.0, 450.0, 300.0)
        val original = waitElements(page, 2)
        // Precise: the stroke is split in two pieces (one undo step).
        ui { Tools.select(EditorTool.ERASER); Tools.update { it.copy(eraserMode = EraserMode.PRECISE) } }
        penLine(page, 275.0, 110.0, 275.0, 190.0)
        val split = waitElements(page, 3, "precise eraser splits the stroke")
        assertTrue(split.all { it.kind == ElementKind.STROKE })
        undo()
        assertEquals(original.map { it.id }.toSet(), waitElements(page, 2).map { it.id }.toSet())
        redo()
        waitElements(page, 3)
        // Stroke eraser: the whole stroke goes.
        ui { Tools.update { it.copy(eraserMode = EraserMode.STROKE) } }
        penLine(page, 275.0, 260.0, 275.0, 340.0)
        waitElements(page, 2, "stroke eraser removes the second line")
    }

    @Test
    fun ca5_lassoSelectsAMixAndEveryActionIsOneUndoStep() {
        openEditor()
        val (page, page2) = pageIds
        penLine(page, 100.0, 120.0, 300.0, 140.0)
        ui { Tools.select(EditorTool.HIGHLIGHTER) }
        penLine(page, 100.0, 180.0, 300.0, 180.0)
        addText(page, "**Hola** $\\frac{a}{b}$", 100.0, 220.0)
        addImage(page, 200.0, 330.0)
        val all = waitElements(page, 4, "stroke, highlighter, text and image")
        assertEquals(setOf(ElementKind.STROKE, ElementKind.TEXT, ElementKind.IMAGE), all.map { it.kind }.toSet())
        val text = all.first { it.kind == ElementKind.TEXT }.content as ElementContent.Text
        assertTrue("math typeset offline", text.data.math.isNotEmpty())

        // Free-form lasso around everything.
        ui { Tools.select(EditorTool.LASSO); Tools.update { it.copy(lassoMode = LassoMode.FREEFORM) } }
        val loop = listOf(60.0 to 90.0, 460.0 to 90.0, 460.0 to 450.0, 60.0 to 450.0, 60.0 to 95.0)
        val samples = ArrayList<Stylus.Sample>()
        for (i in 0 until loop.size - 1) {
            val (ax, ay) = loop[i]; val (bx, by) = loop[i + 1]
            for (k in 0 until 8) samples += Stylus.Sample(screen(page, ax + (bx - ax) * k / 8, ay + (by - ay) * k / 8))
        }
        Stylus.stroke(samples)
        val sel = eventually(what = "lasso selection") { model.state.value.selection?.takeIf { it.ids.size == 4 } }
        assertEquals(all.map { it.id }.toSet(), sel.ids.toSet())

        // Move: drag inside the box with the pen (any tool moves a selection).
        val b = sel.bounds
        val from = screen(page, b.center.x, b.center.y)
        val to = screen(page, b.center.x + 40, b.center.y + 60)
        Stylus.stroke(Stylus.line(from, to, 10))
        eventually(what = "moved") { elements(page).first { it.kind == ElementKind.IMAGE }.bounds.takeIf { abs(it.y - all.first { e -> e.kind == ElementKind.IMAGE }.bounds.y - 60) < 3 } }
        undo()
        assertEquals(all.first { it.kind == ElementKind.IMAGE }.bounds.y, elements(page).first { it.kind == ElementKind.IMAGE }.bounds.y, 0.01)
        redo()

        // Scale with the bottom-right handle (uniform).
        ui { model.select(page, all.map { it.id }) }
        settle()
        val b2 = model.state.value.selection!!.bounds
        Stylus.stroke(Stylus.line(screen(page, b2.maxX, b2.maxY), screen(page, b2.maxX + 60, b2.maxY + 60 * b2.h / b2.w), 10))
        eventually(what = "scaled") { model.state.value.selection?.bounds?.takeIf { it.w > b2.w + 30 } }
        undo()

        // Rotate, recolor, rewidth: one step each.
        ui { model.select(page, all.map { it.id }) }
        settle()
        val beforeRotate = elements(page).associate { it.id to it.bounds.w }
        ui { model.rotateSelection(90.0) }
        settle()
        eventually(what = "rotated") { elements(page).first { it.kind == ElementKind.STROKE && (it.content as ElementContent.Stroke).style.tool != dev.libreta.core.InkTool.HIGHLIGHTER }.takeIf { abs(it.bounds.w - beforeRotate[it.id]!!) > 50 } }
        undo()
        ui { model.select(page, all.map { it.id }) }
        settle()
        ui { model.recolorSelection("#C8352E") }
        eventually(what = "recolored") {
            elements(page).filter { it.kind == ElementKind.STROKE }.takeIf { s -> s.all { (it.content as ElementContent.Stroke).style.color.startsWith("#C8352E") } }
        }
        undo()
        eventually(what = "recolor undone") { elements(page).filter { it.kind == ElementKind.STROKE }.takeIf { s -> s.none { (it.content as ElementContent.Stroke).style.color.startsWith("#C8352E") } } }
        ui { model.select(page, all.map { it.id }) }
        settle()
        ui { model.rewidthSelection(6.0) }
        eventually(what = "rewidth") { elements(page).filter { it.kind == ElementKind.STROKE }.takeIf { s -> s.all { (it.content as ElementContent.Stroke).style.width == 6.0 } } }
        undo()

        // Copy / paste to another page, duplicate, delete.
        ui { model.select(page, all.map { it.id }); }
        settle()
        ui { assertTrue(model.copySelection()) }
        ui { model.paste(page2, dev.libreta.core.Point(300.0, 300.0)) }
        waitElements(page2, 4, "pasted on page 2")
        undo()
        waitElements(page2, 0)
        ui { model.select(page, all.map { it.id }) }
        settle()
        ui { model.duplicateSelection() }
        waitElements(page, 8, "duplicated")
        undo()
        waitElements(page, 4)
        ui { model.select(page, all.map { it.id }) }
        settle()
        ui { model.deleteSelection() }
        waitElements(page, 0, "deleted")
        undo()
        waitElements(page, 4, "delete undone")

        // Rectangular lasso picks only what is inside; a tap selects one element.
        ui { Tools.update { it.copy(lassoMode = LassoMode.RECTANGLE) }; model.clearSelection() }
        Stylus.stroke(Stylus.line(screen(page, 60.0, 90.0), screen(page, 340.0, 200.0), 8))
        val rect = eventually(what = "rectangle selection") { model.state.value.selection }
        assertTrue("rectangle lasso: ${rect.ids.size}", rect.ids.size in 1..3)
        ui { model.clearSelection() }
        val img = elements(page).first { it.kind == ElementKind.IMAGE }
        Stylus.tap(screen(page, img.bounds.center.x, img.bounds.center.y))
        val tapped = eventually(what = "tap select") { model.state.value.selection }
        assertEquals(listOf(img.id), tapped.ids)
    }

    @Test
    fun ca8_imagesInsertMoveScaleRotateCropPersistAndTravel() {
        openEditor()
        val page = pageIds[0]
        addImage(page, 250.0, 300.0)
        val img = waitElements(page, 1, "image inserted").single()
        val data = (img.content as ElementContent.Image).data
        // A short pen tap selects the image (no dot is drawn).
        Stylus.tap(screen(page, img.bounds.center.x, img.bounds.center.y))
        eventually(what = "image selected") { model.state.value.selection?.takeIf { it.ids == listOf(img.id) } }
        assertEquals(1, elements(page).size)
        // Move.
        val c = img.bounds.center
        Stylus.stroke(Stylus.line(screen(page, c.x, c.y), screen(page, c.x + 50, c.y + 30), 10))
        val moved = eventually(what = "image moved") { elements(page).single().takeIf { abs(it.bounds.x - img.bounds.x - 50) < 2 } }
        // Scale.
        ui { model.select(page, listOf(img.id)) }
        settle()
        val b = model.state.value.selection!!.bounds
        Stylus.stroke(Stylus.line(screen(page, b.maxX, b.maxY), screen(page, b.maxX + 60, b.maxY + 40), 10))
        val scaled = eventually(what = "image scaled") { elements(page).single().takeIf { it.bounds.w > moved.bounds.w + 20 } }
        // Rotate 90°.
        ui { model.select(page, listOf(img.id)); }
        settle()
        ui { model.rotateSelection(90.0) }
        eventually(what = "image rotated") { elements(page).single().takeIf { abs((it.content as ElementContent.Image).data.rotation - 90) < 1e-6 || abs((it.content as ElementContent.Image).data.rotation + 270) < 1e-6 } }
        // Crop.
        ui { model.cropImage(page, img.id, Rect(10.0, 10.0, 60.0, 40.0)) }
        val cropped = eventually(what = "image cropped") { elements(page).single().takeIf { (it.content as ElementContent.Image).data.crop != null } }
        assertEquals(60.0, (cropped.content as ElementContent.Image).data.crop!!.w, 0.01)
        assertNotEquals(scaled.bounds, cropped.bounds)
        // Persists and travels inside .libreta with its asset.
        val archive = runBlocking { withContext(Libraries.dispatcher) { library.store.exportNotebook(notebookId) } }
        val json = JsonValue.parse(archive)
        assertEquals(data.assetId, json["assets"]!!.arrayValue!!.single()["id"]!!.stringValue)
        val imported = runBlocking { withContext(Libraries.dispatcher) { library.store.importNotebook(archive) } }
        val copy = runBlocking { withContext(Libraries.dispatcher) { library.store.elements(library.store.pages(imported.notebook.id)[0].id) } }
        assertEquals((cropped.content as ElementContent.Image).data, (copy.single().content as ElementContent.Image).data)
        assertNull(model.state.value.text)
        assertNotNull(model.render.assets.imageSize(data.assetId))
    }
}
