package dev.lienzo.app

import dev.lienzo.core.Item
import dev.lienzo.core.ItemContent
import dev.lienzo.core.ItemKind
import dev.lienzo.core.LinkPreview
import dev.lienzo.core.LinkPreviewOutcome
import dev.lienzo.core.LinkPreviewSource
import dev.lienzo.core.PreviewImage
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File

/** How link and video cards show their previews (CA19), and the queue of previews left pending. */
class LinkPreviewsTest {
    private fun link(content: ItemContent) = Item(boardId = "b", kind = ItemKind.LINK, content = content)
    private fun video(content: ItemContent) = Item(boardId = "b", kind = ItemKind.VIDEO, content = content)
    private val files = mapOf("img" to File("/lib/assets/img"), "ico" to File("/lib/assets/ico"))

    @Test
    fun placeholderIsTitledWithItsUrlAndSite() {
        val c = ItemContent(url = "https://www.github.com/apple/swift-argument-parser/", siteName = "www.github.com")
        assertEquals("github.com/apple/swift-argument-parser", LinkDisplay.title(c, "Enlace"))
        assertEquals("github.com", LinkDisplay.siteText(c))
        assertEquals("Enlace", LinkDisplay.title(ItemContent(), "Enlace"))
        assertEquals("Mi título", LinkDisplay.title(ItemContent(url = "https://a.com", title = "  Mi título "), "Enlace"))
    }

    @Test
    fun siteLineNamesTheSiteAndItsDomain() {
        assertEquals("GitHub · github.com", LinkDisplay.siteText(ItemContent(url = "https://github.com/x", siteName = "GitHub")))
        assertEquals("en.wikipedia.org", LinkDisplay.siteText(ItemContent(url = "https://en.wikipedia.org/wiki/X", siteName = "en.wikipedia.org")))
        assertEquals("amazon.com", LinkDisplay.siteText(ItemContent(url = "https://www.amazon.com/dp/1", siteName = "www.amazon.com")))
        assertEquals("example.com", LinkDisplay.siteText(ItemContent(url = "https://example.com/a")))
        assertEquals("Enlace", LinkDisplay.siteText(ItemContent()))
    }

    @Test
    fun pdfsAreRecognizedByTypeOrUrl() {
        val w3 = ItemContent(url = "https://www.w3.org/dummy.pdf", siteName = "www.w3.org", contentType = "application/pdf")
        assertTrue(LinkDisplay.isPdf(w3))
        assertEquals("PDF · w3.org", LinkDisplay.siteText(w3))
        // While loading (no content type yet): the URL decides.
        assertTrue(LinkDisplay.isPdf(ItemContent(url = "https://example.com/informe.PDF?x=1")))
        assertTrue(LinkDisplay.isPdf(ItemContent(url = "https://arxiv.org/pdf/2306.00001")))
        assertFalse(LinkDisplay.isPdf(ItemContent(url = "https://arxiv.org/abs/2306.00001")))
        // The preview's type wins over the URL.
        assertFalse(LinkDisplay.isPdf(ItemContent(url = "https://example.com/a.pdf", contentType = "text/html")))
        assertEquals(
            "PDF · arXiv.org",
            LinkDisplay.siteText(ItemContent(url = "https://arxiv.org/pdf/2306.00001", siteName = "arXiv.org", contentType = "application/pdf")),
        )
    }

    @Test
    fun videoSourceNamesTheChannel() {
        assertEquals("YouTube · Rick Astley", LinkDisplay.videoSource(ItemContent(channel = "Rick Astley")))
        assertEquals("YouTube · canal", LinkDisplay.videoSource(ItemContent(summary = "canal")))
        assertEquals("YouTube", LinkDisplay.videoSource(ItemContent(channel = " ")))
    }

    @Test
    fun storedImageComesFirstThenTheWebOnlyWhenAllowed() {
        val l = link(ItemContent(url = "https://a.com", imageURL = "https://a.com/og.png", imageAssetId = "img"))
        assertEquals(listOf(File("/lib/assets/img"), "https://a.com/og.png"), LinkDisplay.imageSources(l, files::get, remote = true))
        assertEquals("offline: the asset store only", listOf(File("/lib/assets/img")), LinkDisplay.imageSources(l, files::get, remote = false))
        val remoteOnly = link(ItemContent(url = "https://a.com", imageURL = "https://a.com/og.png"))
        assertEquals(emptyList<Any>(), LinkDisplay.imageSources(remoteOnly, files::get, remote = false))
        assertEquals(emptyList<Any>(), LinkDisplay.imageSources(link(ItemContent(imageURL = "data:image/png;base64,AA")), files::get, remote = true))
    }

