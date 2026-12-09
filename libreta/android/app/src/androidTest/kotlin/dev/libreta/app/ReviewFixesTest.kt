package dev.libreta.app

import android.content.pm.ActivityInfo
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.PointF
import android.os.SystemClock
import android.view.InputDevice
import android.view.MotionEvent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.text.TextLayoutResult
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.libreta.core.ElementContent
import dev.libreta.core.PagePosition
import dev.libreta.core.importPdf
import dev.libreta.core.pages
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.junit.runner.RunWith
import kotlin.math.abs

/** Regressions of the first Android review round (each test names the finding it pins). */
@RunWith(AndroidJUnit4::class)
class ReviewFixesTest : EditorTestBase() {
    private fun waitDrawn(v: NotebookView) {
        eventually(what = "current tiles drawn") {
            var ok = false
            ui { v.invalidate() }
            compose.waitForIdle()
            ui { ok = v.drawComplete }
            if (ok) true else null
        }
    }

    private fun capture(v: NotebookView): Bitmap {
        var b: Bitmap? = null
        ui { b = v.capture() }
        return b!!
    }

    /** Whether the view draws dark ink around a page point. */
    private fun inkAt(v: NotebookView, pageId: String, x: Double, y: Double): Boolean {
        val bmp = capture(v)
        var p = PointF()
        ui { p = v.pageToScreen(pageId, x, y) }
        for (dy in -6..6) for (dx in -6..6) {
            val px = (p.x + dx).toInt().coerceIn(0, bmp.width - 1)
            val py = (p.y + dy).toInt().coerceIn(0, bmp.height - 1)
            val c = bmp.getPixel(px, py)
            if (Color.red(c) + Color.green(c) + Color.blue(c) < 200) return true
        }
        return false
    }

    private fun back() {
        compose.onNodeWithTag("editor.back").performClick()
        eventually(what = "library") { if (vm.screen.value is Screen.Library && view() == null) true else null }
    }

    /** Finding 1: the render caches outlive the editor; a reopened notebook must not show tiles of an older visit. */
    @Test
    fun reopenedNotebookShowsItsLatestStrokes() {
        var v = openEditor()
        val page = pageIds[0]
        waitDrawn(v)
        penLine(page, 100.0, 300.0, 400.0, 300.0)
        waitElements(page, 1)
        waitDrawn(v)
        assertTrue("first stroke drawn", inkAt(v, page, 250.0, 300.0))
        back()

        v = openEditor()
        waitDrawn(v)
        assertTrue("first stroke after reopening", inkAt(v, page, 250.0, 300.0))
        penLine(page, 100.0, 500.0, 400.0, 500.0)
        waitElements(page, 2)
        waitDrawn(v)
        assertTrue(inkAt(v, page, 250.0, 300.0) && inkAt(v, page, 250.0, 500.0))
        back()

        v = openEditor()
        waitDrawn(v)
        assertTrue("both strokes after reopening again", inkAt(v, page, 250.0, 300.0) && inkAt(v, page, 250.0, 500.0))
    }

    /** Finding 2: exports started from the dialog finish and reach the share sheet after the dialog is gone. */
    @Test
    fun exportDialogSharesPdfAndPng() {
        openEditor()
        val page = pageIds[0]
        penLine(page, 100.0, 200.0, 400.0, 260.0)
        waitElements(page, 1)
        for ((tag, ext) in listOf("export.pdf" to ".pdf", "export.png" to ".png", "export.pdfPage" to ".pdf", "export.libreta" to ".libreta")) {
            MainActivity.lastShared = null
            compose.onNodeWithTag("editor.more").performClick()
            compose.onNodeWithTag("more.export").performClick()
            compose.onNodeWithTag(tag).performClick()
            val shared = eventually(timeoutMs = 60_000, what = "shared $ext") { MainActivity.lastShared }
            assertTrue("$tag → ${shared.name}", shared.name.endsWith(ext) && shared.length() > 0)
            eventually(what = "progress gone") { if (vm.export.value == null) true else null }
        }
    }

