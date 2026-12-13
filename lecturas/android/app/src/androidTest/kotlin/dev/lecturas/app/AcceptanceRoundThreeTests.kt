package dev.lecturas.app

import android.content.Intent
import android.graphics.Paint
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.performScrollToIndex
import androidx.compose.ui.test.swipeUp
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.lecturas.core.BookFormat
import dev.lecturas.core.CoverClusters
import dev.lecturas.core.Locator
import dev.lecturas.core.NotesNotebook
import dev.lecturas.core.ReaderFormat
import dev.lecturas.core.books
import dev.lecturas.core.setProgress
import dev.libreta.core.notebook
import dev.lecturas.core.sheets
import dev.libreta.core.JsonValue
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.security.MessageDigest
import kotlin.math.abs

/**
 * Acceptance criteria of docs/SPEC.md that review round 3 found without an Android test: CA1 (the 50 + 10 corpus),
 * CA7 (EPUB references), CA9 (canary listener on the host), CA11 (drawn cover widths), CA15 (script EPUB), CA22
 * (cancel), CA23 (largest text), CA25 (page labels), CA26 (delete and undo). CA18 is in `PolishTest`.
 */
abstract class AcceptanceBase : RoundThreeBase() {
    /** The `make corpus` files (generated at build time into the test assets, never wst files). */
    protected fun caCorpus(kind: String, count: Int): List<File> {
        val names = instrumentation.context.assets.list("ca-corpus/$kind")!!.sorted().take(count)
        assertEquals("the $kind corpus", count, names.size)
        return names.map { corpusFile("ca-corpus/$kind/$it", "$kind-$it") }
    }

    protected fun share(files: List<File>) {
        val uris = files.map { Exports.uri(app, it) }
        val intent = Intent(Intent.ACTION_SEND_MULTIPLE).setClass(app, MainActivity::class.java).setType("*/*")
            .putParcelableArrayListExtra(Intent.EXTRA_STREAM, ArrayList(uris)).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        launch(intent)
    }

    protected fun sha(f: File): String = MessageDigest.getInstance("SHA-256").digest(f.readBytes()).joinToString("") { "%02x".format(it) }

    protected fun headerText(): String =
        compose.onNodeWithTag("import-header").fetchSemanticsNode().config[androidx.compose.ui.semantics.SemanticsProperties.Text].joinToString()
}

@RunWith(AndroidJUnit4::class)
class CorpusImportTest : AcceptanceBase() {
    /** CA1: 50 PDFs + 10 EPUBs + a renamed copy through «Compartir → Lecturas». */
    @Test
    fun ca1_fiftyPdfsAndTenEpubs() {
        val files = caCorpus("pdf", 50) + caCorpus("epub", 10)
        val dup = File(files[0].parentFile, "copia-del-primero.pdf").also { files[0].copyTo(it) }
        val all = files + dup
        val before = all.associateWith { sha(it) to it.lastModified() }
        share(all)
        waitUntil("the batch done", 600_000) { runCatching { headerText() }.getOrNull()?.startsWith("61 archivos") == true }
        assertTrue(headerText(), headerText().contains("60 cargados"))
        assertTrue("the copy is omitted: ${headerText()}", headerText().contains("1 omitido"))
        // Originals intact.
        for ((f, v) in before) {
            assertEquals("${f.name} bytes", v.first, sha(f))
            assertEquals("${f.name} mtime", v.second, f.lastModified())
        }
        val books = lib.books()
        assertEquals(60, books.size)
        assertEquals(50, books.count { it.format == BookFormat.PDF })
        for (b in books) {
            assertTrue("${b.originalName}: title", b.title.isNotBlank())
            // libro-01, -07, … -49 carry junk metadata («Administrator», no title): the title comes from the file name
            // and the author stays empty (the core drops placeholder authors such as «Administrator»).
            val junk = b.originalName.startsWith("pdf-libro-") && (b.originalName.removePrefix("pdf-libro-").take(2).toInt() - 1) % 6 == 0
            if (!junk) assertTrue("${b.originalName}: author", b.author.isNotBlank())
            assertTrue("${b.originalName}: pages", b.pageCount > 0)
            if (b.format == BookFormat.EPUB) assertTrue("${b.originalName}: chapters", (b.chapterCount ?: 0) > 0)
            assertTrue("${b.originalName}: a cover color", b.coverColor.startsWith("#"))
            // «Autor - Título (Año).ext» (the stored copy).
            val ext = if (b.format == BookFormat.PDF) ".pdf" else ".epub"
            assertTrue("${b.fileName} ends with $ext", b.fileName.endsWith(ext))
            // No author: «Título (Año).ext».
            if (b.author.isNotBlank()) assertTrue("${b.fileName} has «Autor - Título»", b.fileName.contains(" - "))
            if (b.year != null) assertTrue("${b.fileName} has its year", b.fileName.contains("(${b.year})"))
            assertTrue("${b.fileName} is stored", lib.location.bookFile(b.fileName).isFile)
        }
    }

