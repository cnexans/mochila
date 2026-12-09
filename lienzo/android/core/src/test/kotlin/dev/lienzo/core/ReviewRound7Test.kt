package dev.lienzo.core

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.BeforeClass
import org.junit.Test
import java.io.File
import java.nio.file.Files

/**
 * Review round 7 (Kotlin core): image bombs, CMap entry counts, render work, Adobe one-byte CMaps, mixed DNS answers,
 * re-pointed video cards, typed titles on refresh, removed YouTube videos and summaries that repeat the title. Mirrors
 * Swift `ReviewRound7CoreTests`; the shared behavior is pinned by `conformance/scenarios/s19_review_round7.json`.
 */
class ReviewRound7Test {
    companion object {
        @BeforeClass
        @JvmStatic
        fun backend() = JvmPreviewImaging.installIfNeeded()

        private val round7: File = generateSequence(File("").absoluteFile) { it.parentFile }
            .map { File(it, "conformance/http/round7") }.first { it.isDirectory }
    }

    private fun fixture(name: String) = File(round7, name).readBytes()
    private fun store() = LienzoStore(Files.createTempDirectory("lienzo-round7-").toFile())

    private fun timed(block: () -> Unit): Double {
        val start = System.nanoTime()
        block()
        return (System.nanoTime() - start) / 1e9
    }

    // Image bombs (high)

    @Test
    fun imageBombIsNeverDecoded() {
        val bomb = fixture("bomba.png")
        assertEquals(12000 to 12000, AssetInspector.imageSize(bomb))
        assertFalse(PreviewImaging.fitsDecodeBudget(12000, 12000))
        assertTrue(PreviewImaging.fitsDecodeBudget(8192, 8192))
        assertFalse(PreviewImaging.fitsDecodeBudget(8193, 8192))
        assertFalse(PreviewImaging.fitsDecodeBudget(Int.MAX_VALUE, 2))
        val elapsed = timed {
            assertNull(PreviewImaging.downscale(bomb))
            assertNull(LinkPreviewer.previewImage(bomb, "https://r7.test/bomba.png"))
        }
        assertTrue("took $elapsed s", elapsed < 1)
        store().use { store ->
            try {
                store.importAsset(bomb, "bomba.png", requireImage = true)
                fail("an image past MAX_IMAGE_PIXELS must be refused")
            } catch (e: LienzoException) {
                assertEquals(LienzoErrorCode.INVALID, e.code)
                assertEquals("bomba.png is too large: 12000×12000 pixels (at most 134 megapixels)", e.message)
            }
            assertTrue(store.assets().isEmpty())
        }
    }

    // PDFs: CMap entries, render work, Adobe one-byte CMaps (high / medium)

    @Test
    fun pdfBudgetsAndOneByteCMaps() {
        for ((name, line, rendered) in listOf(
            Triple("cmap-rangos.pdf", "Hola mundo", false), Triple("adobe.pdf", "CLIMATE CHANGE 2023", true),
            Triple("trazos.pdf", "Hola trazos", false), Triple("formulario-trazos.pdf", "Formulario de trazos", false),
            Triple("dibujo.pdf", "Un dibujo", true),
        )) {
            var info: PreviewImaging.PdfInfo? = null
            val elapsed = timed { info = PreviewImaging.pdf(fixture(name)) }
            assertNotNull(name, info)
            assertEquals(name, line, info!!.firstLine)
            assertEquals(name, rendered, info!!.renderable)
            assertEquals(name, rendered, info!!.image != null)
            assertTrue("$name took $elapsed s", elapsed < 3)
        }
        val text = PreviewImaging.pdf(fixture("dibujo.pdf"), render = false)!!
        assertNull(text.image)
        assertTrue(text.renderable)
    }

    @Test
    fun detachedWorkIsAbandonedAtItsDeadline() {
        val elapsed = timed { assertNull(LinkPreviewer.detached(0.2) { Thread.sleep(2000); 1 }) }
        assertTrue("took $elapsed s", elapsed < 1.5)
        assertEquals(7, LinkPreviewer.detached(5.0) { 7 })
    }

    // Private network by DNS (medium)

    private class Hosts(private val answer: List<ByteArray>?) : HttpTransport {
        override fun send(request: HttpRequest): HttpResponse = throw HttpTransportException("offline")
        override fun resolveHost(host: String, timeout: Double): List<ByteArray>? = answer
    }

