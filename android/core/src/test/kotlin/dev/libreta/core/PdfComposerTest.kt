package dev.libreta.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.File

/**
 * [PdfComposer] (Android PDF export of PDF backgrounds as vectors): pages of other PDFs become Form XObjects, placed
 * with their crop box and rotation, resources copied once, the source text kept as text.
 */
class PdfComposerTest {
    /** A tiny PDF: one object per string ("<<…>>" or "<<…>>stream…"), page objects listed in `pages`. */
    private fun pdf(objects: List<String>): ByteArray {
        val out = ByteArrayOutputStream()
        out.write("%PDF-1.4\n".toByteArray())
        val offsets = ArrayList<Int>()
        objects.forEachIndexed { i, body ->
            offsets += out.size()
            out.write("${i + 1} 0 obj\n$body\nendobj\n".toByteArray(Charsets.ISO_8859_1))
        }
        val xref = out.size()
        out.write("xref\n0 ${objects.size + 1}\n0000000000 65535 f \n".toByteArray())
        for (o in offsets) out.write(String.format("%010d 00000 n \n", o).toByteArray())
        out.write("trailer\n<< /Size ${objects.size + 1} /Root 1 0 R >>\nstartxref\n$xref\n%%EOF\n".toByteArray())
        return out.toByteArray()
    }

    private fun stream(content: String, extra: String = "") =
        "<< /Length ${content.toByteArray(Charsets.ISO_8859_1).size} $extra >>\nstream\n$content\nendstream"