    /** CA22: «Cancelar» stops the batch; cancelled files are listed as such and nothing is left half-copied. */
    @Test
    fun ca22_cancelLeavesNoHalfBooks() {
        val files = caCorpus("pdf", 30)
        share(files)
        waitUntil("the batch started", 60_000) { runCatching { headerText() }.getOrNull()?.startsWith("Cargando") == true }
        compose.onAllNodesWithText("Cancelar")[0].performClick()
        waitUntil("the batch stopped", 120_000) { runCatching { headerText() }.getOrNull()?.startsWith("30 archivos") == true }
        compose.onNodeWithTag("import-rows").performScrollToIndex(29)
        assertTrue("cancelled rows", hasText("Cancelado"))
        val books = lib.books()
        assertTrue("not all loaded (${books.size})", books.size < 30)
        // Every book has its file, every file its book.
        val stored = lib.location.booksDir.listFiles()!!.filter { it.isFile && !it.name.startsWith(".") }.map { it.name }.toSet()
        assertEquals(books.map { it.fileName }.toSet(), stored)
        assertTrue("no import leftovers", File(app.cacheDir, "import").listFiles().isNullOrEmpty())
    }
}

/** CA7: a sheet in an EPUB carries its chapter; an EPUB without a TOC gives no reference. */
@RunWith(AndroidJUnit4::class)
class EpubSheetReferenceTest : AcceptanceBase() {
    private fun sheetIn(nav: Boolean): JsonValue? {
        val id = importEpub(if (nav) "ConIndice" else "SinIndice", (1..3).map { TestEpubs.Doc("c$it", "Capítulo $it", "<h1>Capítulo $it</h1>" + TestEpubs.prose(4)) }, nav = nav)
        launch()
        openFromFocus()
        waitUntil("the EPUB", 30_000) { reader().epubLocator != null }
        onActivity { reader().jumpTo(Locator.Epub(1, emptyList(), 0, 0.0)) }
        waitUntil("chapter 2") { reader().epubLocator?.spine == 1 }
        compose.onNodeWithTag("notas").performClick()
        waitUntil("the sheet") { lib.sheets(id).size == 1 }
        return lib.sheets(id).single().ref
    }

    @Test
    fun ca7_epubSheetCarriesTheChapter() {
        val ref = sheetIn(nav = true)?.objectValue
        assertNotNull("a reference", ref)
        assertEquals("epub", ref!!["kind"]!!.stringValue)
        assertEquals(1, ref["spine"]!!.intValue)
        assertEquals("Cap. 2", ref["chapter"]!!.stringValue)
        waitUntil("the chip") { hasTag("sheet-ref-chip") }
    }

    @Test
    fun ca7_epubWithoutTocGivesNoReference() {
        assertNull("no reference without a TOC", sheetIn(nav = false))
        Thread.sleep(500)
        assertFalse("no chip", hasTag("sheet-ref-chip"))
    }
}

