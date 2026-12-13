package dev.lecturas.app

import android.graphics.PointF
import android.os.SystemClock
import android.view.MotionEvent
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.down
import androidx.compose.ui.test.moveTo
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performImeAction
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.up
import androidx.test.ext.junit.runners.AndroidJUnit4
import dev.lecturas.core.HighlightAnchor
import dev.lecturas.core.ImportOptions
import dev.lecturas.core.ImportStatus
import dev.lecturas.core.Importer
import dev.lecturas.core.LibretaPackages
import dev.lecturas.core.Locator
import dev.lecturas.core.books
import dev.lecturas.core.edit
import dev.lecturas.core.tags
import dev.lecturas.core.sheets
import dev.libreta.core.JsonValue
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import kotlin.math.abs

/** Shared by the review round 3 tests: synthetic books, the EPUB view, its page as the paginator sees it. */
abstract class RoundThreeBase : LecturasTestBase() {
    /** The activity's density (it follows `wm density`; the instrumentation's context does not). */
    protected val density: Float get() = onActivity { it.resources.displayMetrics.density }

    @After
    fun restoreDevice() {
        DeviceState.shell("settings put system user_rotation 0")
        DeviceState.shell("wm size reset")
        DeviceState.shell("wm density reset")
        DeviceState.shell("settings put system font_scale 1.0")
        instrumentation.waitForIdleSync()
    }

    protected fun importEpub(name: String, docs: List<TestEpubs.Doc>, images: Map<String, ByteArray> = emptyMap(), nav: Boolean = true): String {
        val f = File(app.cacheDir, "share/$name.epub")
        TestEpubs.write(f, name, docs, images = images, nav = nav)
        val r = Importer.run(lib, listOf(f), ImportOptions(rasterizer = AndroidImages, decoder = AndroidImages)).single()
        assertEquals(ImportStatus.ADDED, r.status)
        return r.book!!.id
    }

    protected fun importPdf(name: String, pages: Int): String {
        val f = File(app.cacheDir, "share/$name.pdf")
        TestPdfs.write(f, pages) { "$name, página $it" }
        val r = Importer.run(lib, listOf(f), ImportOptions(rasterizer = AndroidImages, decoder = AndroidImages)).single()
        assertEquals(ImportStatus.ADDED, r.status)
        return r.book!!.id
    }

    /** A figure-heavy chapter like the one of the review (ch. 4 of «The Hard Parts»), between two short ones. */
    protected fun importFigureBook(): String = importEpub(
        "Figuras", listOf(
            TestEpubs.Doc("c1", "Uno", "<h1>Uno</h1>" + TestEpubs.prose(2)),
            TestEpubs.Doc("c4", "Chapter 4. Architectural Decomposition", TestEpubs.figureChapter(12)),
            TestEpubs.Doc("c5", "Cinco", "<h1>Cinco</h1>" + TestEpubs.prose(3)),
        ),
        images = mapOf("fig0.png" to TestEpubs.png(1200, 700), "fig1.png" to TestEpubs.png(900, 1100, 0xFFB05A5A.toInt()), "fig2.png" to TestEpubs.png(1600, 500, 0xFF5AB07A.toInt())),
    )

    protected fun epubView(): EpubReaderView = onActivity { it.window.decorView.findViewWithTag<EpubReaderView>("epub-view") }

    protected fun settled(v: EpubReaderView, what: String = "the EPUB page settled", timeoutMs: Long = 20_000) {
        // Compose's animations (the bars sliding, which resize the page) run on the test's clock: let them finish first.
        runCatching { compose.waitForIdle() }
        waitUntil(what, timeoutMs) { onActivity { v.settledForTests } }
        // A late reflow (images, fonts) re-places the page; let it come and go.
        Thread.sleep(400)
        waitUntil(what, timeoutMs) { onActivity { v.settledForTests } }
    }

    protected fun eval(v: EpubReaderView, expr: String): String {
        var got: String? = null
        onActivity { v.evalForTests(expr) { got = it } }
        waitUntil("the page answers") { got != null }
        return got!!
    }

    /** The first 40 characters of the shown page, as the paginator finds them. */
    protected fun firstText(v: EpubReaderView): String = JsonValue.parse(eval(v,
        "(function(){var f=LecturasPaginator.firstVisible();if(!f)return '';var e=document.body;for(var i=0;i<f.path.length;i++)e=e.children[f.path[i]];" +
            "return (e.textContent||'').substr(f.offset,40);})()")).stringValue ?: ""

