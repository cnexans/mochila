package dev.libreta.core

import dev.libreta.core.conformance.Conformance
import dev.libreta.core.conformance.ManualClock
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import java.awt.image.BufferedImage
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.file.Files
import javax.imageio.ImageIO

/** Behavior of the Kotlin core outside the shared corpus (platform glue: images, PDF import, files on disk). */
class CoreTest {
    private lateinit var home: File
    private lateinit var store: LibretaStore
    private val clock = ManualClock()
    private val root: File get() = Conformance.root

    @Before
    fun setUp() {
        JvmImageCodec.install()
        home = Files.createTempDirectory("libreta-core-test").toFile()
        store = LibretaStore(home, clock.clock)
    }

    @After
    fun tearDown() {
        store.close()
        home.deleteRecursively()
    }

    private fun expectInvalid(message: String, body: () -> Unit) {
        try {
            body()
            fail("expected: $message")
        } catch (e: LibretaException) {
            assertEquals(LibretaErrorCode.INVALID, e.code)
            assertEquals(message, e.message)
        }
    }

    private fun image(w: Int, h: Int, format: String, alpha: Boolean = false): ByteArray {
        val img = BufferedImage(w, h, if (alpha) BufferedImage.TYPE_INT_ARGB else BufferedImage.TYPE_INT_RGB)
        for (y in 0 until h) for (x in 0 until w) img.setRGB(x, y, if (alpha) (0x80 shl 24) or (x * 7 and 0xFF) else (x * 31) and 0xFFFFFF)
        val out = ByteArrayOutputStream()
        assertTrue(ImageIO.write(img, format, out))
        return out.toByteArray()
    }

    @Test
    fun libraryLocationNeverGuesses() {
        try {
            LibraryLocation.resolve(null, emptyMap())
            fail("resolved without LIBRETA_HOME")
        } catch (e: LibretaException) {
            assertEquals(LibretaErrorCode.IO, e.code)
        }
        assertEquals(File("/tmp/x").absoluteFile, LibraryLocation.resolve(null, mapOf("LIBRETA_HOME" to "/tmp/x")).root)
        assertEquals(File(home, "libreta.sqlite"), store.location.databaseFile)
    }

    @Test
    fun pngAndJpegWithinLimitsAreStoredAsIs() {
        val png = File(root, "assets/pixel.png").readBytes()
        val a = store.importImage(png)
        assertEquals("image/png", a.mime)
        assertEquals(4, a.width)
        assertEquals(3, a.height)
        assertEquals(AssetInspector.sha256(png), a.id)
        assertTrue(store.assetData(a.id).contentEquals(png))
        val jpeg = image(40, 30, "jpeg")
        assertEquals(AssetInspector.sha256(jpeg), store.importImage(jpeg).id)
    }

    @Test
    fun otherFormatsAndLargeImagesAreReencoded() {
        val bmp = store.importImage(image(20, 10, "bmp"))
        assertEquals("image/jpeg", bmp.mime)
        assertEquals(20, bmp.width)
        val big = store.importImage(image(5000, 20, "png", alpha = true))
        assertEquals("image/png", big.mime)
        assertEquals(4096, big.width)
        assertEquals(16, big.height)
        assertEquals(ImageInfo(4096, 16, 1, true).width, AssetInspector.imageInfo(store.assetData(big.id))?.width)
    }

    @Test
    fun nonImagesAreRejected() {
        expectInvalid("El archivo no es una imagen compatible") { store.importImage("hola".toByteArray()) }
        expectInvalid("El archivo no es una imagen compatible") { store.importImage(File(root, "assets/two-pages.pdf").readBytes()) }
    }

