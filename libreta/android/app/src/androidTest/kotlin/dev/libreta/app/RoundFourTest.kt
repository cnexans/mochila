package dev.libreta.app

import android.content.pm.ActivityInfo
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.PointF
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.text.TextLayoutResult
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.lifecycle.Lifecycle
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.libreta.core.CoverDesign
import dev.libreta.core.CoverSpec
import dev.libreta.core.ElementContent
import dev.libreta.core.InkTool
import dev.libreta.core.LibraryLocation
import dev.libreta.core.LibretaStore
import dev.libreta.core.PaperColor
import dev.libreta.core.PaperSize
import dev.libreta.core.PaperSpec
import dev.libreta.core.PaperTemplate
import dev.libreta.core.Point
import dev.libreta.core.StrokePoint
import dev.libreta.core.StrokeStyle
import dev.libreta.core.addElements
import dev.libreta.core.createNotebook
import dev.libreta.core.elements
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import kotlin.math.abs

/** Regressions of the fourth Android review round (each test names the finding it pins). */
@RunWith(AndroidJUnit4::class)
class RoundFourTest : EditorTestBase() {
    private fun <T> db(block: () -> T): T = runBlocking { withContext(Libraries.dispatcher) { block() } }

    private val density get() = compose.activity.resources.displayMetrics.density

    private fun node(tag: String) = eventually(what = tag) { compose.onAllNodes(hasTestTag(tag)).fetchSemanticsNodes().firstOrNull() }

    private fun waitDrawn(v: NotebookView) {
        eventually(what = "current tiles drawn") {
            var ok = false
            ui { v.invalidate() }
            compose.waitForIdle()
            ui { ok = v.drawComplete }
            if (ok) true else null
        }
    }

    /** Runs `body` with the screen of another device (`wm size` / `wm density`), then restores the emulator's own. */
    private fun asDevice(width: Int, height: Int, density: Int, minDp: Int, maxDp: Int, body: () -> Unit) {
        try {
            DeviceState.shell("wm size ${width}x$height")
            DeviceState.shell("wm density $density")
            eventually(timeoutMs = 20_000, what = "screen of $minDp–$maxDp dp") {
                compose.activity.resources.configuration.screenWidthDp.takeIf { it in minDp..maxDp }
            }
            compose.waitForIdle()
            body()
        } finally {
            DeviceState.shell("wm size reset")
            DeviceState.shell("wm density reset")
        }
    }

    /** A notebook of `pages` blank pages on `paper`, made the one [openEditor] opens. */
    private fun useNotebook(title: String, pages: Int, paper: PaperSpec = PaperSpec.standard(PaperTemplate.BLANK, PaperColor.WHITE, PaperSize.A4)) {
        notebookId = db {
            val id = library.store.createNotebook(title, null, CoverSpec.of(CoverDesign.CLASSIC_BLUE), paper).id
            val log = dev.libreta.core.OperationLog(library.store, id)
            repeat(pages - 1) { log.addPage() }
            id
        }
    }

    private fun line(tool: InkTool, color: String, width: Double, x0: Double, y0: Double, x1: Double, y1: Double): ElementContent =
        ElementContent.stroke(StrokeStyle.of(tool, color, width), (0..20).map { k ->
            val f = k / 20.0
            StrokePoint(x0 + (x1 - x0) * f, y0 + (y1 - y0) * f, 0.6, 20.0, 0.0, k * 10.0)
        })

    private fun luminance(c: Int) = 0.2126 * Color.red(c) + 0.7152 * Color.green(c) + 0.0722 * Color.blue(c)