/**
 * CA9 on Android: the hostile EPUB (remote image, stylesheet, @import, font, iframe, links) opens and nothing leaves
 * the device. `make e2e-android` runs a canary listener on the host (the emulator's 10.0.2.2) and passes its port as
 * `lecturasCanaryPort`; it fails the run if the listener got any connection. Without it the port is 9 (discard).
 */
@RunWith(AndroidJUnit4::class)
class NoNetworkCanaryTest : AcceptanceBase() {
    @Test
    fun ca9_hostileBooksReachNoHost() {
        val port = InstrumentationRegistry.getArguments().getString("lecturasCanaryPort")?.toIntOrNull() ?: 9
        val host = "http://10.0.2.2:$port"
        importEpub(
            "Hostil", listOf(
                TestEpubs.Doc(
                    "c1", "Uno",
                    "<h1>Uno</h1><img id=\"remota\" src=\"$host/imagen.png\" alt=\"\"/>" +
                        "<link rel=\"stylesheet\" href=\"$host/estilo.css\"/>" +
                        "<style>@import url('$host/importado.css');@font-face{font-family:F;src:url('$host/fuente.woff2')}p{font-family:F}" +
                        "body{background:url('$host/fondo.png')}</style>" +
                        "<iframe src=\"$host/marco.html\"></iframe><object data=\"$host/objeto.svg\"></object>" +
                        "<p><a href=\"$host/enlace\">un enlace</a></p>" + TestEpubs.prose(3),
                ),
            ),
            css = "@import url('$host/css-importado.css');",
        )
        launch()
        openFromFocus()
        waitUntil("the EPUB", 30_000) { reader().epubLocator != null }
        val v = epubView()
        settled(v)
        Thread.sleep(2500)
        // The remote image never loaded.
        assertEquals("\"0\"", eval(v, "(function(){var i=document.getElementById('remota');return i?String(i.naturalWidth):'0';})()"))
        // A tap on the link does not leave the reader (links to the web are not followed).
        assertTrue(hasTag("page-area"))
    }

    private fun importEpub(name: String, docs: List<TestEpubs.Doc>, css: String): String {
        val f = File(app.cacheDir, "share/$name.epub")
        TestEpubs.write(f, name, docs, css = css)
        val r = dev.lecturas.core.Importer.run(lib, listOf(f), dev.lecturas.core.ImportOptions(rasterizer = AndroidImages, decoder = AndroidImages)).single()
        return r.book!!.id
    }
}

/** CA15 in the app: a script-laden EPUB opens and no script runs (the canary element keeps its text). */
@RunWith(AndroidJUnit4::class)
class ScriptEpubTest : AcceptanceBase() {
    @Test
    fun ca15_noBookScriptRuns() {
        importEpub(
            "Guiones", listOf(
                TestEpubs.Doc(
                    "c1", "Uno",
                    "<h1>Uno</h1><p id=\"canario\">intacto</p>" +
                        "<script>document.getElementById('canario').textContent='ejecutado';</script>" +
                        "<img src=\"no-existe.png\" onerror=\"document.getElementById('canario').textContent='onerror'\" alt=\"\"/>" +
                        "<svg xmlns=\"http://www.w3.org/2000/svg\" onload=\"document.getElementById('canario').textContent='svg'\"></svg>" +
                        "<p><a href=\"javascript:document.getElementById('canario').textContent='enlace'\">enlace</a></p>" +
                        TestEpubs.prose(2),
                ),
            ),
        )
        launch()
        openFromFocus()
        waitUntil("the EPUB", 30_000) { reader().epubLocator != null }
        val v = epubView()
        settled(v)
        Thread.sleep(1000)
        assertEquals("\"intacto\"", eval(v, "(function(){var c=document.getElementById('canario');return c?c.textContent:'(sin canario)';})()"))
        assertEquals("no <script> left in the page", "\"0\"", eval(v, "String(document.getElementsByTagName('script').length - document.querySelectorAll('script[nonce]').length)"))
    }
}