    @Test
    fun pdfImportCreatesOnePagePerPdfPageAndIndexesItsText() {
        val r = store.importPdf(File(root, "pdf/files/latin.pdf").readBytes(), "latin.pdf")
        assertEquals("Apuntes de física", r.notebook.title)
        assertEquals(2, r.pages.size)
        assertEquals(2, r.asset.pageCount)
        r.pages.forEachIndexed { i, p ->
            assertEquals(PageBackground.Pdf(r.asset.id, i), p.background)
            assertEquals(595.28, p.paper.width, 0.0)
            assertEquals(841.89, p.paper.height, 0.0)
        }
        val hits = store.search("Mecánica")
        assertEquals(SearchHit.Kind.PDF, hits.single().kind)
        assertEquals(1, hits.single().pageNumber)
    }

    /** Swift `PDFTests.test_import_indexesTextInsideFormXObjects` (review round 6: OCR text inside Form XObjects). */
    @Test
    fun pdfImportIndexesTextInsideFormXObjects() {
        val r = store.importPdf(File(root, "pdf/files/forms-ocr.pdf").readBytes(), "libro.pdf")
        for (word in listOf("Cauchy-Riemann", "analítica", "flujo", "ecuaciones de")) {
            val hits = store.search(word)
            assertEquals(word, listOf(r.pages[0].id), hits.map { it.pageId })
            assertTrue(word, !hits.first().text.contains('\n'))
        }
    }

    @Test
    fun pdfCoverComesFromTheThumbnailRenderer() {
        val calls = ArrayList<Int>()
        PdfImporter.thumbnailRenderer = PdfThumbnailRenderer { _, index, max ->
            calls += index
            assertEquals(PdfImporter.THUMBNAIL_MAX_PIXELS, max)
            image(8, 10, "jpeg")
        }
        try {
            val n = store.importPdf(File(root, "pdf/files/latin.pdf").readBytes(), "latin.pdf").notebook
            assertEquals(listOf(0), calls)
            assertEquals(CoverDesign.PHOTO, n.cover.design)
            assertEquals("#3A3A3C", n.cover.color)
            assertFalse(n.cover.showTitle)
            assertEquals("image/jpeg", store.asset(n.cover.imageAssetId!!)?.mime)
            // A first page over the render budget is not drawn: default cover.
            val heavy = pdf("0 0 m ".repeat(50_001))
            assertEquals(CoverSpec.default, store.importPdf(heavy, "pesado.pdf").notebook.cover)
            assertEquals(listOf(0), calls)
        } finally {
            PdfImporter.thumbnailRenderer = null
        }
    }

    @Test
    fun pdfErrorsAreSpanish() {
        expectInvalid("El PDF está protegido con contraseña") {
            store.importPdf(File(root, "pdf/files/encrypted.pdf").readBytes(), "encrypted.pdf")
        }
        expectInvalid("El archivo no es un PDF que se pueda abrir") {
            store.importPdf(File(root, "pdf/files/not-a-pdf.pdf").readBytes(), "x.pdf")
        }
        assertTrue(store.notebooks().isEmpty())
    }

    @Test
    fun pdfPagesAppendToANotebook() {
        val n = store.createNotebook("Mezcla")
        val pages = store.insertPdfPages(File(root, "assets/two-pages.pdf").readBytes(), n.id, PagePosition.End)
        assertEquals(2, pages.size)
        assertEquals(3, store.pageCount(n.id))
        assertEquals(300.0, pages[0].paper.width, 0.0)
    }

