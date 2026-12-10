package dev.libreta.app

import android.graphics.PointF
import android.os.SystemClock
import android.text.Spanned
import android.text.TextPaint
import android.text.style.MetricAffectingSpan
import android.view.InputDevice
import android.view.MotionEvent
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.text.TextLayoutResult
import androidx.core.view.WindowInsetsCompat
import androidx.test.ext.junit.runners.AndroidJUnit4
import dev.libreta.core.ElementContent
import dev.libreta.core.InkTool
import dev.libreta.core.PaperColor
import dev.libreta.core.Rect
import dev.libreta.core.StrokePoint
import dev.libreta.core.StrokeStyle
import dev.libreta.core.TextData
import dev.libreta.core.addElements
import dev.libreta.core.notebook
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import kotlin.math.abs

/** Regressions of the third Android review round (each test names the finding it pins). */
@RunWith(AndroidJUnit4::class)
class RoundThreeTest : EditorTestBase() {
    private fun <T> db(block: () -> T): T = runBlocking { withContext(Libraries.dispatcher) { block() } }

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

    /** A phone of 360 dp (1080 × 2340 px at 480 dpi). */
    private fun asSmallPhone(body: () -> Unit) = asDevice(1080, 2340, 480, 340, 380, body)

    private fun node(tag: String) = eventually(what = tag) { compose.onAllNodes(hasTestTag(tag)).fetchSemanticsNodes().firstOrNull() }

    private fun rootWidth(): Int {
        var w = 0
        ui { w = compose.activity.window.decorView.width }
        return w
    }

    private fun waitDrawn(v: NotebookView) {
        eventually(what = "current tiles drawn") {
            var ok = false
            ui { v.invalidate() }
            compose.waitForIdle()
            ui { ok = v.drawComplete }
            if (ok) true else null
        }
    }

    private fun pageTop(v: NotebookView): Float {
        var top = 0f
        ui { top = v.pageScreenRect(0).top }
        return top
    }

    private fun strokeAt(x: Double, y: Double): ElementContent = ElementContent.stroke(
        StrokeStyle.of(InkTool.BALLPOINT, "#1C1C1EFF", 2.0),
        (0 until 12).map { i -> StrokePoint(x + i * 4.0, y + (i % 3) * 3.0, 0.5, 20.0, 45.0, i * 10.0) },
    )

    /**
     * Finding «Selection menu is not clamped»: a mixed selection (handwriting + text) at the page's right edge keeps its
     * whole menu inside the canvas, and «Eliminar» deletes it.
     */
    @Test
    fun selectionMenuStaysOnScreenAtTheRightEdge() {
        val page = storePages()[0].id
        val ids = db {
            library.store.addElements(
                listOf(strokeAt(520.0, 400.0), ElementContent.Text(TextData(Rect(500.0, 440.0, 90.0, 40.0), "Borde"))), page,
            ).map { it.id }
        }
        openEditor()
        eventually(what = "elements loaded") { model.loadedElements(page).count { it.id in ids }.takeIf { it == 2 } }
        ui { model.select(page, ids) }
        val menu = node("selection.menu").boundsInRoot
        val canvas = node("canvas").boundsInRoot
        val delete = node("selection.delete").boundsInRoot
        assertTrue("menu $menu inside the canvas $canvas", menu.left >= canvas.left - 1 && menu.right <= canvas.right + 1)
        assertTrue("«Eliminar» $delete shown whole", delete.left >= canvas.left && delete.right <= canvas.right && delete.width > 40f)
        for (tag in listOf("selection.convert", "selection.capture", "selection.copy")) {
            val b = node(tag).boundsInRoot
            assertTrue("$tag $b inside the canvas", b.left >= canvas.left && b.right <= canvas.right)
        }
        compose.onNodeWithTag("selection.delete").performClick()
        waitElements(page, 0, "the selection deleted with «Eliminar»")
    }