    /**
     * What is drawn is what the paginator measures (review round 3): the layout viewport is the view (no 4× wide
     * viewport with the visual viewport drifting inside it), the window is at the page's whole column, and the native
     * scroll agrees.
     */
    protected fun assertShownIsMeasured(v: EpubReaderView, what: String) {
        val a = JsonValue.parse(eval(v, "[window.innerWidth,(window.visualViewport?visualViewport.offsetLeft:0),(window.visualViewport?visualViewport.offsetTop:0),window.scrollX,LecturasPaginator.page()]")).arrayValue!!
        val stride = onActivity { v.width / density }
        val page = onActivity { v.pageInSpineForTests }
        assertEquals("$what: layout viewport width", stride.toDouble(), a[0].doubleValue!!, 1.0)
        assertEquals("$what: visual viewport left", 0.0, a[1].doubleValue!!, 0.5)
        assertEquals("$what: visual viewport top", 0.0, a[2].doubleValue!!, 0.5)
        if (abs(page * stride.toDouble() - a[3].doubleValue!!) > 1.0) {
            var st: String? = null
            onActivity { v.stateForTests { st = it } }
            waitUntil("the state") { st != null }
            throw AssertionError("$what: window at ${a[3]} for page $page × $stride; state $st anchor ${onActivity { v.anchorForTests }}")
        }
        assertEquals("$what: paginator page", page, a[4].intValue)
        val (sx, w) = onActivity { v.nativeScrollForTests }
        assertEquals("$what: native scroll", page * w, sx)
    }

    /** The anchor's character is on the shown page. */
    protected fun assertAnchorShown(v: EpubReaderView, what: String) {
        val a = onActivity { v.anchorForTests } ?: throw AssertionError("$what: no anchor")
        val p = eval(v, "LecturasPaginator.pageOf(${a.path.joinToString(",", "[", "]")},${a.offset})").toIntOrNull()
        assertEquals("$what: the anchor's page", onActivity { v.pageInSpineForTests }, p)
    }

    protected fun openEpubAt(spine: Int, turns: Int): EpubReaderView {
        launch()
        openFromFocus()
        waitUntil("the EPUB laid out", 30_000) { reader().epubLocator != null }
        val v = epubView()
        onActivity { reader().jumpTo(Locator.Epub(spine, emptyList(), 0, 0.0)) }
        waitUntil("item $spine", 30_000) { onActivity { v.spineForTests == spine && v.readyForTests } }
        settled(v)
        repeat(turns) { onActivity { v.turn(1) }; settled(v, "turn ${it + 1}") }
        return v
    }
}

/**
 * Review round 3, EPUB place (findings 1–3): one locator is the truth for the page shown, the page index, the reported
 * position and the overlay; highlights are saved on the text dragged over; the chrome, a rotation, a resize or a late
 * image never move the reader.
 */
@RunWith(AndroidJUnit4::class)
class EpubPlaceTest : RoundThreeBase() {
    @Test
    fun theShownPageIsTheMeasuredPageAfterTurnsAndReopening() {
        importFigureBook()
        var v = openEpubAt(1, 6)
        assertShownIsMeasured(v, "after 6 turns")
        val before = firstText(v)
        val page = onActivity { v.pageInSpineForTests }
        reader().flushProgress()
        compose.onAllNodesWithTag("volver")[0].performClick()
        waitUntil("the library") { hasTag("focus-carousel") }
        openFromFocus()
        waitUntil("the EPUB again", 30_000) { reader().epubLocator != null }
        v = epubView()
        settled(v, "reopened")
        assertShownIsMeasured(v, "reopened")
        assertEquals("the same page after reopening", before, firstText(v))
        assertEquals(page, onActivity { v.pageInSpineForTests })
        // «Next» goes forward from the page shown (it went back in the review).
        onActivity { v.turn(1) }
        settled(v, "next")
        assertEquals(page + 1, onActivity { v.pageInSpineForTests })
        assertShownIsMeasured(v, "after next")
    }