    /** A one-page PDF: `content` as the page stream, `forms` as Form XObjects `/F0`, `/F1`… (bodies may `Do` each other). */
    private fun pdf(content: String, vararg forms: String): ByteArray {
        val objects = ArrayList<String>()
        val formIds = forms.indices.map { 5 + it }
        val xobjects = formIds.mapIndexed { i, id -> "/F$i $id 0 R" }.joinToString(" ")
        val resources = "<< /XObject << $xobjects >> >>"
        objects += "<< /Type /Catalog /Pages 2 0 R >>"
        objects += "<< /Type /Pages /Kids [3 0 R] /Count 1 >>"
        objects += "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Resources $resources /Contents 4 0 R >>"
        objects += "<< /Length ${content.length} >>\nstream\n$content\nendstream"
        for (f in forms) objects += "<< /Type /XObject /Subtype /Form /BBox [0 0 10 10] /Resources $resources /Length ${f.length} >>\nstream\n$f\nendstream"
        val sb = StringBuilder("%PDF-1.4\n")
        val offsets = ArrayList<Int>()
        objects.forEachIndexed { i, o ->
            offsets += sb.length
            sb.append("${i + 1} 0 obj\n").append(o).append("\nendobj\n")
        }
        val xref = sb.length
        sb.append("xref\n0 ${objects.size + 1}\n0000000000 65535 f \n")
        for (o in offsets) sb.append("%010d 00000 n \n".format(o))
        sb.append("trailer\n<< /Size ${objects.size + 1} /Root 1 0 R >>\nstartxref\n$xref\n%%EOF\n")
        return sb.toString().toByteArray(Charsets.ISO_8859_1)
    }

    @Test
    fun renderBudgetCountsOperatorsAndForms() {
        assertTrue(PdfRenderBudget.canRender(pdf("0 0 m 10 10 l S"), 0))
        assertFalse(PdfRenderBudget.canRender(pdf("0 0 m 10 10 l S"), 1))
        assertFalse(PdfRenderBudget.canRender("hola".toByteArray(), 0))
        assertTrue(PdfRenderBudget.canRender(pdf("0 0 m ".repeat(50_000)), 0))
        assertFalse(PdfRenderBudget.canRender(pdf("0 0 m ".repeat(50_001)), 0))
        // Operands, colors and text state are free; inline images are skipped.
        assertTrue(PdfRenderBudget.canRender(pdf("1 0 0 rg q Q BT /F1 12 Tf ET ".repeat(20_000) + "BI /W 1 /H 1 ID x EI"), 0))
        // A form is counted each time it is drawn (1 for Do + its operators).
        val form = "0 0 m ".repeat(30_000)
        assertTrue(PdfRenderBudget.canRender(pdf("/F0 Do", form), 0))
        assertFalse(PdfRenderBudget.canRender(pdf("/F0 Do /F0 Do", form), 0))
        // A form drawing itself never ends: not rendered.
        assertFalse(PdfRenderBudget.canRender(pdf("/F0 Do", "/F0 Do"), 0))
        assertFalse(PdfRenderBudget.canRender(pdf("/F0 Do", "/F1 Do", "/F0 Do"), 0))
        assertTrue(PdfRenderBudget.canRender(File(root, "pdf/files/latin.pdf").readBytes(), 1))
    }

    @Test
    fun eraseIsOneUndoableOperation() {
        val n = store.createNotebook("Borrar")
        val page = store.pages(n.id)[0]
        val log = OperationLog(store, n.id, "s")
        val stroke = ElementContent.stroke(
            StrokeStyle(InkTool.BALLPOINT, "#1C1C1EFF", 2.0),
            (0..20).map { StrokePoint(100.0 + it * 10, 100.0, 0.5, time = it * 8.0) },
        )
        val added = log.addElements(listOf(stroke), page.id)
        val result = Eraser.erase(listOf(Point(200.0, 90.0), Point(200.0, 110.0)), 4.0, EraserMode.PRECISE, added)
        assertEquals(1, result.splits.size)
        assertNotNull(Eraser.apply(result, log, page.id))
        assertEquals(2, store.elements(page.id).size)
        log.undo()
        assertEquals(listOf(added[0].id), store.elements(page.id).map { it.id })
        log.redo()
        assertEquals(2, store.elements(page.id).size)
    }

    @Test
    fun garbageCollectionRemovesUnreferencedAssetFiles() {
        val n = store.createNotebook("Imágenes")
        val page = store.pages(n.id)[0]
        val kept = store.importImage(File(root, "assets/pixel.png"))
        val dropped = store.importImage(image(8, 8, "png"))
        store.addElements(listOf(ElementContent.Image(ImageData(Rect(0.0, 0.0, 10.0, 10.0), assetId = kept.id))), page.id)
        assertEquals(1, store.collectGarbage())
        assertTrue(store.assetFile(kept.id).isFile)
        assertFalse(store.assetFile(dropped.id).exists())
        assertNull(store.asset(dropped.id))
    }

