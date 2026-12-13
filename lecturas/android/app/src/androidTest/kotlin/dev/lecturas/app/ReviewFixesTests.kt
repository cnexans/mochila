package dev.lecturas.app

import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.PointF
import android.view.MotionEvent
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.test.ext.junit.runners.AndroidJUnit4
import dev.lecturas.core.Locator
import dev.lecturas.core.highlights
import dev.lecturas.core.markerStrokeCount
import dev.lecturas.core.requireBook
import dev.lecturas.core.setProgress
import dev.lecturas.core.stickyNotes
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import android.os.SystemClock
import kotlin.math.abs

/**
 * Regression tests for the Android review, round 1: tool state at reopen (D19), Mano with the pen over a sticky, D21
 * jumps and links, the reader letting the PDF go, «Enviar página actual» of an EPUB, «Abrir en Libreta» from the
 * ficha, EPUB column alignment (F20), «Anotar con el dedo» (D29), «Página oscura» (D24), the calco following the page
 * (D35/D36), the ficha's view mode and Ajustes.
 */
@RunWith(AndroidJUnit4::class)
class ReviewFixesTest : LecturasTestBase() {
    @After
    fun resetStarter() {
        LibretaSend.starter = null
    }

    private fun pdfView(): PdfReaderView = onActivity { it.window.decorView.findViewWithTag<PdfReaderView>("pdf-view") }

    private fun backToLibrary() {
        compose.onNodeWithTag("volver").performClick()
        waitUntil("the library") { !hasTag("page-area") }
    }

    /** D19: the reader always opens in Mano; the pen button brings back the last tool used. */
    @Test
    fun readerReopensInMano() {
        importBook("reader/files/esquema.pdf")
        launch()
        openFromFocus()
        assertEquals(ReaderTool.MANO, reader().tool)
        compose.onNodeWithTag("tool-MARCADOR").performClick()
        waitUntil("Marcador") { reader().tool == ReaderTool.MARCADOR }
        val first = reader()
        backToLibrary()
        openFromFocus()
        waitUntil("a new reader") { reader() !== first }
        assertEquals(ReaderTool.MANO, reader().tool)
        onActivity { reader().switchToPrevious() }
        assertEquals(ReaderTool.MARCADOR, reader().tool)
    }

    /** Closing the reader lets the PDF go (one copy of a large file in memory at a time, F1). */
    @Test
    fun closingTheReaderReleasesThePdf() {
        importBook("reader/files/esquema.pdf")
        launch()
        openFromFocus()
        waitUntil("the PDF open") { reader().openPdfForTests != null }
        val r = reader()
        backToLibrary()
        waitUntil("the PDF released") { r.openPdfForTests == null }
    }

    /** A pen drag that starts on a sticky note under Mano moves nothing and creates nothing (CA4). */
    @Test
    fun penOnAStickyUnderManoChangesNothing() {
        val book = importBook("reader/files/esquema.pdf")
        launch()
        openFromFocus()
        ensureInput(view("pdf-view"), "sticky")
        compose.onNodeWithTag("tool-NOTA").performClick()
        Stylus.tap(screenPoint(1, 300.0, 400.0))
        waitUntil("the sticky card") { hasTag("sticky-card") }
        onActivity { reader().openSticky = null }
        waitUntil("a sticky") { lib.stickyNotes(book.id).size == 1 }
        val before = lib.stickyNotes(book.id).single().anchor
        compose.onNodeWithTag("tool-MANO").performClick()
        waitUntil("Mano") { reader().tool == ReaderTool.MANO }
        Stylus.stroke(Stylus.line(screenPoint(1, 300.0, 400.0), screenPoint(1, 420.0, 520.0), steps = 12))
        instrumentation.waitForIdleSync()
        Thread.sleep(800)
        assertEquals(1, lib.stickyNotes(book.id).size)
        assertEquals(before, lib.stickyNotes(book.id).single().anchor)
        assertEquals(0, lib.highlights(book.id).size)
        assertEquals(0, lib.markerStrokeCount(book.id))
    }

