package dev.lienzo.core

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.BeforeClass
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.file.Files
import java.util.Collections
import java.util.zip.DeflaterOutputStream

/**
 * Review round 6 (Kotlin core): PDF decompression bombs (bounded filters, the decoding budget), private networks by DNS
 * resolution, cards deleted while their preview loads and multi-card fills written as each preview resolves. Mirrors
 * Swift `ReviewRound6CoreTests`; the shared behavior is pinned by `conformance/scenarios/s18_review_round6.json`.
 */
class ReviewRound6Test {
    companion object {
        @BeforeClass
        @JvmStatic
        fun backend() = JvmPreviewImaging.installIfNeeded()

        private val budget: File = generateSequence(File("").absoluteFile) { it.parentFile }
            .map { File(it, "conformance/http/budget") }.first { it.isDirectory }
    }

    private fun html(body: String, status: Int = 200, headers: Map<String, String> = emptyMap()) =
        HttpResponse(status, mapOf("content-type" to "text/html; charset=utf-8") + headers, body.toByteArray(), false)

    private fun store() = LienzoStore(Files.createTempDirectory("lienzo-round6-").toFile())

    private fun deflate(data: ByteArray): ByteArray =
        ByteArrayOutputStream().also { o -> DeflaterOutputStream(o).use { it.write(data) } }.toByteArray()

    // PDF decompression bombs (high)

    @Test
    fun pdfBombsReadFastWithoutRender() {
        for ((name, expected) in listOf(
            "cmap-bomba" to Pair("Hola bomba", null), "contenido-doble" to Pair(null, "Informe doble"),
            "formulario" to Pair("Portada", null), "imagen-enorme" to Pair("Imagen enorme", null),
        )) {
            val data = File(budget, "$name.pdf").readBytes()
            val rt = Runtime.getRuntime()
            System.gc()
            val before = rt.totalMemory() - rt.freeMemory()
            val start = System.nanoTime()
            val info = PreviewImaging.pdf(data)
            val elapsed = (System.nanoTime() - start) / 1e9
            val grown = rt.totalMemory() - rt.freeMemory() - before
            assertNotNull(name, info)
            assertTrue("$name took $elapsed s", elapsed < 2)
            assertTrue("$name grew ${grown shr 20} MB", grown < (300L shl 20))
            assertNull("$name: past the budget, no render", info!!.image)
            assertEquals(name, expected.first, info.firstLine)
            assertEquals(name, expected.second, info.title)
        }
    }

    @Test
    fun pdfsWithinTheBudgetStillRender() {
        for ((name, line) in listOf("cmaps" to "UA", "cmap-indirecta" to "Ñandú", "sample" to "Sample PDF")) {
            val info = PreviewImaging.pdf(File(budget, "$name.pdf").readBytes())!!
            assertNotNull(name, info.image)
            assertEquals(name, line, info.firstLine)
        }
    }

    /** Every filter stage is capped: a stream that inflates past the limit is refused (or cut, when a prefix is kept). */
    @Test
    fun filtersAreBounded() {
        val zeros = ByteArray(8 shl 20)
        val flate = PdfObj.Dict(mapOf("Filter" to PdfObj.Name("FlateDecode")))
        val raw = deflate(zeros)
        assertNull(PdfFilters.decode(raw, flate, null, limit = 1 shl 20))
        assertEquals(1 shl 20, PdfFilters.decode(raw, flate, null, limit = 4 shl 20, keep = 1 shl 20)!!.size)
        assertEquals(8 shl 20, PdfFilters.decode(raw, flate, null, limit = 8 shl 20)!!.size)
        // Two stages: the first one's output is capped too.
        val twice = PdfObj.Dict(mapOf("Filter" to PdfObj.Arr(listOf(PdfObj.Name("FlateDecode"), PdfObj.Name("FlateDecode")))))
        assertNull(PdfFilters.decode(deflate(raw), twice, null, limit = 1 shl 20))
    }