    @Test
    fun videoFallsBackToTheStandardThumbnail() {
        val v = video(ItemContent(url = "https://youtu.be/dQw4w9WgXcQ", videoId = "dQw4w9WgXcQ"))
        assertEquals(listOf("https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg"), LinkDisplay.imageSources(v, files::get, remote = true))
        val stored = video(ItemContent(url = "https://youtu.be/dQw4w9WgXcQ", videoId = "dQw4w9WgXcQ", imageAssetId = "img",
            imageURL = "https://i.ytimg.com/vi/dQw4w9WgXcQ/maxresdefault.jpg"))
        assertEquals(
            listOf(File("/lib/assets/img"), "https://i.ytimg.com/vi/dQw4w9WgXcQ/maxresdefault.jpg"),
            LinkDisplay.imageSources(stored, files::get, remote = true),
        )
    }

    @Test
    fun iconAndCompletePreview() {
        val withIcon = link(ItemContent(url = "https://en.wikipedia.org/wiki/X", title = "X", iconAssetId = "ico"))
        assertEquals(File("/lib/assets/ico"), LinkDisplay.iconSource(withIcon, files::get))
        assertTrue(LinkDisplay.hasPreview(withIcon))
        assertFalse("no title yet", LinkDisplay.hasPreview(link(ItemContent(url = "https://a.com", imageAssetId = "img"))))
        assertFalse("a placeholder", LinkDisplay.hasPreview(link(ItemContent(url = "https://a.com", siteName = "a.com"))))
        assertNull(LinkDisplay.iconSource(link(ItemContent(url = "https://a.com")), files::get))
    }

    // MARK: LinkPreviewQueue

    private class Prefs {
        var value: String? = null
        var now = 1_000.0
        fun queue() = LinkPreviewQueue({ value }, { value = it }, { now })
    }

    @Test
    fun queueKeepsEntriesPerLibraryAndExpiresThem() {
        val prefs = Prefs()
        val q = prefs.queue()
        q.add(listOf("a", "b"), "batch1", "/lib1")
        q.add(listOf("c"), null, "/lib2")
        assertEquals(listOf("a", "b"), q.entries("/lib1").map { it.itemId })
        assertEquals("batch1", q.entries("/lib1").first().batchId)
        assertNull(q.entries("/lib2").single().batchId)

        // Persisted: a new instance (the next process) reads them back.
        val reread = prefs.queue()
        assertEquals(listOf("a", "b"), reread.entries("/lib1").map { it.itemId })

        // Adding a card again replaces its entry (latest batch).
        reread.add(listOf("a"), "batch2", "/lib1")
        assertEquals(listOf("b" to "batch1", "a" to "batch2"), reread.entries("/lib1").map { it.itemId to it.batchId })

        reread.remove(listOf("a", "b"), "/lib1")
        assertTrue(reread.entries("/lib1").isEmpty())
        assertEquals(1, reread.entries("/lib2").size)

        prefs.now += LinkPreviewQueue.MAX_AGE_SECONDS + 1
        assertTrue("forgotten after a day", reread.entries("/lib2").isEmpty())
        reread.add(listOf("d"), null, "/lib2")
        assertEquals(listOf("d"), reread.entries("/lib2").map { it.itemId })
        reread.remove(listOf("d"), "/lib2")
        assertNull("nothing left: the preference is removed", prefs.value)
    }

    @Test
    fun queueIsBoundedAndSurvivesGarbage() {
        val prefs = Prefs()
        val q = prefs.queue()
        q.add((1..LinkPreviewQueue.MAX_ENTRIES + 10).map { "i$it" }, null, "/lib")
        val ids = q.entries("/lib").map { it.itemId }
        assertEquals(LinkPreviewQueue.MAX_ENTRIES, ids.size)
        assertEquals("the newest are kept", "i${LinkPreviewQueue.MAX_ENTRIES + 10}", ids.last())
        prefs.value = "{not json"
        assertTrue(prefs.queue().entries("/lib").isEmpty())
        prefs.queue().add(listOf("x"), null, "/lib")
        assertEquals(listOf("x"), prefs.queue().entries("/lib").map { it.itemId })
    }

