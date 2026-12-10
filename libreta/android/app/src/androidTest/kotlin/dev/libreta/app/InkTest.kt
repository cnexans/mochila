package dev.libreta.app

import android.graphics.PointF
import android.view.MotionEvent
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.libreta.core.ElementContent
import dev.libreta.core.InkTool
import dev.libreta.core.JsonValue
import dev.libreta.core.LibraryLocation
import dev.libreta.core.LibretaStore
import dev.libreta.core.elements
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import kotlin.math.abs

/** CA2 (five tools with pressure/tilt, byte-equal after relaunch), CA4 (palm rejection, pan/zoom), CA6 (draw-and-hold). */
@RunWith(AndroidJUnit4::class)
class InkTest : EditorTestBase() {
    private val penTools = listOf(EditorTool.BALLPOINT, EditorTool.FOUNTAIN, EditorTool.PENCIL, EditorTool.MARKER, EditorTool.HIGHLIGHTER)

    @Test
    fun ca2_fiveToolsDrawWithPressureAndTilt_identicalAfterRelaunch() {
        openEditor()
        val page = pageIds[0]
        penTools.forEachIndexed { i, tool ->
            ui { Tools.select(tool) }
            penLine(page, 80.0, 100.0 + i * 60, 420.0, 130.0 + i * 60)
            waitElements(page, i + 1, "stroke ${tool.raw}")
        }
        settle()
        val strokes = elements(page)
        assertEquals(penTools.map { it.inkTool!! }.toSet(), strokes.map { (it.content as ElementContent.Stroke).style.tool }.toSet())
        for (e in strokes) {
            val pts = e.strokePoints()
            assertTrue("${e.id}: points", pts.size >= 5)
            assertTrue("pressure recorded", pts.all { it.pressure != null })
            val pressures = pts.mapNotNull { it.pressure }
            assertTrue("pressure varies: $pressures", pressures.max() - pressures.min() > 0.2)
            assertTrue("tilt recorded", pts.all { it.tilt in 25.0..35.0 })
            val style = (e.content as ElementContent.Stroke).style
            if (style.tool != InkTool.HIGHLIGHTER) assertTrue("azimuth from orientation 45°: ${pts.map { it.azimuth }}", pts.all { abs(it.azimuth - 315) <= 1.5 })
        }
        val blobs = strokes.associate { it.id to (it.content as ElementContent.Stroke).blob }

        // Relaunch: a new activity and a fresh connection to the same library.
        compose.activityRule.scenario.recreate()
        val location = LibraryLocation(LibraryConfig.root(InstrumentationRegistry.getInstrumentation().targetContext))
        LibretaStore(location).use { fresh ->
            val again = fresh.elements(page)
            assertEquals(blobs.keys, again.map { it.id }.toSet())
            for (e in again) assertTrue("blob ${e.id} byte-equal", blobs[e.id]!!.contentEquals((e.content as ElementContent.Stroke).blob))
        }
        val v = openEditor()
        eventually(what = "strokes shown after relaunch") { v.model.loadedElements(page).size.takeIf { it == 5 } }
    }

    @Test
    fun ca4_fingersDoNotInkOnceAPenIsSeen_twoFingersPanAndZoom() {
        val v = openEditor()
        val page = pageIds[0]
        // With fingers alone (no pen yet), a finger draws (finger-drawing mode is automatic).
        Stylus.fingerDrag(screen(page, 100.0, 100.0), screen(page, 300.0, 120.0))
        waitElements(page, 1, "finger stroke before any pen")
        // A pen appears: from now on fingers navigate.
        penLine(page, 100.0, 200.0, 300.0, 220.0)
        waitElements(page, 2)
        assertTrue(Tools.state.value.stylusSeen)
        Stylus.fingerDrag(screen(page, 100.0, 400.0), screen(page, 300.0, 300.0))
        settle()
        assertEquals("a finger (palm) does not ink", 2, elements(page).size)

        // A palm resting before the pen lands: the pen still writes, the palm leaves nothing.
        Stylus.penWithPalm(screen(page, 500.0, 700.0), Stylus.line(screen(page, 100.0, 500.0), screen(page, 300.0, 520.0)))
        waitElements(page, 3, "pen stroke with a resting palm")
        val pts = elements(page).maxBy { it.createdAt }.strokePoints()
        assertTrue("the stroke is the pen's (pressure), not the palm's", pts.all { it.pressure != null } && pts.all { it.x < 320 })
        val zoom0 = v.zoom
        val c = screen(page, 300.0, 400.0)
        Stylus.pinch(c, 200f, 520f)
        settle()
        assertTrue("pinch zooms: ${v.zoom}", v.zoom > zoom0 * 1.6)
        val before = screen(page, 300.0, 400.0)
        Stylus.pinch(PointF(c.x, c.y), 300f, 300f, pan = PointF(-150f, -200f))
        settle()
        val after = screen(page, 300.0, 400.0)
        assertTrue("two fingers pan: $before -> $after", after.y < before.y - 100 && after.x < before.x - 60)
        assertEquals("navigation never inks", 3, elements(page).size)
        // Zoom range 25 %–800 %.
        ui { v.setZoom(100.0) }
        assertEquals(NotebookView.MAX_ZOOM, v.zoom, 1e-9)
        ui { v.setZoom(0.01) }
        assertEquals(NotebookView.MIN_ZOOM, v.zoom, 1e-9)
    }