    /** Finding 2: an export can be cancelled; nothing is shared then. */
    @Test
    fun exportCanBeCancelled() {
        openEditor()
        MainActivity.lastShared = null
        var delivered = false
        ui {
            vm.runExport("PDF", { _, _ -> delivered = true }) { progress ->
                progress(0, 10)
                kotlinx.coroutines.delay(5_000)
                java.io.File("x") to "application/pdf"
            }
        }
        eventually(what = "progress shown") { compose.onAllNodes(hasTestTag("export.progress")).fetchSemanticsNodes().takeIf { it.isNotEmpty() } }
        compose.onNodeWithTag("export.cancel").performClick()
        eventually(what = "progress gone") { if (vm.export.value == null) true else null }
        Thread.sleep(300)
        assertFalse(delivered)
    }

    /** Finding 4: a finger resting while writing opens no menu, and the next pen stroke draws. */
    @Test
    fun restingFingerOpensNoMenu_penAlwaysDraws() {
        val v = openEditor()
        val page = pageIds[0]
        penLine(page, 100.0, 100.0, 300.0, 120.0)
        waitElements(page, 1)
        Stylus.fingerHold(screen(page, 300.0, 600.0), 1200)
        compose.waitForIdle()
        assertTrue("no long-press menu", compose.onAllNodes(hasTestTag("longpress.menu")).fetchSemanticsNodes().isEmpty())
        penLine(page, 100.0, 200.0, 300.0, 220.0)
        waitElements(page, 2, "the next stroke is stored")

        // Long after the pen was used, a finger long press opens the menu — which is not modal: a pen stroke closes it
        // and still draws.
        ui { v.penQuietMs = 0 }
        Stylus.fingerHold(screen(page, 300.0, 600.0), 1200)
        eventually(what = "long-press menu") { compose.onAllNodes(hasTestTag("longpress.menu")).fetchSemanticsNodes().takeIf { it.isNotEmpty() } }
        penLine(page, 100.0, 300.0, 300.0, 320.0)
        waitElements(page, 3, "stroke drawn while the menu was open")
        compose.waitForIdle()
        assertTrue("menu closed", compose.onAllNodes(hasTestTag("longpress.menu")).fetchSemanticsNodes().isEmpty())
        // A palm (large contact) never opens it.
        Stylus.fingerHold(screen(page, 300.0, 600.0), 1200, touchMajor = 600f)
        compose.waitForIdle()
        assertTrue(compose.onAllNodes(hasTestTag("longpress.menu")).fetchSemanticsNodes().isEmpty())
    }

    private fun twoFingerTap(v: NotebookView, at: PointF, cancelSecond: Boolean) {
        ui {
            val down = SystemClock.uptimeMillis()
            fun ev(action: Int, n: Int, flags: Int = 0): MotionEvent {
                val props = (0 until n).map { k -> MotionEvent.PointerProperties().apply { id = k; toolType = MotionEvent.TOOL_TYPE_FINGER } }.toTypedArray()
                val coords = (0 until n).map { k -> MotionEvent.PointerCoords().apply { x = at.x + k * 150; y = at.y; pressure = 1f } }.toTypedArray()
                return MotionEvent.obtain(down, SystemClock.uptimeMillis(), action, n, props, coords, 0, 0, 1f, 1f, 0, 0, InputDevice.SOURCE_TOUCHSCREEN, flags)
            }
            for (e in listOf(
                ev(MotionEvent.ACTION_DOWN, 1),
                ev(MotionEvent.ACTION_POINTER_DOWN or (1 shl MotionEvent.ACTION_POINTER_INDEX_SHIFT), 2),
                ev(MotionEvent.ACTION_POINTER_UP or (1 shl MotionEvent.ACTION_POINTER_INDEX_SHIFT), 2, if (cancelSecond) MotionEvent.FLAG_CANCELED else 0),
                ev(MotionEvent.ACTION_UP, 1),
            )) { v.dispatchTouchEvent(e); e.recycle() }
        }
    }

    /** Finding 9: a palm's two-contact tap (FLAG_CANCELED, or right after the pen) does not undo; a real one does. */
    @Test
    fun palmTapsDoNotUndo() {
        val v = openEditor()
        val page = pageIds[0]
        penLine(page, 100.0, 100.0, 300.0, 120.0)
        waitElements(page, 1)
        penLine(page, 100.0, 200.0, 300.0, 220.0)
        // Right after the pen: no undo.
        twoFingerTap(v, PointF(200f, 900f), cancelSecond = false)
        settle()
        Thread.sleep(700)
        twoFingerTap(v, PointF(200f, 900f), cancelSecond = true)
        settle()
        Thread.sleep(300)
        settle()
        assertEquals("palm taps left both strokes", 2, elements(page).size)
        twoFingerTap(v, PointF(200f, 900f), cancelSecond = false)
        waitElements(page, 1, "a two-finger tap undoes")
    }