    /**
     * Findings «the Negra paper chip is squeezed / clipped on phones»: at 360 dp every paper color shows whole in
     * «Cambiar papel» and «Añadir página», «Negra» can be chosen in both, and template names are not cut.
     */
    @Test
    fun everyPaperColorShowsOnASmallPhone() = asSmallPhone {
        openEditor()
        val first = storePages()[0].id
        compose.onNodeWithTag("editor.more").performClick()
        compose.onNodeWithTag("more.paper").performClick()
        val minSide = 36 * compose.activity.resources.displayMetrics.density
        for (c in PaperColor.values()) {
            val b = node("paperColor:" + c.raw).boundsInRoot
            assertTrue("${c.displayName} shown whole in «Cambiar papel»: $b", b.width >= minSide && b.height >= minSide)
        }
        val label = eventually(what = "Pentagrama") { compose.onAllNodes(hasText("Pentagrama"), useUnmergedTree = true).fetchSemanticsNodes().firstOrNull() }
        val results = ArrayList<TextLayoutResult>()
        label.config[SemanticsActions.GetTextLayoutResult].action?.invoke(results)
        val layout = results.single()
        assertFalse("«Pentagrama» overflows", layout.hasVisualOverflow)
        for (line in 0 until layout.lineCount) assertFalse("«Pentagrama» ellipsized", layout.isLineEllipsized(line))
        compose.onNodeWithTag("paperColor:black").performClick()
        compose.onNodeWithTag("dialog.confirm").performClick()
        eventually(what = "page 1 on black paper") { storePages().firstOrNull { it.id == first }?.takeIf { it.paper.color == PaperColor.BLACK } }

        compose.onNodeWithTag("editor.more").performClick()
        compose.onNodeWithTag("more.addPage").performClick()
        for (c in PaperColor.values()) {
            val b = node("paperColor:" + c.raw).boundsInRoot
            assertTrue("${c.displayName} shown whole in «Añadir página»: $b", b.width >= minSide && b.height >= minSide)
        }
        compose.onNodeWithTag("paperColor:white").performClick()
        compose.onNodeWithTag("paperColor:black").performClick()
        compose.onNodeWithTag("dialog.confirm").performClick()
        eventually(what = "a black page added") { storePages().takeIf { it.size == 3 && it[1].paper.color == PaperColor.BLACK } }
        Unit
    }

    /**
     * Findings «Insertar, the third width and ☆ off-screen on phones» and «Descargar modelo only after scrolling»: at
     * 360 dp «Insertar» is pinned in view, the pens' row shows its three widths and ☆ whole, and «Escritura a texto»
     * without the model shows «Descargar modelo» with a wrapping hint. The selection menu wraps instead of hiding
     * «Eliminar».
     */
    @Test
    fun compactToolbarKeepsItsControlsInView() = asSmallPhone {
        val page = storePages()[0].id
        val ids = db {
            library.store.addElements(
                listOf(strokeAt(500.0, 300.0), ElementContent.Text(TextData(Rect(480.0, 340.0, 100.0, 40.0), "Borde"))), page,
            ).map { it.id }
        }
        openEditor()
        val width = rootWidth()
        // The palette button draws a 26 dp circle (its touch target is larger).
        val minSide = 24 * compose.activity.resources.displayMetrics.density
        fun whole(tag: String) {
            val b = node(tag).boundsInRoot
            assertTrue("$tag shown whole: $b (screen $width px)", b.left >= 0 && b.right <= width && b.width >= minSide)
        }
        whole("tool:insert")
        compose.onNodeWithTag("tool:insert").performClick()
        node("insert.image")
        compose.onNodeWithTag("insert.formula").performClick()
        compose.waitForIdle()
        ui { view()?.finishEditing() }
        compose.waitForIdle()
        for (tag in listOf("width:0", "width:1", "width:2", "pen.saveFavorite", "colors.more")) whole(tag)

        HandwritingModel.override = null
        ui { HandwritingModel.pretendMissing = true }
        try {
            ui { Tools.select(EditorTool.HANDWRITING) }
            eventually(what = "consent dialog") { compose.onAllNodes(hasText(HandwritingModel.CONSENT)).fetchSemanticsNodes().takeIf { it.isNotEmpty() } }
            compose.onNodeWithTag("handwriting.notNow").performClick()
            whole("handwriting.getModel")
            val hint = node("handwriting.hint")
            val results = ArrayList<TextLayoutResult>()
            hint.config[SemanticsActions.GetTextLayoutResult].action?.invoke(results)
            assertTrue("the hint wraps", results.single().lineCount >= 2)
        } finally {
            ui { HandwritingModel.pretendMissing = false; Tools.select(EditorTool.BALLPOINT) }
        }

        // The selection menu on a 360 dp canvas: every action in view.
        eventually(what = "elements loaded") { model.loadedElements(page).count { it.id in ids }.takeIf { it == 2 } }
        ui { model.select(page, ids) }
        val canvas = node("canvas").boundsInRoot
        for (tag in listOf("selection.convert", "selection.color", "selection.width", "selection.copy", "selection.cut", "selection.duplicate", "selection.capture", "selection.delete")) {
            val b = node(tag).boundsInRoot
            assertTrue("$tag $b inside the canvas $canvas", b.left >= canvas.left && b.right <= canvas.right && b.width > minSide)
        }
    }

