package dev.lienzo.core

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.BeforeClass
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.nio.file.Files

/**
 * Deeply nested PDF objects (review round 1 of link previews on Android) beyond the corpus (`conformance/http/deep`,
 * s17): the reader used to throw "PDF nesting too deep" past 64 levels, out of `PreviewImaging.pdf` and
 * `LinkPreviewer.preview`, failing every preview of the paste or share batch. Objects now nest up to 512 levels as in
 * CoreGraphics; past that an object is unreadable (file syntax) or skipped (content streams), and nothing throws.
 */
class PdfNestingTest {
    companion object {
        @BeforeClass
        @JvmStatic
        fun backend() = JvmPreviewImaging.installIfNeeded()
    }

    /** One Letter page showing `line`; `pages`, `info` and `contentPrefix` are spliced into those objects. */
    private fun pdf(pages: String = "", info: String = "", contentPrefix: String = "", title: String = "Deep", line: String = "Hello"): ByteArray {
        val content = "$contentPrefix BT /F1 20 Tf 72 720 Td ($line) Tj ET"
        val objects = listOf(
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 $pages >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>",
            "<< /Length ${content.length} >>\nstream\n$content\nendstream",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
            "<< /Title ($title) $info >>",
        )
        val out = ByteArrayOutputStream()
        fun put(s: String) = out.write(s.toByteArray(Charsets.ISO_8859_1))
        put("%PDF-1.4\n")
        val offsets = ArrayList<Int>()
        objects.forEachIndexed { i, o -> offsets.add(out.size()); put("${i + 1} 0 obj\n$o\nendobj\n") }
        val xref = out.size()
        put("xref\n0 ${objects.size + 1}\n0000000000 65535 f \n")
        for (o in offsets) put("%010d 00000 n \n".format(o))
        put("trailer\n<< /Size ${objects.size + 1} /Root 1 0 R /Info ${objects.size} 0 R >>\nstartxref\n$xref\n%%EOF\n")
        return out.toByteArray()
    }

    private fun arrays(n: Int) = "[".repeat(n) + "]".repeat(n)
    private fun dicts(n: Int) = "<< /A ".repeat(n - 1) + "<< >>" + " >>".repeat(n - 1)

    @Test
    fun findingReproReadsLikeCoreGraphics() {
        // The review's repro: /Pages holds /X with 100 nested arrays. The Swift CLI gives title "Deep" and a page image.
        val info = PreviewImaging.pdf(pdf(pages = "/X ${arrays(100)}"))
        assertNotNull(info)
        assertEquals("Deep", info!!.title)
        assertEquals("Hello", info.firstLine)
        assertNotNull(info.image)
        assertEquals(927 to 1200, info.width to info.height)
    }

    @Test
    fun nestingLimitIsCoreGraphics() {
        assertEquals("Deep", PreviewImaging.pdf(pdf(pages = "/X ${arrays(511)}"))?.title)
        assertEquals("Deep", PreviewImaging.pdf(pdf(pages = "/X ${dicts(511)}"))?.title)
        // A scalar inside the deepest container does not count as a level.
        assertEquals("Deep", PreviewImaging.pdf(pdf(pages = "/X " + "[".repeat(511) + "1" + "]".repeat(511)))?.title)
        // 513 levels: the page tree cannot be read, so neither can the PDF (CGPDFDocument has no page 1 either).
        assertNull(PreviewImaging.pdf(pdf(pages = "/X ${arrays(512)}")))
        assertNull(PreviewImaging.pdf(pdf(pages = "/X ${dicts(512)}")))
    }

