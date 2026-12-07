package dev.lienzo.app

import android.app.Application
import android.graphics.BitmapFactory
import android.net.Uri
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.ViewModelStore
import androidx.lifecycle.viewModelScope
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.lienzo.core.Actor
import dev.lienzo.core.Item
import dev.lienzo.core.ItemKind
import dev.lienzo.core.LibraryLocation
import dev.lienzo.core.LienzoStore
import dev.lienzo.core.LinkPreviewer
import dev.lienzo.core.Placement
import dev.lienzo.core.addLink
import dev.lienzo.core.batch
import dev.lienzo.core.batches
import dev.lienzo.core.changesInBatch
import dev.lienzo.core.createBoard
import dev.lienzo.core.delete
import dev.lienzo.core.editItem
import dev.lienzo.core.exportArchive
import dev.lienzo.core.writeArchive
import dev.lienzo.core.ItemPatch
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.nio.file.Files

/**
 * CA19 on Android, through the app's view models with the recorded HTTP of `conformance/http/` (no network): a
 * pasted or shared link becomes a card at once and its preview (image, title, site icon, PDF first page, derived
 * title) lands in the same undo step; "Actualizar vista previa"; previews left pending are completed in their batch;
 * previews show offline after a `.lienzo` round trip. Images go through Android's own decoders (`BitmapFactory`,
 * `PdfRenderer`). [LinkPreviewUiTest] checks that the cards draw them.
 */
