package dev.lecturas.app

import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.PointF
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.click
import androidx.compose.ui.test.performTextInput
import androidx.test.ext.junit.runners.AndroidJUnit4
import dev.lecturas.core.Book
import dev.lecturas.core.LecturasArchive
import dev.lecturas.core.Locator
import dev.lecturas.core.bookmarks
import dev.lecturas.core.books
import dev.lecturas.core.highlights
import dev.lecturas.core.markerStrokeCount
import dev.lecturas.core.requireBook
import dev.lecturas.core.setProgress
import dev.lecturas.core.sheets
import dev.lecturas.core.stickyNotes
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** The app declares no INTERNET permission and cannot open sockets (docs/SPEC.md «Security», CA9). */
@RunWith(AndroidJUnit4::class)
class NoNetworkTest : LecturasTestBase() {
    @Test
    fun noInternetPermission() {
        val pm = app.packageManager
        val info = pm.getPackageInfo(app.packageName, PackageManager.PackageInfoFlags.of(PackageManager.GET_PERMISSIONS.toLong()))
        val requested = info.requestedPermissions?.toList() ?: emptyList()
        assertFalse("INTERNET is requested: $requested", "android.permission.INTERNET" in requested)
        assertEquals(PackageManager.PERMISSION_DENIED, app.checkSelfPermission("android.permission.INTERNET"))
        val refused = runCatching { java.net.Socket().use { it.connect(java.net.InetSocketAddress("10.0.2.2", 9), 1500) } }.exceptionOrNull()
        assertTrue("a socket could be opened", refused != null)
    }
}

/** Books arrive through «Compartir → Lecturas» / «Abrir con» with per-file status (CA1, CA22). */
@RunWith(AndroidJUnit4::class)
class ImportTest : LecturasTestBase() {
    @Test
    fun shareSeveralFilesImportsThemWithStatus() {
        val pdf = corpusFile("reader/files/esquema.pdf")
        val epub = corpusFile("reader/files/muestra2.epub")
        val junk = File(app.cacheDir, "share/notas.pdf").apply { writeText("no soy un PDF") }
        val uris = arrayListOf(pdf, epub, junk).map { Exports.uri(app, it) }
        val intent = Intent(Intent.ACTION_SEND_MULTIPLE).setClass(app, MainActivity::class.java).setType("*/*")
            .putParcelableArrayListExtra(Intent.EXTRA_STREAM, ArrayList(uris)).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        launch(intent)
        waitUntil("the batch summary", 60_000) { hasText("3 archivos · 2 cargados") }
        assertTrue(hasText("Rechazado"))
        val titles = lib.books().map { it.title }
        assertEquals(2, titles.size)
        assertTrue(titles.toString(), titles.any { it.contains("Esquema") })
    }

    @Test
    fun viewIntentOpensOneBookAndItsFicha() {
        val pdf = corpusFile("files/basic.pdf")
        val intent = Intent(Intent.ACTION_VIEW).setClass(app, MainActivity::class.java).setDataAndType(Exports.uri(app, pdf), "application/pdf")
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        launch(intent)
        waitUntil("the ficha of the new book", 60_000) { hasTag("ficha") }
        assertEquals(1, lib.books().size)
    }
}

/**
 * Mano (docs/SPEC.md «Tools», CA4): under Mano the S Pen only navigates — a pen swipe turns the page and nothing is
 * created; the finger always navigates. Then the other tools do create (highlight, marker, sticky).
 */