    @Test
    fun aHighlightSavesTheTextDraggedOverAndIsDrawnOnIt() {
        importFigureBook()
        var v = openEpubAt(1, 5)
        compose.onAllNodesWithTag("volver")[0].performClick()
        waitUntil("the library") { hasTag("focus-carousel") }
        openFromFocus()
        waitUntil("the EPUB again", 30_000) { reader().epubLocator != null }
        v = epubView()
        settled(v, "reopened")
        compose.onNodeWithTag("tool-RESALTAR").performClick()
        waitUntil("Resaltar") { reader().tool == ReaderTool.RESALTAR }
        // A phrase on one line of the shown page, where the paginator says it is.
        val target = "another way to think"
        val q = JsonValue.parse(eval(v, "(function(){var ps=document.getElementsByTagName('p');for(var i=0;i<ps.length;i++){var n=ps[i].firstChild;" +
            "if(!n||n.nodeType!==3)continue;var k=n.data.indexOf('$target');if(k<0)continue;var r=document.createRange();r.setStart(n,k);r.setEnd(n,k+${target.length});" +
            "var q=r.getClientRects();if(q.length!==1)continue;var a=q[0];if(a.left<0||a.right>window.innerWidth||a.top<60||a.bottom>window.innerHeight-60)continue;" +
            "return [a.left,a.top,a.right,a.bottom];}return null;})()")).arrayValue ?: throw AssertionError("no «$target» on one line of the page")
        val r = viewRect(v)
        val y = r.top + ((q[1].doubleValue!! + q[3].doubleValue!!) / 2 * density).toFloat()
        val from = PointF(r.left + ((q[0].doubleValue!! + 3) * density).toFloat(), y)
        val to = PointF(r.left + ((q[2].doubleValue!! - 3) * density).toFloat(), y)
        ensureInput(v, "epub page")
        Stylus.stroke(Stylus.line(from, to, steps = 14))
        waitUntil("the highlight saved", 10_000) { reader().highlights.isNotEmpty() }
        val h = reader().highlights.single()
        assertEquals("the saved text is the text dragged over", target, h.text.trim())
        // Drawn where the paginator puts its text.
        val a = h.anchor as HighlightAnchor.Epub
        waitUntil("the highlight drawn") { onActivity { v.highlightRectsForTests[h.id] }?.isNotEmpty() == true }
        val drawn = onActivity { v.highlightRectsForTests[h.id]!! }
        val want = JsonValue.parse(eval(v, "LecturasPaginator.rects(${a.start.path.joinToString(",", "[", "]")},${a.start.offset},${a.end.path.joinToString(",", "[", "]")},${a.end.offset})")).arrayValue!!
        assertEquals("one band per rect", want.size, drawn.size)
        for ((i, w) in want.withIndex()) {
            val c = w.arrayValue!!.map { it.doubleValue!! * density }
            assertEquals("band $i left", c[0], drawn[i].left.toDouble(), 2.0)
            assertEquals("band $i top", c[1], drawn[i].top.toDouble(), 2.0)
        }
        assertEquals("on the dragged line", (y - r.top).toDouble(), drawn[0].centerY().toDouble(), 6.0 * density)
    }

    @Test
    fun theChromeTogglingNeverMovesThePlace() {
        importEpub("Chrome", listOf(TestEpubs.Doc("c1", "Uno", "<h1>Uno</h1>" + TestEpubs.prose(80))))
        val v = openEpubAt(0, 3)
        val first = firstText(v)
        val anchor = onActivity { v.anchorForTests }
        val locator = reader().epubLocator
        val r = viewRect(v)
        ensureInput(v, "epub page")
        repeat(6) { k ->
            Stylus.fingerTap(PointF(r.centerX(), viewRect(v).centerY()))
            waitUntil("chrome toggled ${k + 1}") { reader().chrome == (k % 2 == 1) }
            settled(v, "toggle ${k + 1}")
            assertShownIsMeasured(v, "toggle ${k + 1}")
            assertAnchorShown(v, "toggle ${k + 1}")
            assertEquals("the anchor never moves (toggle ${k + 1})", anchor, onActivity { v.anchorForTests })
            if (k % 2 == 1) {
                assertEquals("the same page with the chrome back (toggle ${k + 1})", first, firstText(v))
                assertEquals("the same saved place (toggle ${k + 1})", locator, reader().epubLocator)
            }
        }
    }