    /** Finding «Pages bottom sheet opens with the thumbnails cut off»: the first row of thumbnails shows whole. */
    @Test
    fun pagesSheetShowsWholeThumbnails() {
        openEditor()
        compose.onNodeWithTag("editor.pages").performClick()
        var screenBottom = 0
        ui {
            val decor = compose.activity.window.decorView
            val loc = IntArray(2)
            decor.getLocationOnScreen(loc)
            val nav = androidx.core.view.ViewCompat.getRootWindowInsets(decor)?.getInsets(WindowInsetsCompat.Type.navigationBars())?.bottom ?: 0
            screenBottom = loc[1] + decor.height - nav
        }
        eventually(what = "page 1 whole above the navigation bar") {
            val n = compose.onAllNodes(hasTestTag("page:1")).fetchSemanticsNodes().firstOrNull() ?: return@eventually null
            val bottom = n.positionOnScreen.y + n.size.height
            if (n.size.height > 200 && bottom <= screenBottom + 1) true else null
        }
    }

    /** Finding «no way to list bookmarked pages»: «Marcadas» in the pages panel shows the bookmarked pages only. */
    @Test
    fun pagesPanelFiltersBookmarks() {
        openEditor()
        val second = pageIds[1]
        ui { model.setBookmarked(second, true) }
        eventually(what = "bookmark stored") { storePages().firstOrNull { it.id == second }?.takeIf { it.bookmarked } }
        compose.onNodeWithTag("editor.pages").performClick()
        node("page:1")
        compose.onNodeWithTag("pages.bookmarked").performClick()
        eventually(what = "only the bookmarked page") {
            if (compose.onAllNodes(hasTestTag("page:1")).fetchSemanticsNodes().isEmpty() &&
                compose.onAllNodes(hasTestTag("page:2")).fetchSemanticsNodes().isNotEmpty()) true else null
        }
        compose.onNodeWithTag("page:2").performClick()
        eventually(what = "on page 2") { model.state.value.currentIndex.takeIf { it == 1 } }
    }

    /** Finding «no Renombrar libreta in the Android editor»: the ⋯ menu renames the open notebook. */
    @Test
    fun editorRenamesTheNotebook() {
        openEditor()
        compose.onNodeWithTag("editor.more").performClick()
        compose.onNodeWithTag("more.rename").performClick()
        compose.onNodeWithTag("dialog.input").performTextReplacement("Apuntes de física")
        compose.onNodeWithTag("dialog.confirm").performClick()
        eventually(what = "renamed in the store") { db { library.store.notebook(notebookId) }?.takeIf { it.title == "Apuntes de física" } }
        eventually(what = "renamed in the editor") { model.state.value.notebook.title.takeIf { it == "Apuntes de física" } }
    }