@RunWith(AndroidJUnit4::class)
class ManoTest : LecturasTestBase() {
    @Test
    fun penUnderManoTurnsPagesAndCreatesNothing() {
        val book = importBook("reader/files/esquema.pdf")
        launch()
        openFromFocus()
        val v = view("pdf-view")
        ensureInput(v, "mano")
        val r = viewRect(v)
        val y = r.centerY()
        Stylus.stroke(Stylus.line(PointF(r.right - r.width() * 0.25f, y), PointF(r.left + r.width() * 0.2f, y), steps = 12))
        waitUntil("page 2") { lib.requireBook(book.id).progress?.page == 2 || hasText("p. ii de 6") }
        // A pen tap and a pen drag over text: still nothing.
        Stylus.tap(PointF(r.centerX(), r.centerY()))
        Stylus.stroke(Stylus.line(PointF(r.centerX() - 100, r.top + r.height() * 0.2f), PointF(r.centerX() + 100, r.top + r.height() * 0.2f)))
        instrumentation.waitForIdleSync()
        Thread.sleep(600)
        assertEquals(0, lib.highlights(book.id).size)
        assertEquals(0, lib.markerStrokeCount(book.id))
        assertEquals(0, lib.stickyNotes(book.id).size)
        // The finger turns back.
        Stylus.stroke(Stylus.line(PointF(r.left + r.width() * 0.2f, y), PointF(r.right - r.width() * 0.25f, y), steps = 12), tool = android.view.MotionEvent.TOOL_TYPE_FINGER)
        waitUntil("page 1") { hasText("p. i de 6") }
    }

    @Test
    fun toolsCreateWithThePen() {
        val book = importBook("reader/files/esquema.pdf")
        launch()
        openFromFocus()
        val v = view("pdf-view")
        ensureInput(v, "tools")
        // Resaltar: drag over «Este libro de prueba» (line 2 of page 1, baseline at 842 − 740 = 102 pt).
        compose.onNodeWithTag("tool-RESALTAR").performClick()
        Thread.sleep(1500) // the page's positioned text loads in the background
        Stylus.stroke(Stylus.line(screenPoint(1, 74.0, 98.0), screenPoint(1, 230.0, 98.0), steps = 14))
        waitUntil("a highlight") { lib.highlights(book.id).size == 1 }
        assertTrue(lib.highlights(book.id)[0].text, lib.highlights(book.id)[0].text.startsWith("Este libro"))
        // Marcador libre: a stroke.
        compose.onNodeWithTag("tool-MARCADOR").performClick()
        Stylus.stroke(Stylus.line(screenPoint(1, 80.0, 300.0), screenPoint(1, 400.0, 320.0), steps = 20))
        waitUntil("a marker stroke") { lib.markerStrokeCount(book.id) == 1 }
        // Nota adhesiva: a tap creates and opens it; typed text is kept.
        compose.onNodeWithTag("tool-NOTA").performClick()
        Stylus.tap(screenPoint(1, 400.0, 500.0))
        waitUntil("the sticky card") { hasTag("sticky-card") }
        compose.onNodeWithTag("sticky-keyboard").performClick()
        compose.onNodeWithTag("sticky-text").performTextInput("Revisar la definición")
        compose.onAllNodesWithText("Cerrar nota")[0].performClick()
        waitUntil("a sticky note with text") { lib.stickyNotes(book.id).singleOrNull()?.text == "Revisar la definición" }
    }
}