    @Test
    fun rotatingTwiceComesBackToTheSamePage() {
        importFigureBook()
        val v = openEpubAt(1, 4)
        val first = firstText(v)
        DeviceState.shell("settings put system accelerometer_rotation 0")
        DeviceState.shell("settings put system user_rotation 1")
        waitUntil("landscape") { onActivity { it.window.decorView.width > it.window.decorView.height } }
        settled(v, "landscape")
        assertShownIsMeasured(v, "landscape")
        assertAnchorShown(v, "landscape")
        DeviceState.shell("settings put system user_rotation 0")
        waitUntil("portrait") { onActivity { it.window.decorView.width < it.window.decorView.height } }
        settled(v, "portrait again")
        assertShownIsMeasured(v, "portrait again")
        assertEquals("the same page after two rotations", first, firstText(v))
    }

    /** Finding 3: a window resize (tablet, split screen, fold) keeps every page at a whole column. */
    @Test
    fun aWindowResizeKeepsWholeColumns() {
        importFigureBook()
        val v = openEpubAt(1, 3)
        DeviceState.shell("wm size 2560x1600")
        DeviceState.shell("wm density 320")
        waitUntil("the large window") { onActivity { it.resources.configuration.screenWidthDp } in 1270..1290 }
        settled(v, "large")
        assertShownIsMeasured(v, "large window")
        assertAnchorShown(v, "large window")
        onActivity { v.turn(1) }
        settled(v, "large, next")
        assertShownIsMeasured(v, "large window, next")
        onActivity { v.turn(-1) }
        settled(v, "large, previous")
        assertShownIsMeasured(v, "large window, previous")
        DeviceState.shell("wm size reset")
        DeviceState.shell("wm density reset")
        waitUntil("the phone window") { onActivity { it.resources.configuration.screenWidthDp } < 600 }
        settled(v, "phone")
        assertShownIsMeasured(v, "phone again")
        assertAnchorShown(v, "phone again")
    }

    /** An image that arrives late (after the paginator's wait) reflows the item: the page holding the anchor comes back. */
    @Test
    fun aLateImageKeepsThePlace() {
        importFigureBook()
        val v = openEpubAt(1, 4)
        val anchor = onActivity { v.anchorForTests }
        val png = android.util.Base64.encodeToString(TestEpubs.png(40, 40), android.util.Base64.NO_WRAP)
        eval(v, "(function(){var i=document.createElementNS('http://www.w3.org/1999/xhtml','img');i.setAttribute('style','display:block;height:${'$'}{h}px');" +
            "i.src='data:image/png;base64,$png';document.getElementById('late').appendChild(i);return true;})()".replace("\${h}", "900"))
        Thread.sleep(1500)
        settled(v, "after the late image")
        assertEquals("the anchor never moves", anchor, onActivity { v.anchorForTests })
        assertAnchorShown(v, "after the late image")
        assertShownIsMeasured(v, "after the late image")
    }
}

/** Finding 4: the scrubber's bubble shows above the slider while it is held, with the target's label. */
@RunWith(AndroidJUnit4::class)
class ScrubberBubbleTest : RoundThreeBase() {
    @Test
    fun pdfBubbleAndLabelFollowTheDrag() {
        importPdf("Largo", 80)
        launch()
        openFromFocus()
        waitUntil("the slider") { hasTag("scrubber-slider") }
        val slider = compose.onNodeWithTag("scrubber-slider")
        slider.performTouchInput { down(centerLeft.copy(x = 30f)); moveTo(center) }
        waitUntil("the bubble") { hasTag("scrub-bubble") }
        compose.onNodeWithTag("scrub-bubble").assertIsDisplayed()
        val label = compose.onNodeWithTag("scrub-bubble-label").fetchSemanticsNode().config[androidx.compose.ui.semantics.SemanticsProperties.Text].joinToString()
        assertTrue("a target page in the middle: $label", Regex("p\\. (3[5-9]|4[0-6]) de 80").containsMatchIn(label))
        // The scrubber's own label is the target's too while dragging.
        val side = compose.onNodeWithTag("scrubber-label").fetchSemanticsNode().config[androidx.compose.ui.semantics.SemanticsProperties.Text].joinToString()
        assertEquals(label, side)
        // Above the scrubber, inside the window.
        val bubble = compose.onNodeWithTag("scrub-bubble").fetchSemanticsNode().boundsInWindow
        val bar = compose.onNodeWithTag("scrubber-slider").fetchSemanticsNode().boundsInWindow
        assertTrue("the bubble ($bubble) is above the slider ($bar)", bubble.bottom <= bar.top + 1 && bubble.top >= 0)
        slider.performTouchInput { up() }
        waitUntil("the jump") { reader().page in 35..46 }
        waitUntil("the bubble gone") { !hasTag("scrub-bubble") }
    }