    /**
     * Finding «Highlighter is invisible on «Negra» paper on Android»: a yellow highlight on black paper is drawn with
     * normal blending (the core's `highlighterBlend`), in the editor's tiles and in thumbnails, so it reads as yellow,
     * not as a dark olive band; the wet highlighter uses the same blend; white paper still multiplies.
     */
    @Test
    fun highlighterShowsOnBlackPaper() {
        useNotebook("Negra", 2, PaperSpec.standard(PaperTemplate.BLANK, PaperColor.BLACK, PaperSize.A4))
        val pages = storePages()
        db {
            library.store.addElements(listOf(
                line(InkTool.HIGHLIGHTER, "#F4C84259", 16.0, 100.0, 300.0, 450.0, 300.0),
                line(InkTool.BALLPOINT, "#F5F5F5FF", 2.0, 200.0, 260.0, 200.0, 340.0),
            ), pages[0].id)
        }
        val v = openEditor()
        val page = pages[0].id
        eventually(what = "elements loaded") { model.loadedElements(page).size.takeIf { it == 2 } }
        waitDrawn(v)
        var bmp: Bitmap? = null
        var at = PointF()
        ui { bmp = v.capture(); at = v.pageToScreen(page, 330.0, 300.0) }
        val c = bmp!!.getPixel(at.x.toInt(), at.y.toInt())
        // Normal: 0.35 × #F4C842 + 0.65 × #1F1F21 ≈ (105, 90, 44); multiplied it was ≈ (30, 27, 12).
        assertTrue("highlight on «Negra» is yellow: ${Integer.toHexString(c)}", Color.red(c) > 80 && Color.green(c) > 70 && Color.red(c) - Color.blue(c) > 35)
        var off = PointF()
        ui { off = v.pageToScreen(page, 330.0, 380.0) }
        val paper = bmp!!.getPixel(off.x.toInt(), off.y.toInt())
        assertTrue("paper stays black: ${Integer.toHexString(paper)}", luminance(paper) < 50)

        // Thumbnails and previews are drawn by the same painter.
        val thumb = model.render.thumbnail(pages[0], 600)
        val k = 600 / pages[0].paper.width
        val t = thumb.getPixel((330 * k).toInt(), (300 * k).toInt())
        assertTrue("highlight in the thumbnail: ${Integer.toHexString(t)}", Color.red(t) > 80 && Color.red(t) - Color.blue(t) > 35)

        // The wet highlighter: normal on black paper, multiplied on white.
        var black: android.graphics.BlendMode? = android.graphics.BlendMode.MULTIPLY
        var white: android.graphics.BlendMode? = null
        ui {
            black = v.highlighterPaint(pages[0]).blendMode
            white = v.highlighterPaint(pages[0].copy(paper = PaperSpec.standard(PaperTemplate.BLANK, PaperColor.WHITE, PaperSize.A4))).blendMode
        }
        assertNull("wet highlighter on black paper: normal", black)
        assertEquals(android.graphics.BlendMode.MULTIPLY, white)
    }

    /**
     * Finding «Pages bottom sheet cuts off the thumbnails for notebooks with 1–3 pages»: on a 448 dp phone the sheet
     * of a 1-, 2- and 3-page notebook shows every thumbnail whole, above the navigation bar.
     */
    @Test
    fun pagesSheetShowsWholeThumbnailsForShortNotebooks() = asDevice(1344, 2992, 480, 430, 460) {
        for (n in 1..3) {
            useNotebook("Corta $n", n)
            openEditor()
            // The sheet measures its content when it opens; thumbnails drawn later (a slow page, animations on) used
            // to grow it after that and run off the screen. Held back here, they already take their final size.
            val gate = kotlinx.coroutines.CompletableDeferred<Unit>()
            RenderService.thumbnailGate = gate
            try {
                compose.onNodeWithTag("editor.pages").performClick()
                val first = node("page:1")
                assertTrue("an undrawn thumbnail already has its size: ${first.size}", first.size.height > 150 * density)
            } finally {
                RenderService.thumbnailGate = null
                gate.complete(Unit)
            }
            var screenBottom = 0
            ui {
                val decor = compose.activity.window.decorView
                val loc = IntArray(2)
                decor.getLocationOnScreen(loc)
                val nav = androidx.core.view.ViewCompat.getRootWindowInsets(decor)?.getInsets(WindowInsetsCompat.Type.navigationBars())?.bottom ?: 0
                screenBottom = loc[1] + decor.height - nav
            }
            for (i in 1..n) {
                try {
                    eventually(what = "page $i of $n whole above the navigation bar") {
                        val node = compose.onAllNodes(hasTestTag("page:$i")).fetchSemanticsNodes().firstOrNull() ?: return@eventually null
                        val bottom = node.positionOnScreen.y + node.size.height
                        if (node.size.height > 150 * density && bottom <= screenBottom + 1) true else null
                    }
                } catch (e: AssertionError) {
                    val node = compose.onAllNodes(hasTestTag("page:$i")).fetchSemanticsNodes().firstOrNull()
                    throw AssertionError("$n pages: page $i at ${node?.positionOnScreen} size ${node?.size}, screen bottom $screenBottom", e)
                }
            }
            ui { vm.closeEditor() }
            eventually(what = "library") { if (vm.screen.value is Screen.Library && view() == null) true else null }
        }
    }