    /** A predictor whose row size cannot fit the decoded bytes (huge /Columns × /Colors) is refused, not allocated. */
    @Test
    fun predictorRowSizeIsValidated() {
        val parms = PdfObj.Dict(mapOf("Predictor" to PdfObj.Num(12.0), "Columns" to PdfObj.Num(2e9), "Colors" to PdfObj.Num(4.0),
            "BitsPerComponent" to PdfObj.Num(16.0)))
        val dict = PdfObj.Dict(mapOf("Filter" to PdfObj.Name("FlateDecode"), "DecodeParms" to parms))
        assertNull(PdfFilters.decode(deflate(ByteArray(1000)), dict, null, limit = 1 shl 20))
    }

    @Test
    fun worstCaseBudget() {
        assertEquals(1_032_000L, PdfBudget.worstCase(1000, listOf("FlateDecode")))
        assertEquals(4_128_000L, PdfBudget.worstCase(1000, listOf("ASCII85Decode", "FlateDecode")))
        assertNull(PdfBudget.worstCase(1000, listOf("JBIG2Decode")))
        assertNull(PdfBudget.worstCase(null, emptyList()))
    }

    // Private networks by resolution (medium)

    private class Resolving(private val table: Map<String, List<ByteArray>>, val pages: Map<String, HttpResponse>) : HttpTransport {
        val asked: MutableList<String> = Collections.synchronizedList(ArrayList())
        val requests: MutableList<HttpRequest> = Collections.synchronizedList(ArrayList())
        override fun send(request: HttpRequest): HttpResponse {
            requests.add(request)
            return pages[request.url] ?: HttpResponse(404, emptyMap(), ByteArray(0), false)
        }
        override fun resolveHost(host: String, timeout: Double): List<ByteArray>? { asked.add(host); return table[host] }
    }

    @Test
    fun userURLResolvingToAPrivateAddressMayReachThePrivateNetwork() {
        val png = ByteArrayOutputStream().also {
            javax.imageio.ImageIO.write(java.awt.image.BufferedImage(200, 100, java.awt.image.BufferedImage.TYPE_INT_RGB), "png", it)
        }.toByteArray()
        val nas = Resolving(
            mapOf("nas.example.com" to listOf(byteArrayOf(192.toByte(), 168.toByte(), 1, 10))),
            mapOf("http://nas.example.com/" to html("<title>NAS</title><meta property=\"og:image\" content=\"http://192.168.1.10/f.png\">"),
                "http://192.168.1.10/f.png" to HttpResponse(200, mapOf("content-type" to "image/png"), png, false)),
        )
        val p = LinkPreviewer(transport = nas).previewBlocking("http://nas.example.com/")
        assertEquals("NAS", p?.title)
        assertNotNull(p?.image)
        assertEquals(listOf("nas.example.com"), nas.asked.toList())
        assertTrue(nas.requests.all { it.allowPrivateNetwork })

        val pub = Resolving(
            mapOf("publico.test" to listOf(byteArrayOf(93, 184.toByte(), 216.toByte(), 34))),
            mapOf("https://publico.test/" to html("<title>P</title><meta property=\"og:image\" content=\"http://192.168.1.20/x.png\">")),
        )
        LinkPreviewer(transport = pub).previewBlocking("https://publico.test/")
        assertFalse(pub.requests.any { "192.168.1.20" in it.url })
        assertTrue(pub.requests.none { it.allowPrivateNetwork })
    }

    // AWS WAF (medium)

    @Test
    fun awsWafChallengeIsABotWall() {
        val page = html("<title></title><noscript><h1>JavaScript is disabled</h1></noscript>", 202, mapOf("x-amzn-waf-action" to "challenge"))
        val p = LinkPreviewer(transport = { r -> if (r.url == "https://www.imdb.test/title/tt0111161/") page else HttpResponse(404, emptyMap(), ByteArray(0), false) })
            .previewBlocking("https://www.imdb.test/title/tt0111161/")
        assertEquals(LinkPreviewSource.DERIVED, p?.source)
    }

    // Card deleted while its preview loads (medium)