    @Test
    fun epubBubbleShowsTheChapterAndPercent() {
        importEpub("Capitulos", (1..6).map { TestEpubs.Doc("c$it", "Capítulo $it", "<h1>Capítulo $it</h1>" + TestEpubs.prose(6)) })
        launch()
        openFromFocus()
        waitUntil("the EPUB", 30_000) { reader().epubLocator != null }
        // The letter counts the bubble's chapter needs are computed with the first position.
        waitUntil("letter counts") { reader().epub?.letterCountsIfReady != null }
        val slider = compose.onNodeWithTag("scrubber-slider")
        slider.performTouchInput { down(centerLeft.copy(x = 30f)); moveTo(center) }
        waitUntil("the bubble") { hasTag("scrub-bubble") }
        compose.onNodeWithTag("scrub-bubble").assertIsDisplayed()
        val label = compose.onNodeWithTag("scrub-bubble-label").fetchSemanticsNode().config[androidx.compose.ui.semantics.SemanticsProperties.Text].joinToString()
        assertTrue("chapter and percent: $label", Regex("Cap\\. [34] · (4[0-9]|5[0-9]) %").containsMatchIn(label))
        assertTrue("the chapter title", hasText("Capítulo 3") || hasText("Capítulo 4"))
        slider.performTouchInput { up() }
        waitUntil("the jump", 15_000) { (reader().epubLocator?.spine ?: 0) in 2..3 }
    }
}

/** Finding 6: a stroke or a highlight starting at the screen's edge is the tool's, not the system Back gesture. */
@RunWith(AndroidJUnit4::class)
class EdgeGestureTest : RoundThreeBase() {
    @Test
    fun pdfHighlightFromTheLeftEdgeKeepsTheReader() {
        importPdf("Borde", 6)
        launch()
        openFromFocus()
        compose.onNodeWithTag("tool-RESALTAR").performClick()
        waitUntil("Resaltar") { reader().tool == ReaderTool.RESALTAR }
        val v = view("pdf-view") as PdfReaderView
        waitUntil("the excluded band") { onActivity { v.edgeBandForTests } != null }
        val r = viewRect(v)
        val y = r.centerY()
        ensureInput(v, "pdf page")
        Stylus.stroke(Stylus.line(PointF(r.left + 23 * density, y), PointF(r.left + r.width() * 0.6f, y), steps = 14))
        Thread.sleep(1200)
        assertTrue("the reader is still open", hasTag("page-area"))
        // Mano gives the edges back to the system.
        compose.onNodeWithTag("tool-MANO").performClick()
        waitUntil("no band under Mano") { onActivity { v.edgeBandForTests } == null }
    }

    @Test
    fun epubHighlightFromTheLeftEdgeKeepsTheReader() {
        importEpub("BordeEpub", listOf(TestEpubs.Doc("c1", "Uno", "<h1>Uno</h1>" + TestEpubs.prose(20))))
        launch()
        openFromFocus()
        waitUntil("the EPUB", 30_000) { reader().epubLocator != null }
        compose.onNodeWithTag("tool-RESALTAR").performClick()
        waitUntil("Resaltar") { reader().tool == ReaderTool.RESALTAR }
        val v = epubView()
        waitUntil("the excluded band") { onActivity { v.edgeBandForTests } != null }
        val r = viewRect(v)
        ensureInput(v, "epub page")
        Stylus.stroke(Stylus.line(PointF(r.left + 23 * density, r.centerY()), PointF(r.left + r.width() * 0.6f, r.centerY()), steps = 14))
        Thread.sleep(1200)
        assertTrue("the reader is still open", hasTag("page-area"))
    }

    @Test
    fun aNotesStrokeFromTheLeftEdgeKeepsTheReader() {
        importPdf("BordeNotas", 4)
        launch()
        openFromFocus()
        compose.onNodeWithTag("notas").performClick()
        waitUntil("the notes panel") { hasTag("notes-panel") }
        waitUntil("a sheet") { runCatching { view("sheet-canvas") }.isSuccess }
        val sheet = view("sheet-canvas") as SheetCanvasView
        waitUntil("the excluded band") { onActivity { sheet.edges.band } != null }
        val r = viewRect(sheet)
        ensureInput(sheet, "sheet")
        val y = r.top + (onActivity { sheet.edges.band!! }.let { (it.first + it.second) / 2f })
        Stylus.stroke(Stylus.line(PointF(r.left + 17 * density, y), PointF(r.left + r.width() * 0.5f, y), steps = 14))
        Thread.sleep(1200)
        assertTrue("the reader is still open", hasTag("page-area"))
    }
}