    /** Finding 7: with the pen seen, a finger tap with «Texto» writes a box. */
    @Test
    fun textToolTakesFingerTaps() {
        val v = openEditor()
        val page = pageIds[0]
        penLine(page, 100.0, 100.0, 300.0, 120.0)
        waitElements(page, 1)
        ui { Tools.select(EditorTool.TEXT) }
        Stylus.fingerTap(screen(page, 120.0, 500.0))
        val ed = eventually(what = "text editor from a finger tap") { v.textEditor }
        ui { ed.setText("Con el dedo") }
        compose.onNodeWithTag("text.done").performClick()
        val els = waitElements(page, 2)
        assertTrue(els.any { (it.content as? ElementContent.Text)?.data?.markdown == "Con el dedo" })
        // A finger drag still scrolls.
        var y0 = 0f
        ui { y0 = v.pageScreenRect(0).top }
        Stylus.fingerDrag(screen(page, 300.0, 700.0), screen(page, 300.0, 500.0))
        settle()
        var y1 = 0f
        ui { y1 = v.pageScreenRect(0).top }
        assertTrue("finger drag scrolls: $y0 → $y1", y1 < y0 - 50)
    }

    /** Finding 8: a pen stroke starting at the screen's left edge draws instead of going back (gesture navigation). */
    @Test
    fun strokeFromTheScreenEdgeDraws() {
        val v = openEditor()
        val page = pageIds[0]
        penLine(page, 100.0, 300.0, 300.0, 320.0)
        waitElements(page, 1)
        val start = screen(page, 200.0, 400.0)
        Stylus.hover(start)
        Stylus.hoverExit(start)
        Thread.sleep(600)
        val band = eventually(what = "exclusion band") { var b: Pair<Int, Int>? = null; ui { b = v.gestureExclusionBand }; b }
        var loc = IntArray(2)
        ui { v.getLocationOnScreen(loc) }
        assertTrue("band around the pen: $band vs ${start.y - loc[1]}", (start.y - loc[1]).toInt() in band.first..band.second)
        Stylus.stroke(Stylus.line(PointF(4f, start.y), PointF(start.x + 300, start.y)))
        Thread.sleep(800)
        settle()
        assertTrue("still in the notebook", vm.screen.value is Screen.Editor)
        waitElements(page, 2, "edge stroke stored")
    }

    /** Finding 15: rotating keeps the current page. */
    @Test
    fun rotationKeepsTheCurrentPage() {
        val v = openEditor()
        ui { repeat(8) { model.addPage(PagePosition.End) } }
        eventually(what = "10 pages") { storePages().takeIf { it.size == 10 } }
        settle()
        ui { v.scrollToPage(6) }
        settle()
        assertEquals(6, model.state.value.currentIndex)
        try {
            ui { compose.activity.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE }
            eventually(timeoutMs = 20_000, what = "landscape") { var ok = false; ui { ok = v.width > v.height }; if (ok) true else null }
            settle()
            Thread.sleep(500)
            settle()
            assertEquals("landscape keeps the page", 6, model.state.value.currentIndex)
            ui { compose.activity.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_PORTRAIT }
            eventually(timeoutMs = 20_000, what = "portrait") { var ok = false; ui { ok = v.width < v.height }; if (ok) true else null }
            settle()
            Thread.sleep(500)
            settle()
            assertEquals("portrait keeps the page", 6, model.state.value.currentIndex)
        } finally {
            ui { compose.activity.requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED }
        }
    }

    private fun shell(cmd: String) {
        InstrumentationRegistry.getInstrumentation().uiAutomation.executeShellCommand(cmd).use { fd ->
            android.os.ParcelFileDescriptor.AutoCloseInputStream(fd).readBytes()
        }
    }