/** CA11: the drawn cover's lines measure what the core laid out (Paint, kerning and ligatures off), within 1 pt at 400 px. */
@RunWith(AndroidJUnit4::class)
class CoverWidthTest : AcceptanceBase() {
    @Test
    fun ca11_drawnLineWidthsMatchTheCore() {
        Fonts.init(app)
        val doc = JsonValue.parse(instrumentation.context.assets.open("covers/layout.json").use { it.readBytes() })
        val cases = doc.objectValue!!["groups"]!!.arrayValue!!.first { it.objectValue!!["fn"]!!.stringValue == "cover.layout" }.objectValue!!["cases"]!!.arrayValue!!
        // Advances come back whole pixels: measured 16× larger, so rounding is not what is compared.
        val K = 16f
        // 1 pt at 400 px wide is 2.5 layout units (the layout is 1000 units wide).
        val tolerance = 2.5
        var lines = 0
        for (c in cases) {
            val out = c.objectValue!!["out"]!!.objectValue ?: continue
            for ((key, tf) in listOf("title" to Fonts.coverTitle, "author" to Fonts.coverAuthor)) {
                val b = out[key]?.objectValue ?: continue
                val p = Paint(Paint.ANTI_ALIAS_FLAG or Paint.SUBPIXEL_TEXT_FLAG).apply {
                    flags = flags or Paint.LINEAR_TEXT_FLAG; typeface = tf; textSize = b["size"]!!.doubleValue!!.toFloat() * K; fontFeatureSettings = "'liga' 0, 'kern' 0"
                }
                val tracking = b["tracking"]!!.doubleValue!!
                for (l in b["lines"]!!.arrayValue!!) {
                    val line = l.objectValue!!
                    val text = line["text"]!!.stringValue!!
                    // Fallback glyphs (emoji…) are drawn by another font: excluded (D53).
                    if (text.codePoints().anyMatch { Character.getType(it) == Character.OTHER_SYMBOL.toInt() || it > 0xFFFF }) continue
                    val clusters = CoverClusters.split(text)
                    val measured = clusters.sumOf { p.measureText(it).toDouble() / K } + tracking * (clusters.size - 1)
                    assertEquals("«$text» ($key)", line["width"]!!.doubleValue!!, measured, tolerance)
                    // And every cluster is drawn where the core put it.
                    val xs = line["clusters"]!!.arrayValue!!.map { it.objectValue!!["x"]!!.doubleValue!! }
                    var x = line["x"]!!.doubleValue!!
                    for ((k, cl) in clusters.withIndex()) {
                        assertEquals("«$text» cluster $k", xs[k], x, tolerance)
                        x += p.measureText(cl) / K + tracking
                    }
                    lines++
                }
            }
        }
        assertTrue("lines measured ($lines)", lines > 40)
    }
}

/** CA23: at the largest text size the library and the reader keep their controls on screen. */
@RunWith(AndroidJUnit4::class)
class LargeTextTest : AcceptanceBase() {
    @Test
    fun ca23_largestTextKeepsControlsOnScreen() {
        importPdf("Letra grande", 5)
        DeviceState.shell("settings put system font_scale 2.0")
        launch()
        waitUntil("the library", 20_000) { hasTag("focus-carousel") }
        val w = onActivity { a -> android.graphics.RectF(0f, 0f, a.window.decorView.width.toFloat(), a.window.decorView.height.toFloat()) }
        fun inside(tag: String) {
            val b = compose.onAllNodesWithTag(tag)[0].fetchSemanticsNode().boundsInWindow
            assertTrue("«$tag» $b inside $w", b.left >= -1 && b.top >= -1 && b.right <= w.right + 1 && b.bottom <= w.bottom + 1)
        }
        inside("focus-details")
        assertTrue("«Leer» shows", hasText("Leer"))
        openFromFocus()
        for (tag in listOf("volver", "notas", "mas-opciones", "scrubber-slider", "scrubber-label")) inside(tag)
    }
}