    /** D21 + links: an internal link jumps (with «Volver a…») and the position is kept until a sequential turn. */
    @Test
    fun internalLinkJumpsAndOffersTheWayBack() {
        val book = importBook("reader/files/esquema.pdf")
        lib.setProgress(book.id, Locator.Pdf(3, null), 0.5)
        launch()
        openFromFocus()
        waitUntil("page 3 («1»)") { hasText("p. 1 de 6") }
        ensureInput(view("pdf-view"), "links")
        // «/Rect [72 100 200 120] /Dest page 5» on page 3: top-left (72, 722)–(200, 742).
        waitUntil("the links loaded") { reader().linksNow(3).isNotEmpty() }
        Stylus.fingerTap(screenPoint(3, 136.0, 732.0))
        waitUntil("page 5 («3»)") { hasText("p. 3 de 6") }
        waitUntil("the back pill") { hasTag("volver-pill") && hasText("Volver a p. 1") }
        assertEquals(3, lib.requireBook(book.id).progress?.page)
        compose.onNodeWithTag("volver-pill").performClick()
        waitUntil("back on page 3") { hasText("p. 1 de 6") && !hasTag("volver-pill") }
        // The external link shows the URL with «Copiar enlace», never opens it.
        Stylus.fingerTap(screenPoint(3, 136.0, 702.0))
        waitUntil("the link card") { hasText("https://example.com/libro") && hasText("Copiar enlace") }
    }

    /** «Enviar página actual» of an EPUB sends the screen page as a picture (D41, F6). */
    @Test
    fun epubSendPageSendsAnImage() {
        val book = importBook("reader/files/muestra2.epub")
        var sent: ByteArray? = null
        LibretaSend.starter = { i ->
            sent = app.contentResolver.openInputStream(i.data!!)?.use { it.readBytes() }
            i.`package` == LibretaSend.PACKAGE && i.type == LibretaSend.MIME
        }
        launch()
        openFromFocus()
        waitUntil("the EPUB page", 30_000) { reader().epubLocator != null }
        Thread.sleep(800)
        action("enviar-pagina")
        waitUntil("the package handed to Libreta", 30_000) { sent != null }
        val text = String(sent!!, Charsets.UTF_8)
        assertTrue(text.take(400), text.contains("image/png"))
        waitUntil("the confirmation") { hasText("Página enviada a Libreta") }
        assertTrue(lib.requireBook(book.id).id.isNotEmpty())
    }

    /** «Abrir en Libreta» in the ficha: the PDF to Libreta; without Libreta, the explanation; EPUB disabled (F7). */
    @Test
    fun openInLibretaFromTheFicha() {
        importBook("reader/files/esquema.pdf")
        var got: Intent? = null
        var installed = true
        LibretaSend.starter = { i -> got = i; installed }
        launch()
        waitUntil("the Focus carousel", 20_000) { hasTag("focus-carousel") }
        compose.onAllNodesWithText("Ficha")[0].performClick()
        waitUntil("the ficha") { hasTag("ficha") }
        // View mode from the library: «Editar», facts and counts.
        assertTrue(hasTag("ficha-editar"))
        waitUntil("the counts") { hasText("0 hojas · 0 resaltados · 0 notas adhesivas · 0 marcadores") }
        assertTrue(hasText("6 páginas"))
        compose.onNodeWithTag("abrir-en-libreta").performClick()
        waitUntil("the intent") { got != null }
        assertEquals("application/pdf", got!!.type)
        assertEquals(LibretaSend.PACKAGE, got!!.`package`)
        installed = false
        compose.onNodeWithTag("abrir-en-libreta").performClick()
        waitUntil("the missing-Libreta dialog") { hasTag("missing-libreta") }
    }

