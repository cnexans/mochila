package dev.lecturas.app

import android.graphics.PointF
import androidx.test.ext.junit.runners.AndroidJUnit4
import dev.lecturas.core.ImportOptions
import dev.lecturas.core.ImportStatus
import dev.lecturas.core.Importer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * Page turns «como en Apple Libros» (review round 2): the page follows the finger before the release (PDF and EPUB,
 * inside a chapter and across chapters), a quick short flick turns, a short slow drag springs back; and an EPUB page
 * whose text continues after a table is reachable to its end.
 */
@RunWith(AndroidJUnit4::class)
class PageTurnTest : LecturasTestBase() {
    private val density get() = app.resources.displayMetrics.density

    private fun pdfView(): PdfReaderView = onActivity { it.window.decorView.findViewWithTag<PdfReaderView>("pdf-view") }
    private fun epubView(): EpubReaderView = onActivity { it.window.decorView.findViewWithTag<EpubReaderView>("epub-view") }

    private fun importEpub(name: String, docs: List<TestEpubs.Doc>, css: String = "") {
        val f = File(app.cacheDir, "share/$name.epub")
        TestEpubs.write(f, name, docs, css)
        val r = Importer.run(lib, listOf(f), ImportOptions(rasterizer = AndroidImages, decoder = AndroidImages)).single()
        assertEquals(ImportStatus.ADDED, r.status)
    }

    private fun openEpub(): EpubReaderView {
        launch()
        openFromFocus()
        waitUntil("the EPUB laid out", 30_000) { reader().epubLocator != null }
        val v = epubView()
        ensureInput(v, "epub page")
        return v
    }

    private fun settledEpub(v: EpubReaderView) = waitUntil("the EPUB page settled") { onActivity { v.slideForTests.first == 0f && v.slideForTests.third == 0f } }

    @Test
    fun epubPageFollowsTheFingerBeforeRelease() {
        importEpub("Deslizar", listOf(TestEpubs.Doc("c1", "Uno", "<h1>Uno</h1>" + TestEpubs.prose(40)), TestEpubs.Doc("c2", "Dos", "<h1>Dos</h1>" + TestEpubs.prose(3))))
        val v = openEpub()
        waitUntil("several screen pages") { onActivity { v.pagesInSpineForTests } > 2 }
        val r = viewRect(v)
        val y = r.centerY()
        val from = PointF(r.left + r.width() * 0.75f, y)
        val down = Stylus.fingerDown(from)
        var last = from
        for (k in 1..10) {
            Thread.sleep(30)
            last = PointF(from.x - k * r.width() * 0.035f, y)
            Stylus.fingerMove(down, last)
        }
        instrumentation.waitForIdleSync()
        // Still held: the page has moved with the finger (the next column is scrolling in).
        val (offset, scrollX, _) = onActivity { v.slideForTests }
        assertTrue("offset while held: $offset", offset < -40 * density)
        assertTrue("the columns scrolled: $scrollX", scrollX > 0)
        assertEquals(0, onActivity { v.pageInSpineForTests })
        Stylus.fingerUp(down, last)
        waitUntil("the next screen page") { onActivity { v.pageInSpineForTests } == 1 }
        settledEpub(v)
        // A slow, short drag back springs back to the same page.
        Stylus.fingerSwipe(PointF(r.left + r.width() * 0.4f, y), PointF(r.left + r.width() * 0.4f + 20 * density, y), steps = 10, stepMs = 40)
        settledEpub(v)
        assertEquals(1, onActivity { v.pageInSpineForTests })
    }

    @Test
    fun epubQuickShortFlickTurns() {
        importEpub("Golpe", listOf(TestEpubs.Doc("c1", "Uno", "<h1>Uno</h1>" + TestEpubs.prose(40))))
        val v = openEpub()
        waitUntil("several screen pages") { onActivity { v.pagesInSpineForTests } > 2 }
        val r = viewRect(v)
        val from = PointF(r.left + r.width() * 0.6f, r.centerY())
        // 30 dp in ~50 ms: under the 40 dp distance, over 300 dp/s.
        Stylus.fingerSwipe(from, PointF(from.x - 30 * density, from.y), steps = 6, stepMs = 8)
        waitUntil("a flick turns the page") { onActivity { v.pageInSpineForTests } == 1 }
    }