    @Test
    fun previewOfACardDeletedWhileLoadingSurvivesUndoOfTheDelete() {
        store().use { store ->
            val board = store.write(Actor.USER) { it.createBoard("B").board }.value
            val created = store.write(Actor.USER) { it.addLink(board.id, "https://ex.test/a") }
            val deleted = store.write(Actor.USER) { it.delete(listOf(created.value.id)) }.batch!!.id
            val previewer = LinkPreviewer(transport = { html("<meta property=\"og:title\" content=\"Página A\">") })
            val outcome = runBlocking { store.fillLinkPreview(created.value.id, Actor.USER, continuing = created.batch!!.id, previewer = previewer) }
            assertEquals("deleted", outcome.skipped)
            assertNull(outcome.item)
            assertEquals(1, outcome.changeCount)
            store.write(Actor.USER) { it.undoBatch(deleted) }
            assertEquals("Página A", store.item(created.value.id)?.content?.title)
            store.write(Actor.USER) { it.undoBatch(created.batch!!.id) }
            assertNull(store.item(created.value.id))

            // Without a batch to continue: left alone, nothing fetched; fillLinkPreviews says deleted, not not_a_link.
            val log = Collections.synchronizedList(ArrayList<String>())
            val other = store.write(Actor.USER) { it.addLink(board.id, "https://ex.test/b") }.value
            store.write(Actor.USER) { it.delete(listOf(other.id)) }
            val logged = LinkPreviewer(transport = { r -> log.add(r.url); html("<title>B</title>") })
            assertEquals(listOf("deleted"), runBlocking { store.fillLinkPreviews(listOf(other.id), Actor.USER, previewer = logged) }.map { it.skipped })
            assertTrue(log.isEmpty())
        }
    }

    // Multi-card fills written as each preview resolves (low)

    @Test
    fun fastPreviewsAreWrittenBeforeTheSlowOneResolves() {
        store().use { store ->
            val board = store.write(Actor.USER) { it.createBoard("B").board }.value
            val created = store.write(Actor.USER, "Pegar") { w ->
                listOf(w.addLink(board.id, "https://lento.test/").id, w.addLink(board.id, "https://rapida.test/").id)
            }
            val fast = created.value[1]
            val sawFastFirst = java.util.concurrent.atomic.AtomicBoolean(false)
            val previewer = LinkPreviewer(transport = { r ->
                if (r.url == "https://lento.test/") {
                    val start = System.nanoTime()
                    while (System.nanoTime() - start < 5_000_000_000L) {
                        if (store.item(fast)?.content?.title == "Rápida") { sawFastFirst.set(true); break }
                        Thread.sleep(20)
                    }
                    html("<title>Lenta</title>")
                } else if (r.url == "https://rapida.test/") html("<title>Rápida</title>") else HttpResponse(404, emptyMap(), ByteArray(0), false)
            })
            val written = Collections.synchronizedList(ArrayList<Int>())
            val outcomes = runBlocking(kotlinx.coroutines.Dispatchers.Default) {
                store.fillLinkPreviews(created.value, Actor.USER, continuing = created.batch!!.id, previewer = previewer,
                    onWrite = { i, _ -> written.add(i) })
            }
            assertEquals("onWrite reports each write, in order", listOf(1, 0), written.toList())
            assertTrue("the fast card was written while the slow preview was loading", sawFastFirst.get())
            assertEquals(listOf("Lenta", "Rápida"), outcomes.map { it.item?.content?.title })
            assertTrue(outcomes.all { it.batch?.id == created.batch!!.id })
        }
    }

    @Test
    fun fillWithoutBatchIsStillOneUndoStep() {
        store().use { store ->
            val board = store.write(Actor.USER) { it.createBoard("B").board }.value
            val ids = store.write(Actor.USER) { w -> (0 until 3).map { w.addLink(board.id, "https://ex.test/$it").id } }.value
            val previewer = LinkPreviewer(transport = { r -> html("<title>P${r.url.last()}</title>") })
            val outcomes = runBlocking { store.fillLinkPreviews(ids, Actor.USER, intent = "Vistas previas", previewer = previewer) }
            val batches = outcomes.mapNotNull { it.batch?.id }.toSet()
            assertEquals(1, batches.size)
            store.write(Actor.USER) { it.undoBatch(batches.first()) }
            assertTrue(ids.all { store.item(it)?.content?.title == null })
        }
    }
}