    /**
     * Finding «S Pen orientation is never stored»: azimuth comes from the orientation the window received (the canvas
     * inside Compose read 0). Pinned with real injected input in `InkTest.penOrientationIsStoredAsAzimuth`; here the
     * recorder itself: values are only handed out for the event they were read from.
     */
    @Test
    fun penOrientationRecorderOnlyAnswersForItsEvent() {
        fun ev(orientation: Float): android.view.MotionEvent {
            val props = arrayOf(android.view.MotionEvent.PointerProperties().apply { id = 0; toolType = android.view.MotionEvent.TOOL_TYPE_STYLUS })
            val coords = arrayOf(android.view.MotionEvent.PointerCoords().apply { x = 10f; y = 10f; pressure = 0.5f; this.orientation = orientation })
            return android.view.MotionEvent.obtain(0, 0, android.view.MotionEvent.ACTION_DOWN, 1, props, coords, 0, 0, 1f, 1f, 0, 0,
                android.view.InputDevice.SOURCE_STYLUS, 0)
        }
        val a = ev(1.2f)
        val b = ev(-0.5f)
        PenOrientation.record(a)
        assertEquals(1.2f, PenOrientation.value(a, 0, -1)!!, 1e-6f)
        assertNull("another event", PenOrientation.value(b, 0, -1))
        assertNull("no such pointer", PenOrientation.value(a, 1, -1))
        PenOrientation.clear(a)
        assertNull("cleared after dispatch", PenOrientation.value(a, 0, -1))
        a.recycle()
        b.recycle()
    }

    /**
     * Finding «System bar icons become invisible after the system theme changes»: without recreating the activity,
     * the status and navigation bar icons follow the theme (dark icons on light bars, light icons on dark ones).
     */
    @Test
    fun systemBarIconsFollowTheThemeChange() {
        val original = DeviceState.shell("cmd uimode night").trim()
        try {
            for (night in listOf(true, false)) {
                DeviceState.shell("cmd uimode night " + if (night) "yes" else "no")
                eventually(timeoutMs = 20_000, what = "night $night") {
                    val mode = compose.activity.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK
                    (mode == if (night) Configuration.UI_MODE_NIGHT_YES else Configuration.UI_MODE_NIGHT_NO).takeIf { it }
                }
                eventually(what = "bar icons for night $night") {
                    var light = false
                    var lightNav = false
                    ui {
                        val c = WindowCompat.getInsetsController(compose.activity.window, compose.activity.window.decorView)
                        light = c.isAppearanceLightStatusBars
                        lightNav = c.isAppearanceLightNavigationBars
                    }
                    (light == !night && lightNav == !night).takeIf { it }
                }
            }
        } finally {
            DeviceState.shell("cmd uimode night " + if ("yes" in original) "yes" else if ("auto" in original) "auto" else "no")
        }
    }