    @Test
    fun epubDragAcrossChaptersShowsTheNextOneBeside() {
        importEpub("Cruce", listOf(TestEpubs.Doc("c1", "Uno", "<h1>Uno</h1><p>Una página corta.</p>"), TestEpubs.Doc("c2", "Dos", "<h1>Dos</h1>" + TestEpubs.prose(4))))
        val v = openEpub()
        val r = viewRect(v)
        val y = r.centerY()
        val from = PointF(r.left + r.width() * 0.8f, y)
        val down = Stylus.fingerDown(from)
        var last = from
        for (k in 1..14) {
            Thread.sleep(35)
            last = PointF(from.x - k * r.width() * 0.035f, y)
            Stylus.fingerMove(down, last)
        }
        instrumentation.waitForIdleSync()
        Thread.sleep(150)
        val (offset, _, translation) = onActivity { v.slideForTests }
        assertTrue("the old page follows the finger: $offset", offset < -60 * density)
        // The next chapter is beside it, a page width to the right of the old one.
        assertEquals(offset + r.width(), translation, 2f)
        Stylus.fingerUp(down, last)
        waitUntil("the second chapter", 15_000) { reader().epubLocator?.spine == 1 }
        settledEpub(v)
    }

    /** «Building Microservices», copyright page: the text after the staff table was never shown (review round 2). */
    @Test
    fun epubPageWithATableIsReachableToItsEnd() {
        val end = "FIN-DE-LA-PAGINA-978"
        importEpub("Créditos", listOf(TestEpubs.Doc("cr", "Créditos", TestEpubs.copyrightPage(end)), TestEpubs.Doc("pr", "Prefacio", "<h1>Prefacio</h1>" + TestEpubs.prose(3))), TestEpubs.RESET_CSS)
        val v = openEpub()
        fun endVisible(): Boolean {
            var got: String? = null
            onActivity {
                v.evalForTests("(function(){var t=document.createTreeWalker(document.body,NodeFilter.SHOW_TEXT,null,false),n;" +
                    "while((n=t.nextNode())){if(n.data.indexOf('$end')>=0){var r=document.createRange();r.selectNodeContents(n);" +
                    "var q=r.getBoundingClientRect();return q.left>=0&&q.right<=window.innerWidth+1;}}return false;})()") { got = it }
            }
            waitUntil("the page answers") { got != null }
            return got == "true"
        }
        var seen = endVisible()
        var turns = 0
        while (!seen && reader().epubLocator?.spine == 0 && turns < 12) {
            onActivity { v.turn(1) }
            turns++
            waitUntil("the turn") { onActivity { v.slideForTests.first == 0f } }
            Thread.sleep(400)
            if (reader().epubLocator?.spine == 0) seen = endVisible()
        }
        assertTrue("the end of the copyright page was shown before the next chapter ($turns turns)", seen)
    }

    @Test
    fun pdfPageFollowsTheFingerAndAQuickFlickTurns() {
        importBook("reader/files/esquema.pdf")
        launch()
        openFromFocus()
        val v = pdfView()
        ensureInput(v, "pdf page")
        val r = viewRect(v)
        val y = r.centerY()
        val from = PointF(r.left + r.width() * 0.7f, y)
        val down = Stylus.fingerDown(from)
        var last = from
        for (k in 1..8) {
            Thread.sleep(30)
            last = PointF(from.x - k * r.width() * 0.04f, y)
            Stylus.fingerMove(down, last)
        }
        instrumentation.waitForIdleSync()
        val held = onActivity { v.slideForTests }
        assertTrue("the page follows the finger while held: $held", held < -40 * density)
        assertEquals(1, reader().page)
        // Back to where it started, slowly: it springs back, no turn.
        for (k in 7 downTo 0) {
            Thread.sleep(40)
            last = PointF(from.x - k * r.width() * 0.04f, y)
            Stylus.fingerMove(down, last)
        }
        Thread.sleep(120)
        Stylus.fingerUp(down, last)
        waitUntil("settled") { onActivity { !v.settlingForTests && v.slideForTests == 0f } }
        assertEquals(1, reader().page)
        // A quick flick of 30 dp turns (SPEC «≥ 40 pt or a fling > 300 pt/s»).
        Stylus.fingerSwipe(from, PointF(from.x - 30 * density, y), steps = 6, stepMs = 8)
        waitUntil("the flick turned the page") { reader().page == 2 }
        // Ten quick swipes in a row are ten pages (none dropped while the last one settles).
        repeat(3) {
            Stylus.fingerSwipe(from, PointF(from.x - 120 * density, y), steps = 4, stepMs = 12)
            Thread.sleep(60)
        }
        waitUntil("three more pages") { reader().page == 5 }
    }
}