@RunWith(AndroidJUnit4::class)
class LinkPreviewTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val app = instrumentation.targetContext.applicationContext as Application
    private lateinit var dir: File
    private lateinit var location: LibraryLocation
    private lateinit var store: LienzoStore
    private val owner = ViewModelStore()
    private val queue get() = LinkPreviewQueue.shared(app)

    @Before
    fun setUp() {
        dir = Files.createTempDirectory(app.cacheDir.toPath(), "lienzo-ca19-").toFile()
        location = LibraryLocation(File(dir, "library"))
        store = LienzoStore(location)
    }

    @After
    fun tearDown() {
        instrumentation.runOnMainSync { owner.clear() }
        queue.remove(queue.entries(location.path).map { it.itemId }, location.path)
        store.close()
        dir.deleteRecursively()
    }

    private fun viewModel(previewer: LinkPreviewer, at: LibraryLocation = location, key: String = "main"): LibraryViewModel {
        val factory = viewModelFactory { initializer { LibraryViewModel(app, at, previewer) } }
        lateinit var vm: LibraryViewModel
        instrumentation.runOnMainSync { vm = ViewModelProvider(owner, factory)[key, LibraryViewModel::class.java] }
        return vm
    }

    private suspend fun LibraryViewModel.until(what: String, timeoutMs: Long = 30_000, check: (LibraryState) -> Boolean): LibraryState =
        withTimeoutOrNull(timeoutMs) { state.first(check) } ?: throw AssertionError("timed out waiting for $what: ${state.value}")

    private suspend fun boardOpen(vm: LibraryViewModel, title: String = "Enlaces"): String {
        vm.createBoard(title)
        return vm.until("board") { it.board?.board?.title == title }.board!!.board.id
    }

    /** Pastes `url` (as "Pegar" does) and waits for its card's preview to be written. */
    private suspend fun paste(url: String, vararg cases: String): Item {
        val vm = viewModel(HttpFixtures.previewer(*cases))
        boardOpen(vm)
        vm.paste(url, 0.0, 0.0)
        val id = vm.until("card") { s -> s.board?.items?.any { it.content.url != null } == true }.board!!.items.single { it.content.url != null }.id
        return vm.until("preview of $url") { s -> id !in s.loadingPreviews && s.board?.itemsById?.get(id)?.content?.title != null }
            .board!!.itemsById.getValue(id)
    }

    /** Batches with changes to `itemId` (card + preview must be ONE). */
    private fun batchesTouching(itemId: String): Set<String> =
        store.batches(limit = 100).filter { b -> store.changesInBatch(b.id).any { it.entityId == itemId } }.mapTo(HashSet()) { it.id }

    /** The preview image is in the asset store, with the expected size, and Android decodes it. */
    private fun assertStoredImage(item: Item, width: Int? = null, height: Int? = null) {
        val id = item.content.imageAssetId
        assertNotNull("no preview image stored for ${item.content.url}", id)
        val asset = store.asset(id!!)!!
        assertTrue(asset.mime, asset.mime.startsWith("image/"))
        width?.let { assertEquals(it, asset.width) }
        height?.let { assertEquals(it, asset.height) }
        val file = store.assetFile(id)
        assertTrue(file.isFile)
        assertNotNull("the stored preview does not decode", BitmapFactory.decodeFile(file.path))
    }

    // MARK: CA19 cases

    @Test
    fun youTubeVideoGetsTitleChannelAndStoredThumbnail() = runBlocking<Unit> {
        val video = paste("https://www.youtube.com/watch?v=dQw4w9WgXcQ", "youtube")
        assertEquals(ItemKind.VIDEO, video.kind)
        assertEquals("Rick Astley - Never Gonna Give You Up (Official Video) (4K Remaster)", video.content.title)
        assertEquals("Rick Astley", video.content.channel)
        assertEquals("YouTube · Rick Astley", LinkDisplay.videoSource(video.content))
        // maxresdefault 1280×720, stored downscaled to 1200 px.
        assertStoredImage(video, 1200, 675)
    }

    @Test
    fun youTubeShortFallsBackToTheHqThumbnail() = runBlocking<Unit> {
        val video = paste("https://www.youtube.com/shorts/0pBIn6zz394", "youtube")
        assertEquals(ItemKind.VIDEO, video.kind)
        assertEquals("https://i.ytimg.com/vi/0pBIn6zz394/hqdefault.jpg", video.content.imageURL)
        assertStoredImage(video, 480, 360)
    }

    @Test
    fun articleWithOpenGraphGetsImageTitleAndSite() = runBlocking<Unit> {
        val link = paste("https://github.com/apple/swift-argument-parser", "github")
        assertEquals(ItemKind.LINK, link.kind)
        assertEquals("GitHub - apple/swift-argument-parser: Straightforward, type-safe argument parsing for Swift", link.content.title)
        assertEquals("GitHub", link.content.siteName)
        assertEquals("GitHub · github.com", LinkDisplay.siteText(link.content))
        assertEquals("text/html", link.content.contentType)
        assertNotNull(link.content.summary)
        assertNull("a card with a preview image shows no site icon", link.content.iconAssetId)
        assertStoredImage(link, 1200, 600)
    }

    @Test
    fun pageBehindMetaRefreshAndRedirects() = runBlocking<Unit> {
        val link = paste("https://inkandswitch.com/local-first", "inkandswitch")
        assertEquals("Local-first software: You own your data, in spite of the cloud", link.content.title)
        assertEquals("https://www.inkandswitch.com/essay/local-first/cuneiform.jpg", link.content.imageURL)
        assertEquals("the card keeps the URL the user pasted", "https://inkandswitch.com/local-first", link.content.url)
        assertStoredImage(link)
    }

    @Test
    fun arXivPdfGetsPaperTitleAuthorsAndFirstPage() = runBlocking<Unit> {
        val link = paste("https://arxiv.org/pdf/2306.00001", "arxiv")
        assertEquals(
            "TinyissimoYOLO: A Quantized, Low-Memory Footprint, TinyML Object Detection Network for Low Power Microcontrollers",
            link.content.title,
        )
        assertEquals("Julian Moosmann, Marco Giordano, Christian Vogt, Michele Magno", link.content.summary)
        assertEquals("arXiv.org", link.content.siteName)
        assertEquals("application/pdf", link.content.contentType)
        assertTrue(LinkDisplay.isPdf(link.content))
        // Page 1 rendered by PdfRenderer at 1200 px on its longer side.
        assertStoredImage(link, 927, 1200)
    }

    @Test
    fun plainPdfTakesItsTitleFromTheDocumentInfo() = runBlocking<Unit> {
        val link = paste("https://www.w3.org/WAI/ER/tests/xhtml/testfiles/resources/pdf/dummy.pdf", "w3pdf")
        assertEquals("Dummy PDF file", link.content.title)
        assertEquals("application/pdf", link.content.contentType)
        assertEquals("PDF · w3.org", LinkDisplay.siteText(link.content))
        assertStoredImage(link, 848, 1200)
    }

    @Test
    fun pageWithoutImageGetsTheSiteIcon() = runBlocking<Unit> {
        val link = paste("https://en.wikipedia.org/wiki/Local-first_software", "wikipedia")
        assertNull(link.content.imageAssetId)
        assertNull(link.content.imageURL)
        val icon = link.content.iconAssetId
        assertNotNull("no site icon stored", icon)
        assertEquals(160, store.asset(icon!!)?.width)
        assertNotNull(BitmapFactory.decodeFile(store.assetFile(icon).path))
        assertFalse(link.content.title.isNullOrEmpty())
    }

    @Test
    fun botBlockedPageGetsADerivedTitleAndTheFavicon() = runBlocking<Unit> {
        val link = paste("https://www.amazon.com/Apple-MacBook-13-inch-256GB-Storage/dp/B08N5WRWNW", "amazon")
        assertEquals("a blocked page must not leave the bare URL as title", "Apple MacBook 13 inch 256GB Storage · amazon.com", link.content.title)
        assertEquals("www.amazon.com", link.content.siteName)
        val icon = link.content.iconAssetId
        assertNotNull(icon)
        assertEquals("image/x-icon", store.asset(icon!!)?.mime)
        assertNotNull("Android decodes the ICO", BitmapFactory.decodeFile(store.assetFile(icon).path))
    }

    // MARK: Placeholder at once, preview in the same undo step

    @Test
    fun linkAppearsAtOnceAndItsPreviewLandsInTheSameUndoStep() = runBlocking<Unit> {
        val gate = GatedTransport(HttpFixtures.transport("github"))
        val vm = viewModel(LinkPreviewer(transport = gate))
        boardOpen(vm)
        vm.addLink("github.com/apple/swift-argument-parser", 0.0, 0.0)

        // The card is on the board before any byte arrived: the core's placeholder (URL, site = host), loading.
        val placeholder = vm.until("placeholder") { s -> s.board?.items?.any { it.kind == ItemKind.LINK } == true && s.loadingPreviews.isNotEmpty() }
            .board!!.items.single()
        assertEquals("https://github.com/apple/swift-argument-parser", placeholder.content.url)
        assertEquals("github.com", placeholder.content.siteName)
        assertNull(placeholder.content.title)
        assertEquals("github.com/apple/swift-argument-parser", LinkDisplay.title(placeholder.content, "Enlace"))
        assertTrue(vm.state.value.loadingPreviews.contains(placeholder.id))
        assertEquals("one entry recorded while the page loads", listOf(placeholder.id), queue.entries(location.path).map { it.itemId })

        gate.open()
        val filled = vm.until("preview") { s -> placeholder.id !in s.loadingPreviews && s.board?.items?.single()?.content?.siteName == "GitHub" }
            .board!!.items.single()
        assertNotNull(filled.content.imageAssetId)
        assertNotNull("the board knows the preview file", vm.state.value.board!!.assetFiles[filled.content.imageAssetId!!])
        assertTrue("the queue entry goes once written", queue.entries(location.path).isEmpty())

        // Card + preview = one batch = one undo.
        assertEquals(1, batchesTouching(placeholder.id).size)
        vm.undoLast()
        assertEquals("Deshecho", vm.until("undo") { it.message?.startsWith("Deshecho") == true }.message)
        assertNull(store.item(placeholder.id))
    }

    @Test
    fun undoWhileThePreviewLoadsRemovesTheCardAndThePreviewIsDropped() = runBlocking<Unit> {
        val gate = GatedTransport(HttpFixtures.transport("github"))
        val vm = viewModel(LinkPreviewer(transport = gate))
        boardOpen(vm)
        vm.addLink("https://github.com/apple/swift-argument-parser", 0.0, 0.0)
        val id = vm.until("placeholder") { s -> s.loadingPreviews.isNotEmpty() }.loadingPreviews.single()
        vm.undoLast()
        vm.until("undone") { s -> s.board?.items?.isEmpty() == true && s.message == "Deshecho" }
        val batchesBefore = store.batches(limit = 100).size

        gate.open()
        vm.until("preview finished") { s -> s.loadingPreviews.isEmpty() }
        assertNull("a preview arriving after the undo must not bring the card back", store.item(id))
        assertEquals("nothing is written for an undone card", batchesBefore, store.batches(limit = 100).size)
        assertFalse(vm.state.value.message.orEmpty().startsWith("No se pudo"))
        assertTrue(queue.entries(location.path).isEmpty())
    }

    @Test
    fun pastingSeveralLinksFillsEveryPreviewInThePasteBatch() = runBlocking<Unit> {
        val vm = viewModel(HttpFixtures.previewer("github", "youtube", "wikipedia"))
        boardOpen(vm)
        vm.paste(
            "https://github.com/apple/swift-argument-parser\nhttps://youtu.be/jNQXAC9IVRw\nhttps://en.wikipedia.org/wiki/Alan_Turing",
            0.0, 0.0,
        )
        vm.until("three cards") { s -> s.board?.items?.size == 3 }
        val items = vm.until("previews") { s -> s.loadingPreviews.isEmpty() && s.board!!.items.all { it.content.imageAssetId != null } }
            .board!!.items.sortedBy { it.x }
        assertEquals(listOf(ItemKind.LINK, ItemKind.VIDEO, ItemKind.LINK), items.map { it.kind })
        assertEquals("GitHub", items[0].content.siteName)
        assertEquals("Me at the zoo", items[1].content.title)
        assertEquals("jawed", items[1].content.channel)
        assertEquals("Alan Turing - Wikipedia", items[2].content.title)
        val batches = items.flatMap { batchesTouching(it.id) }.toSet()
        assertEquals("the three cards and their previews are one batch", 1, batches.size)
        assertEquals("pegar 3 tarjetas", store.batch(batches.single())?.intent)
    }

    @Test
    fun changingTheUrlFetchesTheNewPreviewInTheSameBatch() = runBlocking<Unit> {
        val vm = viewModel(HttpFixtures.previewer("github", "wikipedia"))
        boardOpen(vm)
        vm.paste("https://github.com/apple/swift-argument-parser", 0.0, 0.0)
        val link = vm.until("first preview") { s -> s.loadingPreviews.isEmpty() && s.board?.items?.singleOrNull()?.content?.imageAssetId != null }
            .board!!.items.single()
        vm.editUrl(link.id, "https://en.wikipedia.org/wiki/Alan_Turing")
        val edited = vm.until("second preview") { s -> s.loadingPreviews.isEmpty() && s.board?.items?.single()?.content?.title == "Alan Turing - Wikipedia" }
            .board!!.items.single()
        assertNotEquals(link.content.imageAssetId, edited.content.imageAssetId)
        assertEquals("en.wikipedia.org", edited.content.siteName)
        val editBatch = store.batches(limit = 5).first { it.intent == "editar enlace" }
        assertEquals(setOf(link.id), store.changesInBatch(editBatch.id).mapTo(HashSet()) { it.entityId })
        vm.undoLast()
        vm.until("undone") { s -> s.board?.items?.single()?.content?.siteName == "GitHub" }
    }

    // MARK: Actualizar vista previa

    @Test
    fun refreshReplacesThePreviewAsOneUndoableStep() = runBlocking<Unit> {
        val board = store.write(Actor.USER, "seed") { it.createBoard("Enlaces").board }.value
        val old = store.write(Actor.USER, "seed") {
            it.addLink(board.id, "https://github.com/apple/swift-argument-parser", "Título viejo", placement = Placement.At(0.0, 0.0))
        }.value
        val vm = viewModel(HttpFixtures.previewer("github"))
        vm.until("board") { it.board?.items?.size == 1 }
        vm.refreshLinkPreview(old.id)
        val done = vm.until("refreshed") { it.message == "Vista previa actualizada" }
        val refreshed = done.board!!.itemsById.getValue(old.id)
        assertEquals("GitHub - apple/swift-argument-parser: Straightforward, type-safe argument parsing for Swift", refreshed.content.title)
        assertNotNull(refreshed.content.imageAssetId)
        val batch = store.batches(limit = 1).single()
        assertEquals(LinkPreviewFill.REFRESH_INTENT, batch.intent)
        assertEquals(batch.id, done.messageUndoBatch)

        vm.undoLast()
        vm.until("undone") { s -> s.board?.itemsById?.get(old.id)?.content?.title == "Título viejo" }
        assertNull(store.item(old.id)!!.content.imageAssetId)
    }

    @Test
    fun refreshOfAPreviewThatIsUpToDateSaysSo() = runBlocking<Unit> {
        val vm = viewModel(HttpFixtures.previewer("github"))
        boardOpen(vm)
        vm.paste("https://github.com/apple/swift-argument-parser", 0.0, 0.0)
        val link = vm.until("preview") { s -> s.loadingPreviews.isEmpty() && s.board?.items?.singleOrNull()?.content?.imageAssetId != null }
            .board!!.items.single()
        val batches = store.batches(limit = 100).size
        vm.refreshLinkPreview(link.id)
        assertEquals("La vista previa ya está al día", vm.until("message") { it.message?.startsWith("La vista") == true }.message)
        assertEquals(batches, store.batches(limit = 100).size)
    }

    @Test
    fun refreshOfflineKeepsThePreviewAndSaysSo() = runBlocking<Unit> {
        val board = store.write(Actor.USER, "seed") { it.createBoard("Enlaces").board }.value
        val link = store.write(Actor.USER, "seed") { it.addLink(board.id, "https://example.com/a", "Guardado", placement = Placement.At(0.0, 0.0)) }.value
        val vm = viewModel(LinkPreviewer(isEnabled = false))
        vm.until("board") { it.board?.items?.size == 1 }
        vm.refreshLinkPreview(link.id)
        assertEquals("Sin conexión: no se puede actualizar la vista previa", vm.until("message") { it.message != null }.message)
        assertEquals("Guardado", store.item(link.id)!!.content.title)
        assertTrue(vm.state.value.loadingPreviews.isEmpty())
    }

    /** A page that cannot be read (the network is down) leaves what the card had, and the user is told. */
    @Test
    fun refreshOfAnUnreadablePageKeepsWhatTheCardHad() = runBlocking<Unit> {
        val board = store.write(Actor.USER, "seed") { it.createBoard("Enlaces").board }.value
        val link = store.write(Actor.USER, "seed") {
            it.addLink(board.id, "https://offline.crafted.test/notas/ideas_para-el_lienzo.html", "Mis ideas", placement = Placement.At(0.0, 0.0))
        }.value
        val vm = viewModel(HttpFixtures.previewer("crafted"))
        vm.until("board") { it.board?.items?.size == 1 }
        vm.refreshLinkPreview(link.id)
        assertEquals("No se pudo obtener la vista previa del enlace", vm.until("message") { it.message != null }.message)
        assertEquals("Mis ideas", store.item(link.id)!!.content.title)
    }

    /**
     * The page still declares its image but the download now fails (`round5-later`: it times out): the stored image
     * is kept, nothing is written, and the user is told the image could not be downloaded, not that the preview is
     * up to date.
     */
    @Test
    fun refreshWhoseImageCannotBeDownloadedKeepsTheStoredOneAndSaysSo() = runBlocking<Unit> {
        val url = "https://r5.test/articulo"
        val board = store.write(Actor.USER, "seed") { it.createBoard("Enlaces").board }.value
        val link = store.write(Actor.USER, "seed") { it.addLink(board.id, url, placement = Placement.At(0.0, 0.0)) }.value
        LinkPreviewFill.fill(store, listOf(link.id), null, HttpFixtures.previewer("round5"), null)
        val image = store.item(link.id)!!.content.imageAssetId
        assertNotNull("the first preview stores the cover", image)
        val batches = store.batches(limit = 100).size

        val vm = viewModel(HttpFixtures.previewer("round5-later"))
        vm.until("board") { it.board?.items?.size == 1 }
        vm.refreshLinkPreview(link.id)
        val done = vm.until("message") { it.message != null }
        assertEquals("No se pudo descargar la imagen; se mantiene la anterior", done.message)
        assertNull(done.messageUndoBatch)
        assertEquals(image, store.item(link.id)!!.content.imageAssetId)
        assertEquals(batches, store.batches(limit = 100).size)
    }

    /** Same failing image on a card without one: the new title is written (undoable) and the failure is told. */
    @Test
    fun refreshThatUpdatesTheTitleButNotTheImageSaysTheImageFailed() = runBlocking<Unit> {
        val board = store.write(Actor.USER, "seed") { it.createBoard("Enlaces").board }.value
        val link = store.write(Actor.USER, "seed") {
            it.addLink(board.id, "https://r5.test/articulo", "Título viejo", placement = Placement.At(0.0, 0.0))
        }.value
        val vm = viewModel(HttpFixtures.previewer("round5-later"))
        vm.until("board") { it.board?.items?.size == 1 }
        vm.refreshLinkPreview(link.id)
        val done = vm.until("message") { it.message != null }
        assertEquals("No se pudo descargar la imagen de la vista previa", done.message)
        assertEquals("Artículo con portada", store.item(link.id)!!.content.title)
        assertNull(store.item(link.id)!!.content.imageAssetId)
        val batch = store.batches(limit = 1).single()
        assertEquals(LinkPreviewFill.REFRESH_INTENT, batch.intent)
        assertEquals(batch.id, done.messageUndoBatch)
    }

    // MARK: Pending previews, share sheet

    @Test
    fun previewLeftPendingIsCompletedInItsBatchWhenTheAppComesBack() = runBlocking<Unit> {
        // As a process killed while the page loaded leaves it: a placeholder card in its batch and a queue entry.
        val board = store.write(Actor.USER, "seed") { it.createBoard("Enlaces").board }.value
        val add = store.write(Actor.USER, "guardar en Lienzo (compartido)") {
            it.addLink(board.id, "https://github.com/apple/swift-argument-parser", placement = Placement.At(0.0, 0.0))
        }
        val link = add.value
        queue.add(listOf(link.id), add.batch!!.id, location.path)

        val vm = viewModel(HttpFixtures.previewer("github"))
        val observing = vm.viewModelScope.launch { vm.observeChanges() }
        try {
            val filled = vm.until("preview") { s -> s.loadingPreviews.isEmpty() && s.board?.items?.singleOrNull()?.content?.siteName == "GitHub" }
                .board!!.items.single()
            assertNotNull(filled.content.imageAssetId)
            assertEquals("completed in the batch that created the card", setOf(add.batch!!.id), batchesTouching(link.id))
            assertTrue(queue.entries(location.path).isEmpty())
        } finally {
            observing.cancel()
        }
    }

    @Test
    fun cardsAlreadyCompleteOrGoneLeaveTheQueue() = runBlocking<Unit> {
        val board = store.write(Actor.USER, "seed") { it.createBoard("Enlaces").board }.value
        val gone = store.write(Actor.USER, "seed") { it.addLink(board.id, "https://example.com/x", placement = Placement.At(0.0, 0.0)) }.value
        val complete = store.write(Actor.USER, "seed") {
            it.addLink(board.id, "https://example.com/y", "Completa", placement = Placement.At(400.0, 0.0))
        }.value
        val icon = store.importAsset(TestLibrary.png(16, 16), "icono.png").id
        store.write(Actor.USER, "vista previa") { it.editItem(complete.id, ItemPatch(iconAssetId = icon)) }
        queue.add(listOf(gone.id, complete.id, "zzzzzzzzzz"), null, location.path)
        store.write(Actor.USER, "borrar") { it.delete(listOf(gone.id)) }
        val vm = viewModel(HttpFixtures.previewer("github"))
        val observing = vm.viewModelScope.launch { vm.observeChanges() }
        try {
            withTimeoutOrNull(10_000) { while (queue.entries(location.path).isNotEmpty()) kotlinx.coroutines.delay(100) }
            assertTrue(queue.entries(location.path).isEmpty())
            assertEquals("nothing fetched for them", 0, vm.state.value.loadingPreviews.size)
        } finally {
            observing.cancel()
        }
    }

    @Test
    fun sharedLinkIsSavedAtOnceAndItsPreviewJoinsTheShareBatch() = runBlocking<Unit> {
        val board = store.write(Actor.USER, "seed") { it.createBoard("Lecturas").board }.value
        val factory = viewModelFactory { initializer { ShareViewModel(app, location, HttpFixtures.previewer("wikipedia")) } }
        lateinit var share: ShareViewModel
        instrumentation.runOnMainSync { share = ViewModelProvider(owner, factory)[ShareViewModel::class.java] }
        instrumentation.runOnMainSync { share.start(SharePayload.Link("https://en.wikipedia.org/wiki/Local-first_software", null, null)) }
        withTimeoutOrNull(20_000) { share.state.first { !it.loading && it.previewTitle != null } }
            ?: throw AssertionError("sheet never showed the page title: ${share.state.value}")
        val saved = kotlinx.coroutines.CompletableDeferred<ShareViewModel.Saved>()
        instrumentation.runOnMainSync { share.select(board.id); share.save { saved.complete(it) } }
        val result = withTimeoutOrNull(20_000) { saved.await() } ?: throw AssertionError("not saved: ${share.state.value}")
        val id = result.itemIds.single()

        var card: Item? = null
        withTimeoutOrNull(20_000) {
            while (true) {
                card = store.item(id)?.takeIf { it.content.iconAssetId != null }
                if (card != null) break
                kotlinx.coroutines.delay(100)
            }
        }
        assertNotNull("the share's preview was never written", card)
        assertEquals("Local-first software - Wikipedia", card!!.content.title)
        assertEquals("card and preview are the share's one batch", setOf(result.batchId), batchesTouching(id))
        withTimeoutOrNull(5_000) { while (queue.entries(location.path).isNotEmpty()) kotlinx.coroutines.delay(100) }
        assertTrue(queue.entries(location.path).isEmpty())
    }

    // MARK: Offline and .lienzo

    @Test
    fun previewsShowOfflineAfterALienzoRoundTrip() = runBlocking<Unit> {
        val vm = viewModel(HttpFixtures.previewer("github", "wikipedia"))
        val boardId = boardOpen(vm)
        vm.paste("https://github.com/apple/swift-argument-parser\nhttps://en.wikipedia.org/wiki/Local-first_software", 0.0, 0.0)
        val originals = vm.until("previews") { s ->
            s.loadingPreviews.isEmpty() && s.board?.items?.size == 2 && s.board!!.items.all { it.content.imageAssetId != null || it.content.iconAssetId != null }
        }.board!!.items
        val file = File(dir, "enlaces.lienzo")
        file.outputStream().use { out -> store.writeArchive(store.exportArchive(boardId, includeAssetData = false), out) }

        // Another library, no network at all: the archive brings the stored images.
        val otherLocation = LibraryLocation(File(dir, "otra"))
        val offline = viewModel(LinkPreviewer(isEnabled = false), otherLocation, "offline")
        offline.importArchive(Uri.fromFile(file))
        val imported = offline.until("import") { s -> s.board?.items?.size == 2 }.board!!
        for (original in originals) {
            val copy = imported.items.single { it.content.url == original.content.url }
            assertNotEquals(original.id, copy.id)
            assertEquals(original.content.title, copy.content.title)
            assertEquals("same bytes, same asset id", original.content.imageAssetId, copy.content.imageAssetId)
            assertEquals(original.content.iconAssetId, copy.content.iconAssetId)
            val asset = (copy.content.imageAssetId ?: copy.content.iconAssetId)!!
            val stored = imported.assetFiles.getValue(asset)
            assertTrue("read from the importing library", stored.path.startsWith(otherLocation.root.path))
            assertNotNull(BitmapFactory.decodeFile(stored.path))
        }
    }
}