    /**
     * Finding «Template previews: Punteada and Isométrica look exactly like Lisa»: at template-picker size the dots,
     * isometric and grid previews draw visible marks (the Apple apps' swatch rule), and they all differ from «Lisa».
     */
    @Test
    fun templatePreviewsCanBeToldApart() {
        val d = density.toDouble()
        fun swatch(t: PaperTemplate, color: PaperColor = PaperColor.ORGANIC) = PaperSwatch(PaperSpec.standard(t, color, PaperSize.A5), 52.0, d).render()
        fun marks(b: Bitmap, paper: Int): Int {
            var n = 0
            for (y in 0 until b.height) for (x in 0 until b.width) if (abs(luminance(b.getPixel(x, y)) - luminance(paper)) > 18) n++
            return n
        }
        fun differ(a: Bitmap, b: Bitmap): Int {
            var n = 0
            for (y in 0 until minOf(a.height, b.height)) for (x in 0 until minOf(a.width, b.width)) {
                if (abs(luminance(a.getPixel(x, y)) - luminance(b.getPixel(x, y))) > 18) n++
            }
            return n
        }
        for (color in listOf(PaperColor.ORGANIC, PaperColor.WHITE, PaperColor.YELLOW)) {
            val paper = dev.libreta.core.PaperPalette.colors(color).paper.argb
            val blank = swatch(PaperTemplate.BLANK, color)
            assertEquals("«Lisa» on $color is plain", 0, marks(blank, paper))
            val area = blank.width * blank.height
            val sheets = PaperTemplate.values().filter { it != PaperTemplate.BLANK }.associateWith { swatch(it, color) }
            for ((t, b) in sheets) {
                val m = marks(b, paper)
                assertTrue("${t.raw} on $color shows its marks: $m of $area px", m > area / 100)
            }
            val dots = sheets.getValue(PaperTemplate.DOTS)
            val iso = sheets.getValue(PaperTemplate.ISOMETRIC)
            assertTrue("«Punteada» differs from «Isométrica»", differ(dots, iso) > area / 100)
            assertTrue("«Punteada» differs from «Cuadros 5»", differ(dots, sheets.getValue(PaperTemplate.GRID_5)) > area / 50)
        }
        // A small swatch shows the top-left of the page (dots every 5 mm read as dots), «Lisa» and «Cornell» the whole page.
        val small = PaperSwatch(PaperSpec.standard(PaperTemplate.DOTS, PaperColor.WHITE, PaperSize.A5), 52.0, d)
        assertTrue("zoomed in: ${small.zoom}", small.zoom >= PaperSwatch.MIN_ZOOM && small.region.w < 200)
        val cornell = PaperSwatch(PaperSpec.standard(PaperTemplate.CORNELL, PaperColor.WHITE, PaperSize.A5), 52.0, d)
        assertEquals(PaperSize.A5.portraitSize!!.width, cornell.region.w, 1e-9)
    }

    /** Finding «Marcadas wraps mid-word in the thumbnails rail»: on a large screen both chips keep whole words. */
    @Test
    fun railChipsNeverBreakAWord() = asDevice(2560, 1600, 320, 1200, 1300) {
        openEditor()
        node("pages.grid")
        for (word in listOf("Todas", "Marcadas")) {
            val label = eventually(what = word) { compose.onAllNodes(hasText(word), useUnmergedTree = true).fetchSemanticsNodes().firstOrNull() }
            val results = ArrayList<TextLayoutResult>()
            label.config[SemanticsActions.GetTextLayoutResult].action?.invoke(results)
            val layout = results.single()
            assertEquals("«$word» on one line", 1, layout.lineCount)
            val textWidth = layout.getLineRight(0) - layout.getLineLeft(0)
            assertTrue("«$word» not cut: $textWidth px of text in ${layout.size.width} px", textWidth <= layout.size.width + 0.5f)
        }
    }