    @Test
    fun mixedDnsAnswerDoesNotUnlockThePrivateNetwork() {
        val t = FixtureTransport(round7)
        val p = LinkPreviewer(transport = t).previewBlocking("https://evil.test/articulo")
        assertEquals("Una página con trampa", p?.title)
        assertNull(p?.image)
        assertFalse(t.requests.any { "127.0.0.1" in it.url })
        val deadline = System.nanoTime() + 5_000_000_000L
        fun ip(vararg b: Int) = ByteArray(b.size) { b[it].toByte() }
        for ((answer, expected) in listOf(
            listOf(ip(10, 0, 0, 5)) to true, listOf(ip(10, 0, 0, 5), ip(100, 64, 1, 2)) to true,
            listOf(ip(93, 184, 216, 34), ip(127, 0, 0, 1)) to false, emptyList<ByteArray>() to false,
        )) {
            assertEquals(expected, LinkPreviewer(transport = Hosts(answer)).isOnPrivateNetwork("https://intranet.example.com/", deadline))
        }
    }

    // Card edits and refresh (medium / low)

    @Test
    fun videoUrlChangeClearsTheOldTitle() {
        store().use { store ->
            val board = store.write(Actor.USER) { it.createBoard("V").board }.value
            val v = store.write(Actor.USER) { it.addLink(board.id, "https://www.youtube.com/watch?v=dQw4w9WgXcQ", title = "Rick") }.value
            val moved = store.write("agent:test") { it.editItem(v.id, ItemPatch(url = "https://youtu.be/jNQXAC9IVRw")) }.value
            assertNull(moved.content.title)
            assertEquals("jNQXAC9IVRw", moved.content.videoId)
            val named = store.write("agent:test") { it.editItem(v.id, ItemPatch(title = "Zoo", url = "https://youtu.be/dQw4w9WgXcQ")) }.value
            assertEquals("Zoo", named.content.title)
            val same = store.write("agent:test") { it.editItem(v.id, ItemPatch(url = "https://www.youtube.com/watch?v=dQw4w9WgXcQ")) }.value
            assertEquals("Zoo", same.content.title)
        }
    }

    @Test
    fun refreshKeepsATypedTitle() {
        store().use { store ->
            val previewer = LinkPreviewer(transport = FixtureTransport(round7))
            val board = store.write(Actor.USER) { it.createBoard("R").board }.value
            val card = store.write(Actor.USER) { it.addLink(board.id, "https://r7.test/pagina-a") }
            runBlocking { store.fillLinkPreview(card.value.id, Actor.USER, continuing = card.batch?.id, previewer = previewer) }
            val typed = store.write(Actor.USER) { it.editItem(card.value.id, ItemPatch(title = "Mío", summary = "a mano")) }.value
            assertEquals(true, typed.content.titleEdited)
            val refreshed = runBlocking { store.fillLinkPreview(card.value.id, Actor.USER, mode = LinkPreviewMode.REFRESH, previewer = previewer) }
            assertEquals("Mío", refreshed.item?.content?.title)
            assertEquals("Primera página.", refreshed.item?.content?.summary)
            val cleared = store.write(Actor.USER) { it.editItem(card.value.id, ItemPatch(title = "")) }.value
            assertNull(cleared.content.titleEdited)
            val again = runBlocking { store.fillLinkPreview(card.value.id, Actor.USER, mode = LinkPreviewMode.REFRESH, previewer = previewer) }
            assertEquals("Página A", again.item?.content?.title)
            store.write(Actor.USER) { it.editItem(card.value.id, ItemPatch(title = "Otra")) }
            val moved = store.write(Actor.USER) { it.editItem(card.value.id, ItemPatch(url = "https://r7.test/pagina-b")) }.value
            assertNull(moved.content.title)
            assertNull(moved.content.titleEdited)
        }
    }

    // Small ones (low)

    @Test
    fun removedVideoAndRepeatedSummary() {
        val p = LinkPreviewer(transport = FixtureTransport(round7)).previewBlocking("https://www.youtube.com/watch?v=aaaaaaaaaaa")
        assertEquals("Video de YouTube · aaaaaaaaaaa", p?.title)
        val m = HtmlMetadata.parse("<meta property=og:title content='Producto  X'><meta property=og:description content='Producto X'>", null)
        assertEquals("Producto X", m.title)
        assertNull(m.summary)
        assertEquals("Otro texto", HtmlMetadata.parse("<title>Producto X</title><meta name=description content='Otro texto'>", null).summary)
    }
}