/** Finding 8: a resting mouse is not a pen in range; fingers still turn the EPUB page. */
@RunWith(AndroidJUnit4::class)
class MouseHoverTest : RoundThreeBase() {
    @Test
    fun aHoveringMouseLeavesFingersWorking() {
        importEpub("Raton", listOf(TestEpubs.Doc("c1", "Uno", "<h1>Uno</h1>" + TestEpubs.prose(40))))
        launch()
        openFromFocus()
        waitUntil("the EPUB", 30_000) { reader().epubLocator != null }
        val v = epubView()
        settled(v)
        val r = viewRect(v)
        ensureInput(v, "epub page")
        val ui = instrumentation.uiAutomation
        val t = SystemClock.uptimeMillis()
        for ((k, action) in listOf(MotionEvent.ACTION_HOVER_ENTER, MotionEvent.ACTION_HOVER_MOVE, MotionEvent.ACTION_HOVER_MOVE).withIndex()) {
            val props = arrayOf(MotionEvent.PointerProperties().apply { id = 0; toolType = MotionEvent.TOOL_TYPE_MOUSE })
            val coords = arrayOf(MotionEvent.PointerCoords().apply { x = r.centerX() + k * 4; y = r.centerY() })
            val e = MotionEvent.obtain(t, t + k * 16L, action, 1, props, coords, 0, 0, 1f, 1f, 0, 0, android.view.InputDevice.SOURCE_MOUSE, 0)
            ui.injectInputEvent(e, true)
            e.recycle()
        }
        Stylus.fingerSwipe(PointF(r.left + r.width() * 0.8f, r.centerY()), PointF(r.left + r.width() * 0.2f, r.centerY()), steps = 10, stepMs = 16)
        waitUntil("the finger turned the page") { onActivity { v.pageInSpineForTests } == 1 }
    }
}

/** Finding 9: «Ir a la página» focuses its field and the keyboard's action goes; the sheets stay below the status bar. */
@RunWith(AndroidJUnit4::class)
class PolishTest : RoundThreeBase() {
    @Test
    fun goToPageFocusesItsFieldAndTheImeActionGoes() {
        importPdf("Ir", 30)
        launch()
        openFromFocus()
        action("ir-a-pagina")
        waitUntil("the dialog") { hasTag("ir-a-campo") }
        waitUntil("the field focused") { runCatching { compose.onNodeWithTag("ir-a-campo").assertIsFocused() }.isSuccess }
        compose.onNodeWithTag("ir-a-campo").performTextInput("17")
        compose.onNodeWithTag("ir-a-campo").performImeAction()
        waitUntil("page 17") { reader().page == 17 }
        assertTrue("the dialog closed", !hasTag("ir-a-campo"))
    }

    private fun statusBarHeight(): Float = onActivity { a ->
        a.window.decorView.rootWindowInsets.getInsets(android.view.WindowInsets.Type.statusBars()).top.toFloat()
    }

    @Test
    fun sheetsStayBelowTheStatusBar() {
        importPdf("Hoja", 3)
        launch()
        waitUntil("the library", 20_000) { hasTag("focus-carousel") }
        val top = statusBarHeight()
        assertTrue("a status bar", top > 0)
        compose.onAllNodesWithText("Ficha")[0].performClick()
        waitUntil("the ficha") { hasTag("ficha") }
        Thread.sleep(600)
        val ficha = compose.onNodeWithTag("ficha").fetchSemanticsNode().boundsInWindow
        assertTrue("the ficha ($ficha) starts below the status bar ($top)", ficha.top >= top)
    }