    /**
     * Finding «Strokes started outside the paper are stored on the nearest page»: a pen stroke that starts in the gray
     * beside a page stores nothing; one that starts on the page and leaves it is kept.
     */
    @Test
    fun strokesStartingOffThePaperAreIgnored() {
        val v = openEditor()
        val page = pageIds[0]
        ui { v.setZoom(0.5) }
        settle()
        var scale = 0f
        ui { scale = v.pageScreenRect(0).width() / storePages()[0].paper.width.toFloat() }
        val gutter = (NotebookView.PAPER_MARGIN_DP * density / scale) + 30.0
        penLine(page, -gutter, 300.0, -gutter + 20, 400.0)
        Thread.sleep(600)
        settle()
        assertEquals("a stroke starting beside the page stores nothing", 0, elements(page).size)
        val below = storePages()[0].paper.height + gutter
        penLine(page, 100.0, below, 300.0, below + 10)
        Thread.sleep(600)
        settle()
        assertEquals("a stroke starting below the page stores nothing", 0, elements(page).size)
        penLine(page, 200.0, 300.0, -gutter, 320.0)
        waitElements(page, 1, "a stroke that starts on the page and leaves it")
    }

    /**
     * Finding «With Dibujar con el dedo on, a palm-sized contact draws ink»: palms (40 mm, `TOOL_TYPE_PALM`) never
     * draw, even when fingers do; a finger still draws.
     */
    @Test
    fun palmsNeverDrawWithFingerDrawing() {
        openEditor()
        val page = pageIds[0]
        penLine(page, 100.0, 100.0, 300.0, 120.0)
        waitElements(page, 1)
        ui { Tools.update { it.copy(fingerDrawing = true) } }
        val fortyMm = compose.activity.resources.displayMetrics.xdpi / 25.4f * 40f
        Stylus.palmDrag(screen(page, 100.0, 300.0), screen(page, 400.0, 500.0), toolType = android.view.MotionEvent.TOOL_TYPE_FINGER, touchMajor = fortyMm)
        Stylus.palmDrag(screen(page, 100.0, 550.0), screen(page, 400.0, 650.0), toolType = 5, touchMajor = 120f)
        Thread.sleep(600)
        settle()
        assertEquals("palms draw nothing", 1, elements(page).size)
        Stylus.fingerDrag(screen(page, 100.0, 700.0), screen(page, 300.0, 720.0))
        waitElements(page, 2, "a finger draws with «Dibujar con el dedo»")
    }

    /**
     * Finding «Cambiar papel → Aplicar a radio buttons have no accessible label»: each option is one selectable row
     * with the radio role and its label (also «Después de esta página / Al final»), and tapping the label picks it.
     */
    @Test
    fun paperDialogRadiosHaveLabels() {
        openEditor()
        compose.onNodeWithTag("editor.more").performClick()
        compose.onNodeWithTag("more.paper").performClick()
        for ((s, label) in listOf("PAGE" to "Esta página", "SELECTED" to "Páginas seleccionadas", "ALL" to "Toda la libreta")) {
            val n = node("paperScope:$s")
            assertEquals(androidx.compose.ui.semantics.Role.RadioButton, n.config.getOrNull(SemanticsProperties.Role))
            assertEquals(listOf(label), n.config.getOrNull(SemanticsProperties.Text)?.map { it.text })
        }
        compose.onNodeWithTag("paperScope:ALL").performClick()
        eventually(what = "«Toda la libreta» chosen") { node("paperScope:ALL").config.getOrNull(SemanticsProperties.Selected)?.takeIf { it } }
        compose.onNodeWithText("Cancelar").performClick()
        compose.onNodeWithTag("editor.more").performClick()
        compose.onNodeWithTag("more.addPage").performClick()
        for ((tag, label) in listOf("addPage.after" to "Después de esta página", "addPage.end" to "Al final")) {
            val n = node(tag)
            assertEquals(androidx.compose.ui.semantics.Role.RadioButton, n.config.getOrNull(SemanticsProperties.Role))
            assertEquals(listOf(label), n.config.getOrNull(SemanticsProperties.Text)?.map { it.text })
        }
        compose.onNodeWithTag("addPage.end").performClick()
        compose.onNodeWithTag("dialog.confirm").performClick()
        eventually(what = "page added at the end") { storePages().takeIf { it.size == 3 } }
    }