    /** Finding 3: on large screens the side rail is visible (not painted over by the canvas). */
    @Test
    fun largeScreenRailIsVisible() {
        try {
            shell("wm size 2560x1600")
            shell("wm density 280")
            eventually(timeoutMs = 20_000, what = "large layout") { if (compose.activity.resources.configuration.screenWidthDp >= 840) true else null }
            val v = openEditor()
            val grid = eventually(what = "side rail") { compose.onAllNodes(hasTestTag("pages.grid")).fetchSemanticsNodes().firstOrNull() }
            Thread.sleep(800)
            compose.waitForIdle()
            val shot = InstrumentationRegistry.getInstrumentation().uiAutomation.takeScreenshot()
            assertNotNull(shot)
            var canvasColor = 0
            ui { canvasColor = v.canvasColor }
            val b = grid.boundsInWindow
            var same = 0
            var total = 0
            var y = b.top + 4
            while (y < minOf(b.bottom, shot.height.toFloat()) - 4) {
                var x = b.left + 4
                while (x < minOf(b.right, shot.width.toFloat()) - 4) {
                    val c = shot.getPixel(x.toInt(), y.toInt())
                    if (abs(Color.red(c) - Color.red(canvasColor)) < 4 && abs(Color.green(c) - Color.green(canvasColor)) < 4 &&
                        abs(Color.blue(c) - Color.blue(canvasColor)) < 4) same++
                    total++
                    x += 9
                }
                y += 9
            }
            assertTrue("rail area sampled", total > 50)
            assertTrue("rail painted over by the canvas: $same of $total pixels", same < total / 3)
            // And its buttons work where they are seen.
            assertTrue(compose.onAllNodes(hasText("Páginas · 2")).fetchSemanticsNodes().isNotEmpty())
        } finally {
            shell("wm size reset")
            shell("wm density reset")
        }
    }

    /** Finding 17: «Formas» with a chosen shape draws it by dragging. */
    @Test
    fun shapesToolDrawsTheChosenShape() {
        openEditor()
        val page = pageIds[0]
        ui { Tools.select(EditorTool.SHAPES) }
        compose.onNodeWithTag("shape:rectangle").performClick()
        penLine(page, 100.0, 400.0, 300.0, 500.0)
        val e = waitElements(page, 1).single()
        val style = (e.content as ElementContent.Stroke).style
        assertEquals("rectangle", style.shape?.kind)
        assertEquals(100.0, e.bounds.minX + 1.5 * style.width, 3.0)
        assertEquals(500.0, e.bounds.maxY - 1.5 * style.width, 3.0)
        compose.onNodeWithTag("shape:fit").performClick()
        assertEquals(null, Tools.state.value.shapeKind)
    }

    /** Finding 17: thumbnails move by long-press drag. */
    @Test
    fun thumbnailsReorderByDragging() {
        openEditor()
        ui { model.addPage(PagePosition.End) }
        eventually(what = "3 pages") { storePages().takeIf { it.size == 3 } }
        settle()
        val first = storePages()[0].id
        compose.onNodeWithTag("editor.pages").performClick()
        val from = eventually(what = "thumbnail 1") { compose.onAllNodes(hasTestTag("page:1")).fetchSemanticsNodes().firstOrNull() }.boundsInRoot
        val to = compose.onNodeWithTag("page:3").fetchSemanticsNode().boundsInRoot
        compose.onNodeWithTag("page:1").performTouchInput {
            down(center)
            advanceEventTime(900)
            moveBy(Offset(2f, 2f))
            val delta = to.center - from.center
            for (k in 1..12) moveTo(center + delta * (k / 12f))
            up()
        }
        eventually(what = "page 1 moved to the end") { storePages().takeIf { it.last().id == first } }
    }

    /** Finding 12: cover captions are whole (no cut words) in the new-notebook sheet. */
    @Test
    fun coverCaptionsAreNotCut() {
        compose.waitUntil(15_000) { compose.onAllNodes(hasTestTag("library.new")).fetchSemanticsNodes().isNotEmpty() }
        // The grid holds folders and covers only («Importar PDF» is in «Nueva»).
        assertTrue(compose.onAllNodes(hasText("Importar PDF…"), useUnmergedTree = true).fetchSemanticsNodes().isEmpty())
        compose.onNodeWithTag("library.new").performClick()
        compose.onNodeWithTag("new.notebook").performClick()
        for (name in listOf("Geométrico", "Degradado")) {
            val node = eventually(what = name) { compose.onAllNodes(hasText(name), useUnmergedTree = true).fetchSemanticsNodes().firstOrNull() }
            val results = ArrayList<TextLayoutResult>()
            node.config[SemanticsActions.GetTextLayoutResult].action?.invoke(results)
            val layout = results.single()
            assertFalse("$name overflows", layout.hasVisualOverflow)
            for (line in 0 until layout.lineCount) assertFalse("$name ellipsized", layout.isLineEllipsized(line))
        }
    }