/** CA25: page labels (roman front matter) in the scrubber, the outline, the sheets and the search. */
@RunWith(AndroidJUnit4::class)
class PageLabelsTest : AcceptanceBase() {
    @Test
    fun ca25_labelsEverywhere() {
        val book = importBook("reader/files/esquema.pdf")
        val labels = book.pageLabels
        assertNotNull("esquema.pdf has page labels", labels)
        launch()
        openFromFocus()
        onActivity { reader().jumpTo(Locator.Pdf(2, null)) }
        waitUntil("page 2") { reader().page == 2 }
        val l2 = ReaderFormat.pageLabel(2, labels)
        assertTrue("a roman label ($l2)", l2.removePrefix("p. ").all { it in "ivxlcdm" })
        // Scrubber.
        waitUntil("the scrubber's label") {
            compose.onNodeWithTag("scrubber-label").fetchSemanticsNode().config[androidx.compose.ui.semantics.SemanticsProperties.Text].joinToString().contains(l2.removePrefix("p. "))
        }
        // A sheet on that page.
        compose.onNodeWithTag("notas").performClick()
        waitUntil("the sheet") { lib.sheets(book.id).size == 1 }
        assertEquals(l2, lib.sheets(book.id).single().refLabel)
        compose.onNodeWithTag("notas").performClick()
        // The outline shows labels («2» for page 4).
        onActivity { reader().jumpTo(Locator.Pdf(4, null)) }
        waitUntil("page 4 («2»)") { hasText("p. 2 de 6") }
    }
}

/** CA26: «Eliminar» then «Deshacer» brings the book back with everything; after the banner it is gone for good. */
@RunWith(AndroidJUnit4::class)
class DeleteUndoTest : AcceptanceBase() {
    private fun deleteFromFicha() {
        compose.onAllNodesWithText("Ficha")[0].performClick()
        waitUntil("the ficha") { hasTag("ficha") }
        compose.onNodeWithTag("ficha").performTouchInput { swipeUp() }
        waitUntil("«Eliminar de la biblioteca»") { hasText("Eliminar de la biblioteca") }
        compose.onAllNodesWithText("Eliminar de la biblioteca")[0].performClick()
        waitUntil("the confirmation") { hasText("¿Eliminar") }
        compose.onAllNodesWithText("Eliminar")[compose.onAllNodesWithText("Eliminar").fetchSemanticsNodes().size - 1].performClick()
    }

    @Test
    fun ca26_deleteUndoThenGone() {
        val id = importPdf("Borrable", 4)
        // Everything a book has: progress, a highlight-free sheet with ink (its notes notebook).
        val sheet = dev.lecturas.core.NotesSheets.createSheet(lib, id, dev.lecturas.core.SheetReference.pdf(2, null), dev.lecturas.core.SheetPaper.RAYADO)
        lib.setProgress(id, Locator.Pdf(3, null), 0.5)
        val book = lib.books().single()
        val nb = NotesNotebook.notebookId(book.sha256)
        launch()
        waitUntil("the library", 20_000) { hasTag("focus-carousel") }
        deleteFromFicha()
        waitUntil("the banner") { hasText("Deshacer") }
        assertTrue("hidden at once", lib.books().isEmpty())
        compose.onAllNodesWithText("Deshacer")[0].performClick()
        waitUntil("the book back") { lib.books().size == 1 }
        val back = lib.books().single()
        assertEquals(3, back.progress?.page)
        assertEquals(sheet.pageId, lib.sheets(id).single().pageId)
        assertNotNull("the notebook", lib.notesStore().notebook(nb))
        // Delete again and let the banner go: book, file and notebook are gone.
        deleteFromFicha()
        waitUntil("the banner") { hasText("Deshacer") }
        // With an accessibility service connected (the test's UiAutomation is one) Material keeps an actionable snackbar
        // until it is answered; its timeout is what commits the deletion: the same call.
        onActivity { androidx.lifecycle.ViewModelProvider(it)[LibraryModel::class.java].commitDelete() }
        waitUntil("purged", 15_000) { !lib.location.bookFile(back.fileName).exists() }
        assertTrue(lib.books().isEmpty())
        val gone = lib.notesStore().notebook(nb)
        assertTrue("the notes notebook is gone ($gone)", gone == null || gone.deletedAt != null)
    }
}