    /** CA18 too: the tag autocomplete offers the existing tag with its count, above the keyboard, and reuses it. */
    @Test
    fun tagSuggestionsShowAndReuseTheExistingTag() {
        val a = importPdf("Etiquetado", 2)
        importPdf("Otro", 2)
        lib.edit(a, dev.lecturas.core.BookEdit(addTags = listOf("Juegos de Rol")))
        launch()
        waitUntil("the library", 20_000) { hasTag("focus-carousel") }
        waitUntil("Otro focused") { hasText("Otro") }
        // The focused book's ficha, editing.
        compose.onAllNodesWithText("Ficha")[0].performClick()
        waitUntil("the ficha") { hasTag("ficha") }
        compose.onAllNodesWithText("Editar")[0].performClick()
        waitUntil("the tag field") { hasTag("tag-input") }
        compose.onNodeWithTag("tag-input").performTextInput("juegos de ROL")
        waitUntil("the suggestion") { hasTag("tag-suggestions") }
        compose.onNodeWithTag("tag-suggestions").assertIsDisplayed()
        assertTrue("the existing tag with its count", hasText("Juegos de Rol · 1"))
        compose.onAllNodesWithText("Juegos de Rol · 1")[0].performClick()
        waitUntil("the tag added") {
            lib.books().any { it.tags.contains("Juegos de Rol") && it.id != a }
        }
        assertEquals("one tag, reused", 1, lib.tags().count { dev.lecturas.core.TagRules.key(it.tag.name) == dev.lecturas.core.TagRules.key("juegos de rol") })
    }
}

/** Findings 11 and 12: a notes send says what Libreta will add; every hand-off has a folder of its own. */
@RunWith(AndroidJUnit4::class)
class LibretaSendRoundThreeTest : RoundThreeBase() {
    @After
    fun resetStarter() { LibretaSend.starter = null }

    @Test
    fun aSecondSendWithNothingNewSaysSoAndPathsAreUnique() {
        val id = importPdf("Enviar", 3)
        val sent = ArrayList<android.net.Uri>()
        LibretaSend.starter = { i -> sent += i.data!!; true }
        launch()
        openFromFocus()
        // One sheet with ink.
        compose.onNodeWithTag("notas").performClick()
        waitUntil("the notes panel") { hasTag("notes-panel") }
        waitUntil("a sheet") { runCatching { view("sheet-canvas") }.isSuccess }
        val sheet = view("sheet-canvas")
        val r = viewRect(sheet)
        ensureInput(sheet, "sheet")
        Stylus.stroke(Stylus.line(PointF(r.centerX() - 80, r.centerY()), PointF(r.centerX() + 80, r.centerY() + 30)))
        waitUntil("the stroke saved") { dev.lecturas.core.NotesSheets.unsentCount(lib, id) == 1 }
        val book = lib.books().single { it.id == id }
        val p1 = withContextSend(book)
        waitUntil("the first send") { sent.size == 1 }
        val p2 = withContextSend(book)
        waitUntil("the second send") { sent.size == 2 }
        assertNotEquals("each hand-off has its own path", sent[0].path, sent[1].path)
        assertEquals("1 hoja nueva", p1)
        assertEquals("Libreta agrega lo que le falte", p2)
        // Both packages still readable (the first was not overwritten by the second).
        for (u in sent) assertNotNull(app.contentResolver.openInputStream(u)?.use { it.readBytes() })
    }

    /** Runs a «Enviar notas» through the same steps as the reader's send and returns the banner's count wording. */
    private fun withContextSend(book: dev.lecturas.core.Book): String {
        val unsent = dev.lecturas.core.NotesSheets.unsentCount(lib, book.id)
        val pkg = LibretaSend.write(app, book, LibretaPackages.Scope.Changed)
        assertTrue(LibretaSend.hand(app, book, pkg))
        return LibretaSend.sentWhat(LibretaPackages.Scope.Changed, pkg.items, unsent)
    }
}

/** Finding 7 (and the user's «nada recortado»): the Focus cover on a landscape tablet, the reader in odd windows. */
@RunWith(AndroidJUnit4::class)
class LayoutRoundThreeTest : RoundThreeBase() {
    private fun window(): android.graphics.RectF = onActivity { a -> android.graphics.RectF(0f, 0f, a.window.decorView.width.toFloat(), a.window.decorView.height.toFloat()) }

    private fun bounds(tag: String) = compose.onNodeWithTag(tag).fetchSemanticsNode().boundsInWindow

    @Test
    fun landscapeTabletFocusCoverIsFullSize() {
        importPdf("Tapa", 2)
        importPdf("Otra tapa", 2)
        launch()
        DeviceState.shell("wm size 2560x1600")
        DeviceState.shell("wm density 320")
        waitUntil("1280 dp wide") { onActivity { it.resources.configuration.screenWidthDp } in 1270..1290 }
        waitUntil("the Focus carousel", 20_000) { hasTag("focus-carousel") }
        Thread.sleep(500)
        val carousel = bounds("focus-carousel")
        val coverW = (carousel.height / density - 52f) / 1.4364f
        assertTrue("the focused cover is $coverW dp wide (SPEC: 254)", coverW >= 240f)
        val details = bounds("focus-details")
        val w = window()
        assertTrue("the details ($details) are on screen", details.bottom <= w.bottom + 1 && details.right <= w.right + 1)
        assertTrue("«Leer» on screen", hasText("Leer"))
    }