    /** Swift `Character`s are extended grapheme clusters: needs a JDK 20+ runtime (or Android's ICU). */
    @Test
    fun graphemesAreExtendedClusters() {
        assertEquals(
            listOf("a", "👨‍👩‍👧", "🇪🇸", "e\u0301", "\r\n", "b"),
            Unicode.graphemes("a👨‍👩‍👧🇪🇸e\u0301\r\nb"),
        )
    }

    @Test
    fun coverTitleColorIsReadableOnLightCovers() {
        val light = CoverRenderer.titleColor(CoverSpec(CoverDesign.CLASSIC_PINK, "#D99AA5"))
        assertTrue(2126 * light.r + 7152 * light.g + 722 * light.b <= 1_000_000)
        assertEquals(RGBAColor.parse("#2A2A2A"), CoverRenderer.titleColor(CoverSpec(CoverDesign.DOTS, "#B4533C")))
    }

    @Test
    fun mathRefreshNeedsAnEngine() {
        val text = TextData(Rect(0.0, 0.0, 100.0, 40.0), "Sea \$x^2\$")
        MathTypesetter.shared = null
        assertEquals(text, MathTypesetter.refreshIfNeeded(text))
        val t = MathTypesetter { tex, _ -> if (tex == "x^2") "{\"error\":\"boom\"}" else "" }
        try {
            t.typeset("x^2", false)
            fail("no error")
        } catch (e: MathError) {
            assertEquals("boom", e.message)
        }
        try {
            t.typeset("y", false)
            fail("no error")
        } catch (e: MathError) {
            assertEquals("MathJax no respondió", e.message)
        }
    }

    /** Review round 4 (mirrors InkEditTests.test_pencilGrainSurvivesCopies): copies with new ids keep the pencil grain. */
    @Test
    fun pencilGrainSurvivesCopies() {
        val style = StrokeStyle(InkTool.PENCIL, "#555555FF", 1.6)
        val pts = (0..10).map { StrokePoint(it * 10.0, 0.0, 0.2 + 0.06 * it, 10.0, 30.0, it * 10.0) }
        val content = ElementContent.stroke(style, pts)
        val original = Element("lapiz", "p", "a0", content, content.bounds(), 0, 0)
        val seed = InkGeometry.seed("lapiz")
        fun grain(c: ElementContent) = (c as? ElementContent.Stroke)?.style?.grain
        val erased = Eraser.erase(listOf(Point(50.0, -10.0), Point(50.0, 10.0)), 3.0, EraserMode.PRECISE, listOf(original))
        assertEquals(listOf(seed, seed), erased.pieces.map(::grain))
        assertEquals(listOf(seed), Lasso.duplicate(listOf(original), 10.0, 0.0).map(::grain))
        assertEquals(listOf(seed), Lasso.contentsFromPasteboard(Lasso.pasteboardData(listOf(original))).map(::grain))
        assertEquals(-1L, StrokeStyle.fromJson(style.copy(grain = -1L).json).grain)

        val n = store.createNotebook("Lápiz")
        val page = store.pages(n.id).first()
        val stored = store.addElements(listOf(content), page.id).first()
        val copy = store.duplicatePage(page.id)
        val copied = store.elements(copy.id).first()
        assertTrue(copied.id != stored.id)
        assertEquals(InkGeometry.seed(stored.id), InkGeometry.grainSeed(copied))
        val imported = store.importNotebook(store.exportNotebook(n.id))
        val importedPage = store.pages(imported.notebook.id).first()
        assertEquals(InkGeometry.seed(stored.id), InkGeometry.grainSeed(store.elements(importedPage.id).first()))
    }
}
