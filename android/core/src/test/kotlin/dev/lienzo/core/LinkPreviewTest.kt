package dev.lienzo.core

import kotlinx.coroutines.runBlocking
import org.apache.pdfbox.pdmodel.PDDocument
import org.apache.pdfbox.pdmodel.PDPage
import org.apache.pdfbox.pdmodel.PDPageContentStream
import org.apache.pdfbox.pdmodel.common.PDRectangle
import org.apache.pdfbox.pdmodel.encryption.AccessPermission
import org.apache.pdfbox.pdmodel.encryption.StandardProtectionPolicy
import org.apache.pdfbox.pdmodel.font.PDType1Font
import org.apache.pdfbox.pdmodel.font.Standard14Fonts
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.BeforeClass
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.nio.file.Files

/**
 * Kotlin-side checks of link previews beyond the corpus (conformance/http + s15): the outcomes the corpus does not
 * reach (`deleted`, `url_changed`, batch fills), and PDFs the corpus has no fixture for (encrypted with an empty user
 * password, rotated / cropped pages, a damaged cross-reference table).
 */
class LinkPreviewTest {
    companion object {
        @BeforeClass
        @JvmStatic
        fun backend() = JvmPreviewImaging.installIfNeeded()
    }

    private fun html(title: String) = HttpResponse(200, mapOf("content-type" to "text/html; charset=utf-8"),
        "<html><head><title>$title</title></head></html>".toByteArray(), false)

    /** Pages by URL; anything else is a 404. */
    private fun previewer(pages: Map<String, HttpResponse>, log: MutableList<String> = ArrayList()) = LinkPreviewer(
        transport = { r -> synchronized(log) { log.add(r.url) }; pages[r.url] ?: HttpResponse(404, emptyMap(), ByteArray(0), false) },
    )

    private fun store() = LienzoStore(Files.createTempDirectory("lienzo-preview-").toFile())

    @Test
    fun fillSkipsDeletedAndRetargetedCards() {
        store().use { store ->
            val board = store.write(Actor.USER) { it.createBoard("Enlaces").board }.value
            val a = store.write(Actor.USER) { it.addLink(board.id, "https://a.test/uno") }.value
            val b = store.write(Actor.USER) { it.addLink(board.id, "https://b.test/dos") }.value
            val p = previewer(mapOf("https://a.test/uno" to html("Uno"), "https://b.test/dos" to html("Dos")))
            val pa = p.previewBlocking("https://a.test/uno")!!
            val pb = p.previewBlocking("https://b.test/dos")!!
            store.write(Actor.USER) { it.delete(listOf(a.id)) }
            store.write(Actor.USER) { it.editItem(b.id, ItemPatch(url = "https://b.test/otra")) }
            assertEquals("deleted", store.writeLinkPreview(a.id, pa, Actor.USER).skipped)
            val moved = store.writeLinkPreview(b.id, pb, Actor.USER)
            assertEquals("url_changed", moved.skipped)
            assertEquals(0, moved.changeCount)
            assertNull(moved.batch)
        }
    }

    @Test
    fun fillManyWritesOneBatch() {
        store().use { store ->
            val board = store.write(Actor.USER) { it.createBoard("Enlaces").board }.value
            val created = store.write(Actor.USER, "pegar") { w ->
                listOf(
                    w.addLink(board.id, "https://a.test/uno").id,
                    w.addNote(board.id, "nota").id,
                    w.addLink(board.id, "https://b.test/dos").id,
                )
            }
            val log = ArrayList<String>()
            val p = previewer(mapOf("https://a.test/uno" to html("Uno"), "https://b.test/dos" to html("Dos")), log)
            val outcomes = runBlocking { store.fillLinkPreviews(created.value, Actor.USER, continuing = created.batch!!.id, previewer = p) }
            assertEquals(listOf(null, "not_a_link", null), outcomes.map { it.skipped })
            assertEquals(listOf("Uno", null, "Dos"), outcomes.map { it.item?.content?.title })
            assertTrue(outcomes.all { it.batch == null || it.batch?.id == created.batch!!.id })
            // One undo removes cards and previews together.
            store.write(Actor.USER) { it.undoBatch(created.batch!!.id) }
            assertNull(store.item(created.value[0]))
            assertTrue("https://a.test/uno" in log && "https://b.test/dos" in log)
        }
    }