/** Highlights, sticky notes and bookmarks survive the activity's recreation and a fresh process (CA5). */
@RunWith(AndroidJUnit4::class)
class PersistenceTest : LecturasTestBase() {
    @Test
    fun annotationsSurviveRecreationAndProcessDeath() {
        val book = importBook("reader/files/esquema.pdf")
        launch()
        openFromFocus()
        val v = view("pdf-view")
        ensureInput(v, "persistence")
        compose.onNodeWithTag("tool-RESALTAR").performClick()
        Thread.sleep(1500)
        Stylus.stroke(Stylus.line(screenPoint(1, 74.0, 98.0), screenPoint(1, 230.0, 98.0), steps = 14))
        waitUntil("a highlight") { lib.highlights(book.id).size == 1 }
        compose.onNodeWithTag("tool-NOTA").performClick()
        Stylus.tap(screenPoint(1, 300.0, 600.0))
        waitUntil("the sticky card") { hasTag("sticky-card") }
        // CA5: the pen writes ink on the card (handwriting-to-text is off there), and the keyboard types text.
        val ink = viewRect(view("sticky-ink"))
        Stylus.stroke(Stylus.line(PointF(ink.left + ink.width() * 0.2f, ink.centerY()), PointF(ink.left + ink.width() * 0.8f, ink.centerY() + 10), steps = 16))
        waitUntil("the note's ink") { lib.stickyNotes(book.id).singleOrNull()?.strokes?.isNotEmpty() == true }
        compose.onNodeWithTag("sticky-keyboard").performClick()
        compose.onNodeWithTag("sticky-text").performTextInput("Persistente")
        compose.onAllNodesWithText("Cerrar nota")[0].performClick()
        action("marcar")
        waitUntil("bookmark and sticky") { lib.bookmarks(book.id).size == 1 && lib.stickyNotes(book.id).singleOrNull()?.text == "Persistente" }
        val strokes = lib.stickyNotes(book.id).single().strokes.map { it.stroke.toList() }

        // 1. The activity is recreated (rotation, theme change): the reader comes back on the same book and page.
        scenario!!.recreate()
        waitUntil("the reader again") { hasTag("page-area") && hasText("Esquema") }

        // 2. As after process death: the activity goes, the library is closed and opened again from disk.
        scenario!!.close()
        scenario = null
        val hl = lib.highlights(book.id).map { it.json }
        LecturasApp.useHome(null)
        LecturasApp.useHome(home)
        assertEquals(hl, lib.highlights(book.id).map { it.json })
        assertEquals("Persistente", lib.stickyNotes(book.id).single().text)
        assertEquals(strokes, lib.stickyNotes(book.id).single().strokes.map { it.stroke.toList() })
        assertEquals(1, lib.bookmarks(book.id).single().locator.pdfPage)
        launch()
        openFromFocus()
        waitUntil("the bookmark shown") { reader().bookmarked }
        // The handwritten note opens with its ink.
        waitUntil("the sticky loaded") { reader().stickies.size == 1 }
        onActivity { reader().openSticky = reader().stickies.single().id }
        waitUntil("the card with ink") { hasTag("sticky-card") && compose.onAllNodesWithContentDescription("Nota adhesiva manuscrita").fetchSemanticsNodes().isNotEmpty() }
    }
}

/** The sheet's «p. N · ir» chip jumps the reader to the sheet's page (docs/SPEC.md «Notes» Reference, CA7). */
@RunWith(AndroidJUnit4::class)
class SheetsTest : LecturasTestBase() {
    @Test
    fun backDismissesPanelsBeforeLeavingReader() {
        importBook("reader/files/esquema.pdf")
        launch()
        openFromFocus()
        compose.onNodeWithTag("notas").performClick()
        waitUntil("sheet open") { hasTag("sheet-ref-chip") }
        onActivity { it.onBackPressedDispatcher.onBackPressed() }
        waitUntil("sheet closed") { !hasTag("sheet-ref-chip") && hasTag("page-area") }
        compose.onAllNodesWithContentDescription("Índice")[0].performClick()
        val close = compose.onAllNodesWithContentDescription("Cerrar el panel")
        waitUntil("index open") { close.fetchSemanticsNodes().isNotEmpty() }
        onActivity { it.onBackPressedDispatcher.onBackPressed() }
        waitUntil("index closed") { close.fetchSemanticsNodes().isEmpty() && hasTag("page-area") }
        onActivity { it.onBackPressedDispatcher.onBackPressed() }
        waitUntil("library") { hasTag("focus-carousel") }
    }