    @Test
    fun notesBelowAfterShrinkingLeaveTheBookItsPlace() {
        importPdf("Encoger", 4)
        launch()
        DeviceState.shell("wm size 2560x1600")
        DeviceState.shell("wm density 320")
        waitUntil("1280 dp wide") { onActivity { it.resources.configuration.screenWidthDp } in 1270..1290 }
        openFromFocus()
        compose.onNodeWithTag("notas").performClick()
        waitUntil("the notes panel") { hasTag("notes-panel") }
        DeviceState.shell("wm size reset")
        DeviceState.shell("wm density reset")
        waitUntil("the phone window") { onActivity { it.resources.configuration.screenWidthDp } < 600 }
        Thread.sleep(800)
        val page = bounds("page-area")
        val w = window()
        assertTrue("the book keeps a real height (${page.height} of ${w.height()})", page.height >= w.height() * 0.2f)
        assertTrue("the notes panel is inside the window", bounds("notes-panel").bottom <= w.bottom + 1)
    }

    /** A split-screen-sized window (half a phone's height) with the notes open and an EPUB. */
    @Test
    fun splitScreenSizedWindowFits() {
        importEpub("Mitad", listOf(TestEpubs.Doc("c1", "Uno", "<h1>Uno</h1>" + TestEpubs.prose(20))))
        launch()
        DeviceState.shell("wm size 1344x1400")
        waitUntil("a short window") { onActivity { it.resources.configuration.screenHeightDp } < 480 }
        openFromFocus()
        waitUntil("the EPUB", 30_000) { reader().epubLocator != null }
        val v = epubView()
        settled(v)
        assertShownIsMeasured(v, "short window")
        val w = window()
        for (tag in listOf("volver", "notas", "mas-opciones", "scrubber-slider")) {
            val b = bounds(tag)
            assertTrue("«$tag» $b inside $w", b.left >= -1 && b.top >= -1 && b.right <= w.right + 1 && b.bottom <= w.bottom + 1)
        }
        // The bars float over the page: it keeps the window's height whether they show or not.
        val page = bounds("page-area")
        assertTrue("the page takes the window (${page.height} of ${w.height()})", page.height >= w.height() * 0.75f)
        compose.onNodeWithTag("notas").performClick()
        waitUntil("the notes panel") { hasTag("notes-panel") }
        Thread.sleep(600)
        assertTrue("the book stays visible", bounds("page-area").height > 100)
        assertTrue("the notes panel inside", bounds("notes-panel").bottom <= w.bottom + 1)
    }

    /** A phone in landscape: the bars float over the page, and the EPUB shows two columns. */
    @Test
    fun landscapePhoneReaderUsesTheHeightAndTwoColumns() {
        importEpub("Apaisado", listOf(TestEpubs.Doc("c1", "Uno", "<h1>Uno</h1>" + TestEpubs.prose(40))))
        launch()
        DeviceState.shell("settings put system accelerometer_rotation 0")
        DeviceState.shell("settings put system user_rotation 1")
        waitUntil("landscape") { onActivity { it.window.decorView.width > it.window.decorView.height } }
        openFromFocus()
        waitUntil("the EPUB", 30_000) { reader().epubLocator != null }
        val v = epubView()
        settled(v)
        val w = window()
        val page = bounds("page-area")
        assertTrue("the page takes the height (${page.height} of ${w.height()})", page.height >= w.height() * 0.75f)
        assertTrue("two columns", onActivity { v.twoColumns })
        val cols = JsonValue.parse(eval(v, "parseFloat(getComputedStyle(document.body).columnWidth)")).doubleValue ?: 0.0
        assertTrue("a column is less than half the page ($cols)", cols < onActivity { v.width / density } / 2.0)
        assertShownIsMeasured(v, "two columns")
        val before = firstText(v)
        // Showing and hiding the bars does not lay the page out again.
        Stylus.fingerTap(PointF(viewRect(v).centerX(), viewRect(v).centerY()))
        waitUntil("chrome hidden") { !reader().chrome }
        settled(v)
        assertEquals(before, firstText(v))
    }
}