    /**
     * Review round 4: the pen's `AXIS_ORIENTATION` is stored as azimuth = (270° + orientation) mod 360 (SPEC, Android
     * app), every sample; it used to be stored as 270 whatever the pen's orientation.
     */
    @Test
    fun penOrientationIsStoredAsAzimuth() {
        openEditor()
        val page = pageIds[0]
        ui { Tools.select(EditorTool.BALLPOINT) }
        val cases = listOf(-90f to 180.0, 90f to 0.0, 45f to 315.0, 180f to 90.0, -37.5f to 232.5)
        cases.forEachIndexed { i, (orientation, _) ->
            Stylus.stroke(Stylus.line(screen(page, 80.0, 100.0 + i * 60), screen(page, 420.0, 120.0 + i * 60), orientationDeg = orientation))
            waitElements(page, i + 1, "stroke with orientation $orientation")
        }
        settle()
        val strokes = elements(page).sortedBy { it.strokePoints().first().y }
        cases.forEachIndexed { i, (orientation, azimuth) ->
            val pts = strokes[i].strokePoints()
            for (p in pts) {
                // The blob keeps 256 steps per turn (1.4°); 0 and 360 are the same direction.
                val d = abs(((p.azimuth - azimuth) % 360 + 540) % 360 - 180)
                assertTrue("orientation $orientation° → azimuth ${p.azimuth}, expected $azimuth", d <= 1.5)
            }
        }
    }

    @Test
    fun ca2_penButtonAndEraserEndErase() {
        openEditor()
        val page = pageIds[0]
        penLine(page, 100.0, 100.0, 400.0, 100.0)
        penLine(page, 100.0, 200.0, 400.0, 200.0)
        waitElements(page, 2)
        // The S Pen's side button held: the pen erases (stroke eraser by default).
        penLine(page, 250.0, 70.0, 250.0, 130.0, button = true)
        waitElements(page, 1, "stroke erased with the side button")
        // TOOL_TYPE_ERASER (the pen's eraser end) also erases.
        penLine(page, 250.0, 170.0, 250.0, 230.0, tool = MotionEvent.TOOL_TYPE_ERASER)
        waitElements(page, 0, "stroke erased with the eraser end")
    }

    @Test
    fun hoverShowsACursorWithoutInking() {
        val v = openEditor()
        val page = pageIds[0]
        Stylus.hover(screen(page, 200.0, 200.0))
        settle()
        assertEquals(0, elements(page).size)
        Stylus.hoverExit(screen(page, 200.0, 200.0))
        assertNotNull(v)
    }

    /** CA6: the recorded fixtures (conformance/ink/shapes.json) replayed with the pen, held still at the end. */
    @Test
    fun ca6_drawAndHoldSnapsToShapes() {
        openEditor()
        val page = pageIds[0]
        val ctx = InstrumentationRegistry.getInstrumentation().context
        val cases = JsonValue.parse(ctx.assets.open("ink/shapes.json").readBytes())["cases"]!!.arrayValue!!
        val wanted = listOf("line", "arrow", "rectangle", "ellipse", "triangle")
        var count = 0
        for (name in wanted) {
            val case = cases.first { it["name"]?.stringValue == name && it["fn"]?.stringValue == "shape.fit" }
            val input = case["in"]!!
            val expect = input["expect"]!!.stringValue!!
            val pts = input["points"]!!.arrayValue!!.map { p -> p.arrayValue!!.map { it.doubleValue!! } }
            // Fit the recording into the top of the page.
            val minX = pts.minOf { it[0] }
            val minY = pts.minOf { it[1] }
            val maxX = pts.maxOf { it[0] }
            val maxY = pts.maxOf { it[1] }
            val k = minOf(1.0, 360.0 / maxOf(1.0, maxX - minX), 300.0 / maxOf(1.0, maxY - minY))
            val samples = pts.filterIndexed { i, _ -> i % 2 == 0 || i == pts.size - 1 }.map { p ->
                Stylus.Sample(screen(page, 100 + (p[0] - minX) * k, 100 + (p[1] - minY) * k), p[2].toFloat(), p[3].toFloat())
            }
            Stylus.stroke(samples, stepMs = 8, holdMs = 750)
            count++
            val e = waitElements(page, count, "shape $name").maxBy { it.createdAt }
            val shape = (e.content as ElementContent.Stroke).style.shape
            assertNotNull("$name snapped to a shape", shape)
            assertEquals(name, expect, shape!!.kind)
            ui { model.undo() }
            count--
            waitElements(page, count)
        }
    }
}