    @Test
    fun disabledPreviewerWritesNothing() {
        store().use { store ->
            val board = store.write(Actor.USER) { it.createBoard("Enlaces").board }.value
            val a = store.write(Actor.USER) { it.addLink(board.id, "https://a.test/uno") }.value
            val p = LinkPreviewer(isEnabled = false, transport = { error("no requests when disabled") })
            val outcome = runBlocking { store.fillLinkPreview(a.id, Actor.USER, previewer = p) }
            assertEquals("disabled", outcome.skipped)
            assertNull(outcome.preview)
        }
    }

    private fun pdf(
        title: String?,
        media: PDRectangle = PDRectangle.LETTER,
        crop: PDRectangle? = null,
        rotation: Int = 0,
        protect: ((PDDocument) -> Unit)? = null,
    ): ByteArray = PDDocument().use { doc ->
        val page = PDPage(media)
        crop?.let { page.cropBox = it }
        page.rotation = rotation
        doc.addPage(page)
        PDPageContentStream(doc, page).use { cs ->
            cs.beginText()
            cs.setFont(PDType1Font(Standard14Fonts.FontName.HELVETICA), 18f)
            cs.newLineAtOffset(72f, media.height - 100f)
            cs.showText("Primera línea útil")
            cs.newLineAtOffset(0f, -24f)
            cs.showText("Segunda")
            cs.endText()
        }
        title?.let { doc.documentInformation.title = it }
        protect?.invoke(doc)
        ByteArrayOutputStream().also { doc.save(it) }.toByteArray()
    }

    @Test
    fun pdfTitleFirstLineAndRotatedCropBox() {
        val plain = PreviewImaging.pdf(pdf("Informe  anual\n2025"))!!
        assertEquals("Informe anual 2025", plain.title)
        assertEquals("Primera línea útil", plain.firstLine)
        assertEquals(927 to 1200, plain.width to plain.height)
        assertNotNull(plain.image)
        assertEquals("image/jpeg", AssetInspector.mimeType(plain.image!!))
        assertEquals(927 to 1200, AssetInspector.imageSize(plain.image!!))

        // Crop box 400×200 on a letter page, rotated 90°: the image is 600×1200.
        val rotated = PreviewImaging.pdf(pdf(null, crop = PDRectangle(50f, 50f, 400f, 200f), rotation = 90))!!
        assertNull(rotated.title)
        assertEquals(600 to 1200, rotated.width to rotated.height)
        assertEquals(600 to 1200, AssetInspector.imageSize(rotated.image!!))
    }

    @Test
    fun encryptedPdfWithEmptyUserPassword() {
        for (bits in listOf(40, 128, 256)) {
            val data = pdf("Confidencial ñ") { doc ->
                doc.protect(StandardProtectionPolicy("propietario", "", AccessPermission()).apply { encryptionKeyLength = bits })
            }
            val info = PreviewImaging.pdf(data)
            assertNotNull("$bits-bit", info)
            assertEquals("$bits-bit", "Confidencial ñ", info!!.title)
            assertEquals("$bits-bit", "Primera línea útil", info.firstLine)
        }
        // A user password: not readable (no title, no page), as CoreGraphics without the password.
        val locked = pdf("Secreto") { doc ->
            doc.protect(StandardProtectionPolicy("propietario", "usuario", AccessPermission()).apply { encryptionKeyLength = 128 })
        }
        assertNull(PreviewImaging.pdf(locked))
    }

    @Test
    fun damagedCrossReferenceIsRebuilt() {
        val data = pdf("Recuperado")
        val text = String(data, Charsets.ISO_8859_1)
        val at = text.lastIndexOf("startxref")
        val broken = (text.substring(0, at) + "startxref\n999999\n%%EOF\n").toByteArray(Charsets.ISO_8859_1)
        assertEquals("Recuperado", PreviewImaging.pdf(broken)?.title)
        assertNull(PreviewImaging.pdf("%PDF-1.4\nbasura".toByteArray()))
        assertNull(PreviewImaging.pdf("<html>".toByteArray()))
    }
}