    @Test
    fun openInLibretaIsOffForEpub() {
        importBook("reader/files/muestra2.epub")
        launch()
        waitUntil("the Focus carousel", 20_000) { hasTag("focus-carousel") }
        compose.onAllNodesWithText("Ficha")[0].performClick()
        waitUntil("the ficha") { hasTag("ficha") }
        compose.onNodeWithTag("abrir-en-libreta").assertIsNotEnabled()
        assertTrue(hasText("Libreta abre PDF, no EPUB"))
    }

    /** F20: an EPUB page turn or jump lands on a whole column (scrollX a multiple of the page width). */
    @Test
    fun epubPagesStayOnWholeColumns() {
        importBook("reader/files/muestra2.epub")
        launch()
        openFromFocus()
        waitUntil("the EPUB page", 30_000) { reader().epubLocator != null }
        val v = onActivity { it.window.decorView.findViewWithTag<EpubReaderView>("epub-view") }
        fun check(what: String) {
            var got: Triple<Double, Double, Int>? = null
            onActivity { v.scrollState { x, w, c -> got = Triple(x, w, c) } }
            waitUntil("scroll state $what") { got != null }
            val (x, w, c) = got!!
            assertTrue("$what: width $w", w > 0)
            val cols = x / w
            assertTrue("$what: scrollX $x is not a whole column of $w", abs(cols - Math.round(cols)) < 0.01)
            assertEquals("$what: column", c.toDouble(), cols, 0.01)
        }
        check("at open")
        repeat(3) { k ->
            onActivity { v.turn(1) }
            Thread.sleep(700)
            check("after turn ${k + 1}")
        }
        onActivity { reader().seekEpub(0.6) }
        waitUntil("the jump", 10_000) { (reader().epubLocator?.progression ?: 0.0) > 0.3 }
        Thread.sleep(900)
        check("after a jump")
    }

    /** D29 «Anotar con el dedo»: one finger draws with the marker; with the setting off it navigates. */
    @Test
    fun fingerAnnotatesWhenEnabled() {
        val book = importBook("reader/files/esquema.pdf")
        launch()
        openFromFocus()
        ensureInput(view("pdf-view"), "finger")
        compose.onNodeWithTag("tool-MARCADOR").performClick()
        val finger = MotionEvent.TOOL_TYPE_FINGER
        // Off (default): the finger only navigates.
        Stylus.stroke(Stylus.line(screenPoint(1, 80.0, 300.0), screenPoint(1, 400.0, 320.0), steps = 20), tool = finger)
        Thread.sleep(800)
        assertEquals(0, lib.markerStrokeCount(book.id))
        ReadingSettings.fingerAnnotates = true
        onActivity { pdfView().sync() }
        // Navigate back to page 1 if the stroke turned the page.
        onActivity { reader().jumpTo(Locator.Pdf(1, null)) }
        waitUntil("page 1") { hasText("p. i de 6") }
        Thread.sleep(500)
        Stylus.stroke(Stylus.line(screenPoint(1, 80.0, 300.0), screenPoint(1, 400.0, 320.0), steps = 20), tool = finger)
        waitUntil("a finger marker stroke") { lib.markerStrokeCount(book.id) == 1 }
        // Two fingers still navigate (a pinch draws nothing).
        val r = viewRect(view("pdf-view"))
        Stylus.pinch(PointF(r.centerX(), r.centerY()), 200f, 420f)
        Thread.sleep(800)
        assertEquals(1, lib.markerStrokeCount(book.id))
    }