    @Test
    fun trackingRecordsWhileRunningAndHidesInFlightCards() = runBlocking {
        val prefs = Prefs()
        val q = prefs.queue()
        val other = prefs.queue()
        val result = q.tracking("/lib", listOf("a"), "b1") {
            assertEquals("recorded while it runs", listOf("a"), q.entries("/lib").map { it.itemId })
            assertTrue("another screen does not fetch it again meanwhile", other.resumable("/lib").isEmpty())
            42
        }
        assertEquals(42, result)
        assertTrue("written: removed", q.entries("/lib").isEmpty())

        try {
            q.tracking("/lib", listOf("c"), "b2") { throw IllegalStateException("killed") }
            fail()
        } catch (e: IllegalStateException) {
            // A failed write stays recorded for the next start, and is resumable again.
            assertEquals(listOf("c"), other.resumable("/lib").map { it.itemId })
        }
    }

    /** "Actualizar vista previa": what the user is told (same rules as Mac/iPad's `AppModel.refreshMessage`). */
    @Test
    fun refreshMessagesTellAnImageThatCouldNotBeDownloadedFromAnUpToDatePreview() {
        fun message(vararg results: LinkPreviewFill.RefreshResult) = LinkPreviewFill.refreshMessage(results.toList())
        val upToDate = LinkPreviewFill.RefreshResult(changed = false, hasStoredImage = true)
        assertEquals("La vista previa ya está al día", message(upToDate))
        assertEquals("No se pudo obtener la vista previa del enlace", message(LinkPreviewFill.RefreshResult(changed = false, unread = true, hasStoredImage = true)))
        assertEquals("La tarjeta ya no existe", message(LinkPreviewFill.RefreshResult(changed = false, deleted = true)))
        val imageKept = LinkPreviewFill.RefreshResult(changed = false, imageFailed = true, hasStoredImage = true)
        assertEquals("No se pudo descargar la imagen; se mantiene la anterior", message(imageKept))
        assertEquals(
            "the title changed but the image failed",
            "No se pudo descargar la imagen de la vista previa",
            message(LinkPreviewFill.RefreshResult(changed = true, imageFailed = true, hasStoredImage = false)),
        )
        assertEquals("No se pudo descargar la imagen; se mantiene la anterior", message(LinkPreviewFill.RefreshResult(changed = true, imageFailed = true, hasStoredImage = true)))
        assertEquals("Vista previa actualizada", message(LinkPreviewFill.RefreshResult(changed = true, hasStoredImage = true)))
        assertEquals("several cards", "No se pudo descargar la imagen; se mantiene la anterior", message(upToDate, imageKept))
    }

    /** How a core outcome reads: an image declared but not downloaded is a failure; no declared image is not. */
    @Test
    fun refreshResultReadsTheCoreOutcome() {
        val url = "https://r5.test/articulo"
        val stored = link(ItemContent(url = url, title = "Artículo", imageAssetId = "img"))
        fun outcome(preview: LinkPreview?, item: Item? = stored, changes: Int = 0, skipped: String? = "unchanged") =
            LinkPreviewOutcome(item, preview, null, changes, skipped)

        val failed = LinkPreview(url, source = LinkPreviewSource.HTML).apply { declaredImageURL = "https://r5.test/portada.png" }
        assertEquals(LinkPreviewFill.RefreshResult(changed = false, imageFailed = true, hasStoredImage = true), LinkPreviewFill.RefreshResult.of(outcome(failed)))

        val noImage = LinkPreview(url, source = LinkPreviewSource.HTML)
        assertFalse(LinkPreviewFill.RefreshResult.of(outcome(noImage)).imageFailed)

        val downloaded = LinkPreview(url, source = LinkPreviewSource.HTML).apply {
            declaredImageURL = "https://r5.test/portada.png"
            image = PreviewImage(ByteArray(1), "image/png", 1, 1, "https://r5.test/portada.png", "portada.png", reencoded = false)
        }
        assertFalse(LinkPreviewFill.RefreshResult.of(outcome(downloaded)).imageFailed)

        val derived = LinkPreview(url, source = LinkPreviewSource.DERIVED).apply { declaredImageURL = "https://r5.test/portada.png" }
        assertEquals(LinkPreviewFill.RefreshResult(changed = false, unread = true, hasStoredImage = true), LinkPreviewFill.RefreshResult.of(outcome(derived)))

        val gone = LinkPreviewFill.RefreshResult.of(outcome(null, item = null, skipped = "deleted"))
        assertTrue(gone.deleted)
        assertFalse(gone.hasStoredImage)
        assertTrue(LinkPreviewFill.RefreshResult.of(outcome(noImage, changes = 2, skipped = null)).changed)
    }
}