    /** A text page (Helvetica), 400 × 300 media box, crop box 10 20 390 280, rotated by `rotate`. */
    private fun source(text: String, rotate: Int) = pdf(listOf(
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Kids [3 0 R] /Count 1 /Resources << /Font << /F1 5 0 R >> >> >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 300] /CropBox [10 20 390 280] /Rotate $rotate /Contents 4 0 R >>",
        stream("BT /F1 18 Tf 40 200 Td ($text) Tj ET"),
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
    ))

    /** An "ink" page of 595 × 842 with a red line (the platform's drawing of the annotations). */
    private fun overlay() = pdf(listOf(
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 4 0 R >>",
        stream("1 0 0 RG 4 w 50 50 m 500 700 l S"),
    ))

    private fun compose(sources: List<ByteArray>, pages: List<PdfComposer.OutputPage>, title: String? = null): ByteArray =
        ByteArrayOutputStream().also { PdfComposer.compose(sources, pages, it, title) }.toByteArray()

    private fun form(file: PdfFile, page: Int, name: String): PdfObj.Stream {
        val res = file.doc.dict(file.pages[page]["Resources"])!!
        val xobjects = file.doc.dict(res["XObject"])!!
        return file.doc.resolve(xobjects[name]) as PdfObj.Stream
    }

    @Test
    fun pagesKeepTheirSizeAndSourceTextStaysText() {
        val out = compose(
            listOf(source("Hola PDF", 0), overlay()),
            listOf(PdfComposer.OutputPage(380.0, 260.0, listOf(PdfComposer.Layer(0, 0), PdfComposer.Layer(1, 0)))),
            title = "Mi libreta",
        )
        val info = PdfImporter.inspect(out)
        assertEquals(1, info.pageCount)
        assertEquals(Size(380.0, 260.0), info.pageSizes[0])
        assertEquals("Mi libreta", info.title)
        val file = PdfImporter.open(out)
        val bg = form(file, 0, "L0")
        assertEquals("Form", (bg.dict["Subtype"] as PdfObj.Name).name)
        val content = String(file.doc.streamBytes(bg)!!, Charsets.ISO_8859_1)
        assertTrue("the source's text operators are kept: $content", content.contains("(Hola PDF) Tj"))
        // The font came along (resources copied, renumbered).
        val font = file.doc.dict(file.doc.dict(file.doc.dict(bg.dict["Resources"])!!["Font"])!!["F1"])!!
        assertEquals("Helvetica", (font["BaseFont"] as PdfObj.Name).name)
        // The crop box clips the form; the page maps it onto the whole output page.
        val bbox = (bg.dict["BBox"] as PdfObj.Arr).items.map { (it as PdfObj.Num).value }
        assertEquals(listOf(10.0, 20.0, 390.0, 280.0), bbox)
        val pageContent = String(file.doc.streamBytes(file.doc.resolve(file.pages[0]["Contents"]) as PdfObj.Stream)!!, Charsets.ISO_8859_1)
        assertTrue(pageContent, pageContent.contains("q 1 0 0 1 -10 -20 cm /L0 Do Q"))
        assertTrue(pageContent, pageContent.indexOf("/L0 Do") < pageContent.indexOf("/L1 Do"))
        // The overlay is scaled from 595 × 842 to the page.
        val ink = String(file.doc.streamBytes(form(file, 0, "L1"))!!, Charsets.ISO_8859_1)
        assertTrue(ink.contains("500 700 l"))
    }

    @Test
    fun rotatedPagesArePlacedAsDisplayed() {
        val out = compose(
            listOf(source("Girada", 90)),
            // Displayed size of a 380 × 260 crop box rotated by 90°: 260 × 380.
            listOf(PdfComposer.OutputPage(260.0, 380.0, listOf(PdfComposer.Layer(0, 0)))),
        )
        val file = PdfImporter.open(out)
        val pageContent = String(file.doc.streamBytes(file.doc.resolve(file.pages[0]["Contents"]) as PdfObj.Stream)!!, Charsets.ISO_8859_1)
        // x' = y − 20, y' = 380 − (x − 10): the crop box's top edge becomes the right edge.
        assertTrue(pageContent, pageContent.contains("q 0 -1 1 0 -20 390 cm /L0 Do Q"))
        for ((r, size) in listOf(180 to Size(380.0, 260.0), 270 to Size(260.0, 380.0))) {
            val o = compose(listOf(source("R$r", r)), listOf(PdfComposer.OutputPage(size.width, size.height, listOf(PdfComposer.Layer(0, 0)))))
            assertEquals(size, PdfImporter.inspect(o).pageSizes[0])
        }
    }

    @Test
    fun sharedResourcesAreCopiedOnce_cyclesTerminate() {
        // Two pages sharing a font whose descriptor points back at the font (a cycle).
        val src = pdf(listOf(
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 /Resources << /Font << /F1 7 0 R >> >> /MediaBox [0 0 200 200] >>",
            "<< /Type /Page /Parent 2 0 R /Contents 5 0 R >>",
            "<< /Type /Page /Parent 2 0 R /Contents 6 0 R >>",
            stream("BT /F1 12 Tf 10 10 Td (uno) Tj ET"),
            stream("BT /F1 12 Tf 10 10 Td (dos) Tj ET"),
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Self 7 0 R /Page 3 0 R >>",
        ))
        val pages = (0..1).map { PdfComposer.OutputPage(200.0, 200.0, listOf(PdfComposer.Layer(0, it))) } +
            PdfComposer.OutputPage(200.0, 200.0, listOf(PdfComposer.Layer(0, 0)))
        val out = compose(listOf(src), pages)
        val text = String(out, Charsets.ISO_8859_1)
        assertEquals("one font object", 1, Regex("/BaseFont /Helvetica").findAll(text).count())
        assertEquals("a page reused as a layer twice is one form", 2, Regex("/Subtype /Form").findAll(text).count())
        val file = PdfImporter.open(out)
        assertEquals(3, file.pageCount)
        assertNotNull(PdfImporter.inspect(out))
    }

    @Test
    fun popplerSeesTheText() {
        val tool = listOf("/opt/homebrew/bin/pdftotext", "/usr/local/bin/pdftotext", "/usr/bin/pdftotext").firstOrNull { File(it).canExecute() }
        assumeTrue("pdftotext not installed", tool != null)
        val out = compose(
            listOf(source("Texto seleccionable", 90), overlay()),
            listOf(PdfComposer.OutputPage(260.0, 380.0, listOf(PdfComposer.Layer(0, 0), PdfComposer.Layer(1, 0)))),
        )
        val dir = kotlin.io.path.createTempDirectory("composer").toFile()
        try {
            val f = File(dir, "out.pdf").apply { writeBytes(out) }
            val p = ProcessBuilder(tool, f.path, "-").redirectErrorStream(true).start()
            val text = p.inputStream.readBytes().toString(Charsets.UTF_8)
            assertEquals(0, p.waitFor())
            assertTrue("pdftotext: $text", text.contains("Texto seleccionable"))
        } finally {
            dir.deleteRecursively()
        }
    }
}