    /** D24: the dark-page filter turns white paper dark and black text light, keeping a colour's hue. */
    @Test
    fun darkPageFilterInvertsLightnessKeepingHue() {
        fun through(c: Int): Int {
            val src = Bitmap.createBitmap(1, 1, Bitmap.Config.ARGB_8888).apply { setPixel(0, 0, c) }
            val out = Bitmap.createBitmap(1, 1, Bitmap.Config.ARGB_8888)
            Canvas(out).drawBitmap(src, 0f, 0f, Paint().apply { colorFilter = PdfReaderView.DARK_PAGE })
            return out.getPixel(0, 0)
        }
        val white = through(Color.WHITE)
        assertTrue("white → ${Integer.toHexString(white)}", Color.red(white) < 40 && Color.green(white) < 40 && Color.blue(white) < 40)
        val black = through(Color.BLACK)
        assertTrue("black → ${Integer.toHexString(black)}", Color.red(black) > 215 && Color.green(black) > 215 && Color.blue(black) > 215)
        val red = through(Color.rgb(200, 30, 30))
        assertTrue("red → ${Integer.toHexString(red)}", Color.red(red) > Color.green(red) && Color.red(red) > Color.blue(red))
    }

    /** D35/D36: fingers on the calco drive the page (pinch zooms page and sheet together; a swipe turns). */
    @Test
    fun calcoFollowsThePage() {
        importBook("reader/files/esquema.pdf")
        LecturasApp.prefs(app).edit().putBoolean("calco", true).commit()
        launch()
        openFromFocus()
        compose.onNodeWithTag("notas").performClick()
        waitUntil("the calco") { reader().calcoShown && hasTag("calco-new-sheet") }
        // A first sheet for this page (the calco shows the sheet of the page; there is none yet).
        compose.onNodeWithTag("calco-new-sheet").performClick()
        waitUntil("the sheet canvas") { runCatching { view("sheet-canvas") }.isSuccess }
        val canvas = view("sheet-canvas")
        ensureInput(canvas, "calco")
        val before = onActivity { reader().pageViewRect?.invoke() }
        assertNotNull(before)
        val r = viewRect(canvas)
        // Spans above ScaleGestureDetector's minimum (about 27 mm: ~510 px at 480 dpi).
        val wide = r.width() * 0.9f
        Stylus.pinch(PointF(r.centerX(), r.centerY()), wide * 0.6f, wide, steps = 20)
        waitUntil("the page zoomed") { (onActivity { reader().pageViewRect?.invoke() }?.width() ?: 0f) > before!!.width() * 1.2f }
        // A pinch back out, then a swipe turns the page under the calco.
        Stylus.pinch(PointF(r.centerX(), r.centerY()), wide, wide * 0.55f, steps = 20)
        Thread.sleep(600)
        val page = reader().page
        Stylus.fingerDrag(PointF(r.right - r.width() * 0.15f, r.centerY()), PointF(r.left + r.width() * 0.15f, r.centerY()), steps = 8)
        waitUntil("the next page") { reader().page == page + 1 }
    }

    /** Ajustes (D16/D17): reachable from «⋯»; the reading switches are stored. */
    @Test
    fun ajustesOpensAndStoresTheSwitches() {
        importBook("reader/files/esquema.pdf")
        launch()
        waitUntil("the library", 20_000) { hasTag("library-more") }
        compose.onNodeWithTag("library-more").performClick()
        waitUntil("the menu") { hasTag("ajustes-item") }
        compose.onNodeWithTag("ajustes-item").performClick()
        waitUntil("Ajustes") { hasTag("ajustes") }
        assertTrue(hasText("Anotar con el dedo"))
        assertTrue(hasTag("exportar-toda"))
        assertNull(LecturasApp.prefs(app).all["fingerAnnotates"])
        compose.onAllNodesWithText("Anotar con el dedo")[0].performClick()
        waitUntil("stored") { ReadingSettings.fingerAnnotates }
    }
}

/**
 * F15: an EPUB whose first page is a cover page built like many publishers' (a `display:table` body absolutely
 * positioned at full height, the image `height: 90vh`) shows the image: it is served from the book and decoded.
 */