    /** Finding 10: the PDF of an imported PDF keeps it as vectors (its text stays text, the file stays small). */
    @Test
    fun pdfOfAPdfStaysVector() {
        val doc = android.graphics.pdf.PdfDocument()
        val paint = android.graphics.Paint().apply { textSize = 24f }
        for (i in 1..3) {
            val page = doc.startPage(android.graphics.pdf.PdfDocument.PageInfo.Builder(595, 842, i).create())
            for (line in 0 until 20) page.canvas.drawText("Hola vector página $i, línea $line", 50f, 80f + line * 34f, paint)
            doc.finishPage(page)
        }
        val bytes = java.io.ByteArrayOutputStream().also { doc.writeTo(it) }.toByteArray()
        doc.close()
        val nb = runBlocking { withContext(Libraries.dispatcher) { library.store.importPdf(bytes, "Vector", null).notebook } }
        val pages = runBlocking { withContext(Libraries.dispatcher) { library.store.pages(nb.id) } }
        // Ink over the PDF.
        runBlocking {
            withContext(Libraries.dispatcher) {
                dev.libreta.core.OperationLog(library.store, nb.id).addElements(
                    listOf(ElementContent.Stroke(
                        dev.libreta.core.StrokeStyle(dev.libreta.core.InkTool.BALLPOINT, "#1C1C1EFF", 1.4),
                        dev.libreta.core.StrokeBlob.encode((0..20).map { k -> dev.libreta.core.StrokePoint(100.0 + k * 10, 400.0, 0.5, 0.0, 0.0, k * 8.0) }),
                    )), pages[0].id,
                )
            }
        }
        val pdf = runBlocking { vm.exportPdf(nb.id, emptyList()) }
        val raw = String(pdf.readBytes(), Charsets.ISO_8859_1)
        assertTrue("vector layers: ${pdf.length()} bytes", raw.contains("/Subtype /Form") && raw.contains("/Font"))
        assertTrue("small (a raster export is megabytes): ${pdf.length()} bytes", pdf.length() < 200_000)
        android.os.ParcelFileDescriptor.open(pdf, android.os.ParcelFileDescriptor.MODE_READ_ONLY).use { fd ->
            android.graphics.pdf.PdfRenderer(fd).use { r ->
                assertEquals(3, r.pageCount)
                r.openPage(0).use { p ->
                    assertEquals(595, p.width)
                    val bmp = Bitmap.createBitmap(p.width, p.height, Bitmap.Config.ARGB_8888)
                    bmp.eraseColor(Color.WHITE)
                    p.render(bmp, null, null, android.graphics.pdf.PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                    // The PDF's text and the stroke are both drawn.
                    fun dark(x0: Int, y0: Int, x1: Int, y1: Int) = (y0 until y1).any { y -> (x0 until x1).any { x -> Color.red(bmp.getPixel(x, y)) < 120 } }
                    assertTrue("PDF text", dark(50, 60, 300, 90))
                    assertTrue("stroke", dark(150, 396, 250, 404))
                }
            }
        }
    }

    /** Finding 6: a text box low on the page keeps the focus when the keyboard opens; typing goes into it. */
    @Test
    fun lowTextBoxKeepsFocusWithTheKeyboard() {
        val v = openEditor()
        val page = pageIds[0]
        ui { v.newTextBox(page, dev.libreta.core.Point(80.0, 800.0), "") }
        val ed = eventually(what = "text editor") { v.textEditor }
        ui { compose.activity.getSystemService(android.view.inputmethod.InputMethodManager::class.java).showSoftInput(ed, 0) }
        Thread.sleep(1500)
        compose.waitForIdle()
        var focused = false
        ui { focused = ed.hasFocus() }
        assertTrue("editor keeps the focus", focused)
        InstrumentationRegistry.getInstrumentation().sendStringSync("abajo")
        eventually(what = "typed text") { var t = ""; ui { t = v.textEditor?.text?.toString() ?: "" }; if (t == "abajo") true else null }
        compose.onNodeWithTag("text.done").performClick()
        val els = waitElements(page, 1)
        assertEquals("abajo", (els.single().content as ElementContent.Text).data.markdown)
    }

    /** Finding 11: wet ink costs the same per sample however long the stroke is, and looks like the committed ink. */
    @Test
    fun wetInkIsIncrementalAndMatchesTheCommittedInk() {
        val tools = listOf(
            dev.libreta.core.InkTool.BALLPOINT to "#1C1C1EFF", dev.libreta.core.InkTool.FOUNTAIN to "#1F4FA0FF",
            dev.libreta.core.InkTool.PENCIL to "#3A3A3CFF", dev.libreta.core.InkTool.HIGHLIGHTER to "#FFD60A59",
        )
        for ((tool, color) in tools) {
            val pts = (0 until 1600).map { k ->
                dev.libreta.core.StrokePoint(30 + k * 0.32, 150 + 60 * kotlin.math.sin(k / 40.0), 0.35 + 0.3 * kotlin.math.sin(k / 90.0), 25.0, 0.0, k * 4.0)
            }
            val width = if (tool == dev.libreta.core.InkTool.HIGHLIGHTER) 12.0 else 3.0
            val wet = WetInk(tool, color, width)
            var most = 0
            for (n in 1..pts.size) {
                wet.update(pts.subList(0, n), n - 6)
                if (n > 200) most = maxOf(most, wet.lastOutlined)
            }
            assertTrue("$tool: samples outlined per update: $most", most <= 3 * WetInk.CHUNK + 16)

            val scale = 2f
            fun canvasBitmap(draw: (android.graphics.Canvas) -> Unit): Bitmap {
                val b = Bitmap.createBitmap((600 * scale).toInt(), (300 * scale).toInt(), Bitmap.Config.ARGB_8888)
                b.eraseColor(Color.WHITE)
                val c = android.graphics.Canvas(b)
                c.scale(scale, scale)
                if (tool == dev.libreta.core.InkTool.HIGHLIGHTER) {
                    c.saveLayer(null, android.graphics.Paint().apply { blendMode = android.graphics.BlendMode.MULTIPLY })
                    draw(c)
                    c.restore()
                } else draw(c)
                return b
            }
            val wetBmp = canvasBitmap { WetInk.draw(it, wet.frame(null, scale)) }
            val style = dev.libreta.core.StrokeStyle.of(tool, color, width)
            val o = dev.libreta.core.InkGeometry.outline(pts, style, 0)
            val committed = canvasBitmap { c ->
                for (p in o.paths) DisplayListPainter.drawItem(c, dev.libreta.core.DisplayItem.Fill(p, o.paint), null, PaintContext(null, scale))
            }
            // Compared in blocks of 6 px (3 pt): the pencil grain is finer than that and sampled on another grid.
            var inked = 0
            var differ = 0
            var sum = 0L
            var signed = 0L
            val k = 6
            fun block(bmp: Bitmap, bx: Int, by: Int): Int {
                var t = 0
                for (y in by until by + k) for (x in bx until bx + k) { val c = bmp.getPixel(x, y); t += Color.red(c) + Color.green(c) + Color.blue(c) }
                return t / (k * k)
            }
            for (by in 0 until wetBmp.height - k step k) for (bx in 0 until wetBmp.width - k step k) {
                val la = block(wetBmp, bx, by)
                val lb = block(committed, bx, by)
                if (la < 750 || lb < 750) inked++ else continue
                val d = abs(la - lb)
                signed += la - lb
                sum += d
                if (d > 90) differ++
            }
            assertTrue("$tool drawn", inked > 100)
            val mean = sum.toDouble() / inked
            // Same coverage and color; the pencil's grain differs a little (the committed one follows local pressure).
            android.util.Log.i("WetInkTest", "$tool mean=$mean signed=${signed.toDouble() / inked} differ=${differ * 100.0 / inked}")
            assertTrue("$tool: mean difference $mean, ${differ * 100 / inked}% pixels differ", mean < 12.0 && differ * 100 / inked < 2)
        }
    }
}