    @Test
    fun referenceChipJumpsToThePage() {
        val book = importBook("reader/files/esquema.pdf")
        lib.setProgress(book.id, Locator.Pdf(4, null), 4.0 / 6)
        launch()
        waitUntil("the cover") { hasTag("focus-carousel") }
        compose.onNodeWithTag("focus-carousel").performTouchInput { click() }
        waitUntil("reader after a single tap") { hasTag("page-area") }
        waitUntil("page 4 («2»)") { hasText("p. 2 de 6") }
        compose.onNodeWithTag("notas").performClick()
        waitUntil("a sheet at p. 2") { lib.sheets(book.id).singleOrNull()?.refLabel == "p. 2" && hasTag("sheet-ref-chip") }
        // Elsewhere in the book: the outline's «Prólogo» page (1, «i»).
        onActivity { it.window.decorView.findViewWithTag<PdfReaderView>("pdf-view").turn(-1) }
        waitUntil("page 3") { hasText("p. 1 de 6") }
        waitUntil("progress saved at page 3 (a sequential turn)") { lib.requireBook(book.id).progress?.page == 3 }
        compose.onNodeWithTag("sheet-ref-chip").performClick()
        waitUntil("back on p. 2") { hasText("p. 2 de 6") }
        // D21: a jump offers «Volver a p. 1» and keeps the saved position until a sequential turn.
        waitUntil("the back pill") { hasText("Volver a p. 1") }
        assertEquals(3, lib.requireBook(book.id).progress?.page)
        onActivity { it.window.decorView.findViewWithTag<PdfReaderView>("pdf-view").turn(1) }
        waitUntil("progress saved at page 5") { lib.requireBook(book.id).progress?.page == 5 }
    }
}

/** A full-text hit in the library opens the book at the hit's page (CA3). */
@RunWith(AndroidJUnit4::class)
class SearchTest : LecturasTestBase() {
    @Test
    fun searchHitOpensTheRightPage() {
        val book = importBook("reader/files/esquema.pdf")
        importBook("files/basic.pdf")
        launch()
        waitUntil("library") { hasTag("buscar") }
        compose.onNodeWithTag("buscar").performClick()
        compose.onNodeWithTag("search-field").performTextInput("sonda")
        waitUntil("a text hit") { compose.onAllNodesWithTag("hit").fetchSemanticsNodes().size == 1 }
        assertTrue(hasText("p. 2"))
        compose.onAllNodesWithTag("hit")[0].performClick()
        waitUntil("the reader at page 4 («2»)") { hasText("p. 2 de 6") }
        waitUntil("progress saved") { lib.requireBook(book.id).progress?.page == 4 }
    }
}

/**
 * CA8 cross-platform: a `.lecturas` written by the Swift CLI (`make e2e-android` puts it in the androidTest assets as
 * `fixtures/cli.lecturas`) imports on Android and exports back byte-identical; the export is left in the test output
 * for the Makefile to check with the CLI.
 */
@RunWith(AndroidJUnit4::class)
class CrossPlatformTest : LecturasTestBase() {
    @Test
    fun cliArchiveImportsIdentically() {
        val names = instrumentation.context.assets.list("fixtures")?.toList() ?: emptyList()
        val fixture = if ("cli.lecturas" in names) "fixtures/cli.lecturas" else "archives/basic.lecturas"
        val src = corpusFile(fixture, "cli.lecturas")
        val intent = Intent(Intent.ACTION_VIEW).setClass(app, MainActivity::class.java)
            .setDataAndType(Exports.uri(app, src), LecturasArchive.MIMETYPE).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        launch(intent)
        waitUntil("the imported book", 60_000) { lib.books().size == 1 }
        // The book row comes first, its annotations and notes after it: wait for the whole import (the batch's summary).
        waitUntil("the import done", 60_000) { hasText("1 archivo · 1 cargado") }
        val book: Book = lib.books().single()
        val out = File(app.cacheDir, "share/android-export.lecturas")
        LecturasArchive.export(lib, book.id, out)
        assertArrayEquals("the archive changed on the way through Android", src.readBytes(), out.readBytes())
        DeviceState.outputDir()?.let { dir -> out.copyTo(File(dir, "android-export.lecturas"), overwrite = true) }
    }
}

@RunWith(AndroidJUnit4::class)
class SemanticSampleTest {
    @Test fun unicodeWhitespaceOnDevice() {
        assertEquals("Libro | A B C", dev.lecturas.core.SemanticTopics.sample("Libro", "  A\u00a0 B\t\nC  "))
    }
}