@RunWith(AndroidJUnit4::class)
class EpubCoverPageTest : LecturasTestBase() {
    private fun coverEpub(): java.io.File {
        val png = java.io.ByteArrayOutputStream().also { out ->
            Bitmap.createBitmap(300, 450, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.rgb(30, 90, 160)) }
                .compress(Bitmap.CompressFormat.PNG, 100, out)
        }.toByteArray()
        val f = java.io.File(app.cacheDir, "share/tapa.epub").apply { parentFile?.mkdirs() }
        java.util.zip.ZipOutputStream(f.outputStream()).use { z ->
            fun put(name: String, bytes: ByteArray, stored: Boolean = false) {
                val e = java.util.zip.ZipEntry(name)
                if (stored) {
                    e.method = java.util.zip.ZipEntry.STORED
                    e.size = bytes.size.toLong()
                    e.crc = java.util.zip.CRC32().apply { update(bytes) }.value
                }
                z.putNextEntry(e); z.write(bytes); z.closeEntry()
            }
            put("mimetype", "application/epub+zip".toByteArray(), stored = true)
            put("META-INF/container.xml", """<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>""".toByteArray())
            put("OEBPS/content.opf", """<?xml version="1.0" encoding="UTF-8"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">tapa-1</dc:identifier><dc:title>Libro con tapa</dc:title><dc:language>es</dc:language><meta name="cover" content="img"/></metadata><manifest><item id="cover" href="cover.xhtml" media-type="application/xhtml+xml"/><item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/><item id="img" href="Images/cover.png" media-type="image/png" properties="cover-image"/><item id="css" href="Styles/cover.css" media-type="text/css"/><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/></manifest><spine><itemref idref="cover"/><itemref idref="c1"/></spine></package>""".toByteArray())
            put("OEBPS/nav.xhtml", """<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Índice</title></head><body><nav epub:type="toc"><ol><li><a href="c1.xhtml">Uno</a></li></ol></nav></body></html>""".toByteArray())
            put("OEBPS/Styles/cover.css", "body{display:table;position:absolute;margin:0;padding:0;height:100%;width:100%}div.cover{display:table-cell;vertical-align:middle;text-align:center}img{height:90vh;max-width:100%}".toByteArray())
            put("OEBPS/cover.xhtml", """<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>Tapa</title><link rel="stylesheet" type="text/css" href="Styles/cover.css"/></head><body><div class="cover"><img src="Images/cover.png" alt="Tapa"/></div></body></html>""".toByteArray())
            put("OEBPS/c1.xhtml", """<?xml version="1.0" encoding="UTF-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>Uno</title></head><body><h1>Uno</h1><p>Un párrafo de prueba para el capítulo uno.</p></body></html>""".toByteArray())
            put("OEBPS/Images/cover.png", png)
        }
        return f
    }

    @Test
    fun coverPageImageLoads() {
        val f = coverEpub()
        val r = dev.lecturas.core.Importer.run(lib, listOf(f), dev.lecturas.core.ImportOptions(rasterizer = AndroidImages, decoder = AndroidImages)).single()
        assertEquals(dev.lecturas.core.ImportStatus.ADDED, r.status)
        launch()
        openFromFocus()
        waitUntil("the EPUB page", 30_000) { reader().epubLocator != null }
        val v = onActivity { it.window.decorView.findViewWithTag<EpubReaderView>("epub-view") }
        var got: String? = null
        waitUntil("the cover decoded", 15_000) {
            got = null
            onActivity { v.evalForTests("(function(){var i=document.images[0];return i?[i.complete,i.naturalWidth,i.getBoundingClientRect().height]:null})()") { got = it } }
            SystemClock.sleep(300)
            val a = got?.let { runCatching { dev.libreta.core.JsonValue.parse(it).arrayValue }.getOrNull() }
            a != null && a[0].boolValue == true && (a[1].intValue ?: 0) == 300 && (a[2].doubleValue ?: 0.0) > 50.0
        }
    }
}