    @Test
    fun extremeNestingNeverThrows() {
        val n = 200_000
        assertNull(PreviewImaging.pdf(pdf(pages = "/X ${arrays(n)}")))
        assertNull(PreviewImaging.pdf(pdf(pages = "/X ${dicts(n)}")))
        assertNull(PreviewImaging.pdf(pdf(pages = "/X " + "[".repeat(n))))
        // Only the Info dictionary is unreadable: no title, the rest of the PDF is read.
        val info = PreviewImaging.pdf(pdf(info = "/X ${arrays(n)}"))!!
        assertNull(info.title)
        assertEquals("Hello", info.firstLine)
        // A too-deep content-stream operand is skipped, strings with brackets inside it included; text after it counts.
        val content = PdfInspector.read(pdf(contentPrefix = "[".repeat(n) + "(]]) <5D> % ]\n" + "]".repeat(n) + " pop"))!!
        assertEquals("Hello", content.firstLine)
        // Never closed: the text is inside the operand, so there is no first line (as with CGPDFScanner).
        assertNull(PdfInspector.read(pdf(contentPrefix = "[".repeat(n), title = "untitled"))!!.firstLine)
        assertNull(PdfInspector.read(pdf(pages = "/X " + "<<".repeat(n))))
    }

    @Test
    fun deepPdfDoesNotFailItsBatch() {
        Files.createTempDirectory("lienzo-deep-").toFile().let { LienzoStore(it) }.use { store ->
            val board = store.write(Actor.USER) { it.createBoard("Pegado").board }.value
            val created = store.write(Actor.USER, "pegar") { w ->
                listOf(
                    w.addLink(board.id, "https://deep.test/anidado.pdf").id,
                    w.addLink(board.id, "https://deep.test/excesivo.pdf").id,
                    w.addLink(board.id, "https://ok.test/").id,
                )
            }
            val pdfType = mapOf("content-type" to "application/pdf")
            val pages = mapOf(
                "https://deep.test/anidado.pdf" to HttpResponse(200, pdfType, pdf(pages = "/X ${arrays(100)}")),
                "https://deep.test/excesivo.pdf" to HttpResponse(200, pdfType, pdf(pages = "/X ${arrays(5000)}")),
                "https://ok.test/" to HttpResponse(200, mapOf("content-type" to "text/html"), "<title>Bien</title>".toByteArray()),
            )
            val previewer = LinkPreviewer(transport = { r -> pages[r.url] ?: HttpResponse(404) })
            val outcomes = runBlocking { store.fillLinkPreviews(created.value, Actor.USER, continuing = created.batch!!.id, previewer = previewer) }
            assertEquals(listOf("Deep", "Excesivo · deep.test", "Bien"), outcomes.map { it.item?.content?.title })
            assertNotNull(outcomes[0].item?.content?.imageAssetId)
            assertTrue(outcomes.all { it.batch?.id == created.batch!!.id })
        }
    }

    @Test
    fun previewThatThrowsFallsBackWithoutFailingTheBatch() {
        Files.createTempDirectory("lienzo-deep-").toFile().let { LienzoStore(it) }.use { store ->
            val board = store.write(Actor.USER) { it.createBoard("Pegado").board }.value
            val created = store.write(Actor.USER, "pegar") { w ->
                listOf(w.addLink(board.id, "https://roto.test/informe-final").id, w.addLink(board.id, "https://ok.test/").id)
            }
            // A platform error escaping a step (a decoder out of memory): the steps only catch Exception.
            val previewer = LinkPreviewer(transport = { r ->
                if (r.url.startsWith("https://roto.test/")) throw OutOfMemoryError("simulado")
                HttpResponse(200, mapOf("content-type" to "text/html"), "<title>Bien</title>".toByteArray())
            })
            val broken = previewer.previewBlocking("https://roto.test/informe-final")!!
            assertEquals(LinkPreviewSource.DERIVED, broken.source)
            assertEquals("Informe final · roto.test", broken.title)
            val outcomes = runBlocking { store.fillLinkPreviews(created.value, Actor.USER, continuing = created.batch!!.id, previewer = previewer) }
            assertEquals(listOf("Informe final · roto.test", "Bien"), outcomes.map { it.item?.content?.title })
            assertEquals(listOf("roto.test", "ok.test"), outcomes.map { it.item?.content?.siteName })
        }
    }
}