    /**
     * Finding «Palm rejection: palm contacts still scroll the page»: after the pen, a `TOOL_TYPE_PALM` contact and a
     * 40 mm contact dragged across the page leave it where it was, and a contact the system cancels as a palm puts the
     * page back; a finger still scrolls.
     */
    @Test
    fun palmsNeverScrollThePage() {
        val v = openEditor()
        val page = pageIds[0]
        penLine(page, 100.0, 100.0, 300.0, 120.0)
        waitElements(page, 1)
        settle()
        var center = PointF()
        ui {
            val loc = IntArray(2)
            v.getLocationOnScreen(loc)
            center = PointF(loc[0] + v.width / 2f, loc[1] + v.height / 2f)
        }
        val top0 = pageTop(v)
        val from = PointF(center.x, center.y + 300)
        val to = PointF(center.x, center.y - 100)
        Stylus.palmDrag(from, to, toolType = 5, touchMajor = 120f)
        settle()
        assertEquals("a TOOL_TYPE_PALM contact does not scroll", top0, pageTop(v), 1f)
        val fortyMm = compose.activity.resources.displayMetrics.xdpi / 25.4f * 40f
        Stylus.palmDrag(from, to, toolType = MotionEvent.TOOL_TYPE_FINGER, touchMajor = fortyMm)
        Thread.sleep(400)
        settle()
        assertEquals("a 40 mm contact does not scroll", top0, pageTop(v), 1f)

        // A finger the system later cancels as a palm: the page goes back.
        ui {
            val down = SystemClock.uptimeMillis()
            val loc = IntArray(2)
            v.getLocationOnScreen(loc)
            fun ev(action: Int, y: Float, flags: Int = 0): MotionEvent {
                val props = arrayOf(MotionEvent.PointerProperties().apply { id = 0; toolType = MotionEvent.TOOL_TYPE_FINGER })
                val coords = arrayOf(MotionEvent.PointerCoords().apply { x = v.width / 2f; this.y = y; pressure = 1f })
                return MotionEvent.obtain(down, SystemClock.uptimeMillis(), action, 1, props, coords, 0, 0, 1f, 1f, 0, 0, InputDevice.SOURCE_TOUCHSCREEN, flags)
            }
            val y0 = v.height / 2f + 300
            val events = listOf(ev(MotionEvent.ACTION_DOWN, y0)) + (1..10).map { ev(MotionEvent.ACTION_MOVE, y0 - it * 40f) } +
                ev(MotionEvent.ACTION_CANCEL, y0 - 400f, MotionEvent.FLAG_CANCELED)
            for (e in events) { v.dispatchTouchEvent(e); e.recycle() }
        }
        settle()
        assertEquals("a contact canceled as a palm leaves the page where it was", top0, pageTop(v), 1f)

        Stylus.fingerDrag(from, to)
        Thread.sleep(400)
        settle()
        assertTrue("a finger still scrolls: ${pageTop(v)} vs $top0", abs(pageTop(v) - top0) > 100)
    }

    /**
     * Finding «the whole canvas is redrawn on every pen MOVE»: while a front-buffered stroke is written, the view
     * itself draws at most a couple of times (the pages are not redrawn per sample).
     */
    @Test
    fun frontBufferedStrokeDoesNotRedrawThePages() {
        val v = openEditor()
        var low = false
        ui { low = v.lowLatency }
        assumeTrue("front-buffered ink available", low)
        waitDrawn(v)
        settle()
        Thread.sleep(300)
        val page = pageIds[0]
        val samples = Stylus.line(screen(page, 100.0, 300.0), screen(page, 450.0, 340.0), steps = 60)
        var before = 0L
        ui { before = v.drawCount }
        val down = Stylus.penDownAndMove(samples, stepMs = 8)
        Thread.sleep(100)
        var during = 0L
        ui { during = v.drawCount - before }
        Stylus.penUp(down, samples.last())
        waitElements(page, 1)
        assertTrue("the view drew $during times while 60 samples were written", during <= 3)
    }

    /** Finding «**bold** inside a heading renders as not bold»: emphasis adds to the paragraph's style. */
    @Test
    fun boldInsideAHeadingStaysBold() {
        fun weights(markdown: String): List<Pair<String, Int>> {
            val layout = TextBoxPainter.layout(TextData(Rect(0.0, 0.0, 400.0, 200.0), markdown))
            val text = layout.text as Spanned
            val out = ArrayList<Pair<String, Int>>()
            var i = 0
            while (i < text.length) {
                val end = text.nextSpanTransition(i, text.length, MetricAffectingSpan::class.java)
                val paint = TextPaint()
                for (s in text.getSpans(i, end, MetricAffectingSpan::class.java)) s.updateMeasureState(paint)
                out += text.substring(i, end) to (paint.typeface?.weight ?: 400)
                i = end
            }
            return out
        }
        fun weightOf(runs: List<Pair<String, Int>>, word: String) = runs.first { it.first.contains(word) }.second
        val heading = weights("# Hola **mundo** y más")
        assertTrue("$heading", weightOf(heading, "Hola") >= 600)
        assertTrue("**mundo** in a heading stays bold: $heading", weightOf(heading, "mundo") >= 600)
        assertTrue("$heading", weightOf(heading, "más") >= 600)
        val paragraph = weights("uno **dos** tres")
        assertTrue("$paragraph", weightOf(paragraph, "dos") >= 600)
        assertTrue("$paragraph", weightOf(paragraph, "tres") < 600)
        val nested = weights("**a *b* c**")
        assertTrue("$nested", weightOf(nested, "c") >= 600)
    }
}