    /**
     * Finding «text being typed is not saved when the app goes to the background»: leaving the app (ON_STOP) stores
     * the box being typed, so a process death in the background loses nothing; the font size is a handled
     * configuration change (the activity is not recreated with the box in it).
     */
    @Test
    fun typedTextIsSavedWhenTheAppStops() {
        val v = openEditor()
        val page = pageIds[0]
        ui { v.newTextBox(page, Point(80.0, 120.0), "") }
        eventually(what = "text editor") { var ok = false; ui { ok = v.textEditor != null }; ok.takeIf { it } }
        ui { v.textEditor!!.setText("Un párrafo sin guardar") }
        compose.waitForIdle()
        assertEquals("nothing stored while typing", 0, elements(page).size)
        compose.activityRule.scenario.moveToState(Lifecycle.State.CREATED)
        val location = LibraryLocation(LibraryConfig.root(InstrumentationRegistry.getInstrumentation().targetContext))
        eventually(what = "the box stored on stop") {
            LibretaStore(location).use { fresh ->
                fresh.elements(page).mapNotNull { (it.content as? ElementContent.Text)?.data?.markdown }.takeIf { it == listOf("Un párrafo sin guardar") }
            }
        }
        compose.activityRule.scenario.moveToState(Lifecycle.State.RESUMED)
        val info = compose.activity.packageManager.getActivityInfo(compose.activity.componentName, 0)
        assertTrue("fontScale handled without recreating", info.configChanges and ActivityInfo.CONFIG_FONT_SCALE != 0)
    }

    /**
     * Round 5, finding «Selected highlighter disappears on «Negra» paper»: the selection overlay draws its elements as
     * the tiles do — the highlight keeps its normal blend on black paper (yellow, not the paper's color) and default
     * ink written on day paper shows as night ink — while selected and while dragged.
     */
    @Test
    fun selectedHighlightShowsOnBlackPaper() {
        useNotebook("Negra selección", 1, PaperSpec.standard(PaperTemplate.DOTS, PaperColor.BLACK, PaperSize.A4))
        val page = storePages()[0].id
        db {
            library.store.addElements(listOf(
                line(InkTool.HIGHLIGHTER, "#F4C84259", 16.0, 100.0, 300.0, 450.0, 300.0),
                // Day ink (written on light paper, the page turned «Negra» later): drawn as #F5F5F5 here.
                line(InkTool.MARKER, "#1C1C1EFF", 6.0, 200.0, 420.0, 450.0, 420.0),
            ), page)
        }
        val v = openEditor()
        eventually(what = "elements loaded") { model.loadedElements(page).size.takeIf { it == 2 } }
        waitDrawn(v)
        fun sample(x: Double, y: Double): Int {
            var bmp: Bitmap? = null
            var at = PointF()
            ui { bmp = v.capture(); at = v.pageToScreen(page, x, y) }
            return bmp!!.getPixel(at.x.toInt(), at.y.toInt())
        }
        fun yellow(c: Int) = Color.red(c) > 80 && Color.green(c) > 70 && Color.red(c) - Color.blue(c) > 35
        val before = sample(330.0, 300.0)
        assertTrue("highlight before selecting: ${Integer.toHexString(before)}", yellow(before))
        ui { model.selectAll(page) }
        eventually(what = "selection") { model.state.value.selection?.ids?.size?.takeIf { it == 2 } }
        compose.waitForIdle()
        val selected = sample(330.0, 300.0)
        assertTrue("selected highlight on «Negra» stays yellow: ${Integer.toHexString(selected)}", yellow(selected))
        val ink = sample(330.0, 420.0)
        assertTrue("selected day ink shows light on «Negra»: ${Integer.toHexString(ink)}", luminance(ink) > 180)
        // Dragged: the same drawing, moved (the overlay's live transform).
        val from = screen(page, 330.0, 300.0)
        val to = screen(page, 330.0, 360.0)
        val down = Stylus.penDownAndMove(Stylus.line(from, to, steps = 12))
        try {
            compose.waitForIdle()
            val moved = sample(330.0, 360.0)
            assertTrue("dragged highlight stays yellow: ${Integer.toHexString(moved)}", yellow(moved))
        } finally {
            Stylus.penUp(down, Stylus.Sample(to))
        }
    }
}
