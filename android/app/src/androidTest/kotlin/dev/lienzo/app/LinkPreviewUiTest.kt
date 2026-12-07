package dev.lienzo.app

import android.content.ClipData
import android.content.ClipboardManager
import android.net.Uri
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.longClick
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTouchInput
import androidx.test.ext.junit.runners.AndroidJUnit4
import dev.lienzo.core.Actor
import dev.lienzo.core.Board
import dev.lienzo.core.HttpRequest
import dev.lienzo.core.HttpResponse
import dev.lienzo.core.HttpTransport
import dev.lienzo.core.Item
import dev.lienzo.core.LibraryLocation
import dev.lienzo.core.LienzoStore
import dev.lienzo.core.LinkPreviewer
import dev.lienzo.core.Placement
import dev.lienzo.core.addLink
import dev.lienzo.core.batches
import dev.lienzo.core.createBoard
import dev.lienzo.core.exportArchive
import dev.lienzo.core.fillLinkPreviews
import dev.lienzo.core.writeArchive
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.ExternalResource
import org.junit.runner.RunWith
import java.io.File

/** Shared helpers of the CA19 UI tests. */
private class CardChecks(private val compose: androidx.compose.ui.test.junit4.ComposeTestRule) {
    fun waitFor(tag: String, timeout: Long = 30_000) =
        compose.waitUntil(timeout) { compose.onAllNodes(hasTestTag(tag)).fetchSemanticsNodes().isNotEmpty() }

    fun waitGone(tag: String, timeout: Long = 30_000) =
        compose.waitUntil(timeout) { compose.onAllNodes(hasTestTag(tag)).fetchSemanticsNodes().isEmpty() }

    fun has(tag: String) = compose.onAllNodes(hasTestTag(tag)).fetchSemanticsNodes().isNotEmpty()

    fun text(tag: String): String = compose.onNodeWithTag(tag).fetchSemanticsNode().config
        .getOrElse(SemanticsProperties.Text) { emptyList() }.joinToString { it.text }

    fun waitForText(tag: String, expected: String, timeout: Long = 30_000) = compose.waitUntil(timeout) {
        runCatching { has(tag) && text(tag) == expected }.getOrDefault(false)
    }

    fun <T : Any> eventually(store: LienzoStore, what: String, timeoutMs: Long = 30_000, check: (LienzoStore) -> T?): T {
        var result: T? = null
        try {
            compose.waitUntil(timeoutMs) { result = runCatching { check(store) }.getOrNull(); result != null }
        } catch (e: androidx.compose.ui.test.ComposeTimeoutException) {
            throw AssertionError("timed out waiting for $what", e)
        }
        return result!!
    }
}

/** Requests go to [base], which a test may swap (held back by a [GatedTransport]) before acting. */
private class SwitchTransport(@Volatile var base: HttpTransport) : HttpTransport {
    override fun send(request: HttpRequest): HttpResponse = base.send(request)
}

/**
 * CA19 on the Android canvas: a link pasted or added from the new-card sheet appears at once with a loading state,
 * then draws its preview from the asset store (image, title and site; site icon next to the title without an image;
 * a PDF's first page with a badge; a derived title for a bot-blocked page), and "Actualizar vista previa" in the
 * long-press menu replaces it. Recorded HTTP only; the cards may not load images from the web (previews off).
 */
@RunWith(AndroidJUnit4::class)
class LinkPreviewUiTest {
    private lateinit var board: Board
    private lateinit var old: String
    private val transport = SwitchTransport(HttpFixtures.transport("github", "youtube", "arxiv", "wikipedia", "amazon"))

    @get:Rule(order = 0)
    val lib = TestLibrary { w ->
        board = w.createBoard("Enlaces").board
        old = w.addLink(board.id, "https://github.com/apple/swift-argument-parser", "Título viejo", placement = Placement.At(0.0, 0.0)).id
    }

    /** The app's previewer replays the recorded exchanges (set before the activity starts; [TestLibrary] resets it). */
    @get:Rule(order = 1)
    val previews = object : ExternalResource() {
        override fun before() {
            LibraryConfig.previewerOverride = LinkPreviewer(transport = transport)
        }
    }

    @get:Rule(order = 2)
    val compose = createAndroidComposeRule<MainActivity>()

    private val checks by lazy { CardChecks(compose) }

    private fun newCards(): List<Item> = lib.items(board.id).filter { it.id != old }

    private fun addFromTheSheet(url: String): Item {
        checks.waitFor("card.$old")
        compose.onNodeWithTag("fab.newCard").performClick()
        compose.onNodeWithTag("newCard.link").performClick()
        compose.onNodeWithTag("prompt.field").performTextInput(url)
        compose.onNodeWithTag("prompt.confirm").performClick()
        return checks.eventually(lib.store, "new card") { newCards().singleOrNull() }
    }

    @Test
    fun pastedLinkAppearsAtOnceThenDrawsItsStoredImageAndTitle() {
        val gate = GatedTransport(transport.base)
        transport.base = gate
        checks.waitFor("card.$old")
        compose.runOnUiThread {
            compose.activity.getSystemService(ClipboardManager::class.java)
                .setPrimaryClip(ClipData.newPlainText("enlace", "https://github.com/apple/swift-argument-parser"))
        }
        compose.onNodeWithTag("fab.newCard").performClick()
        compose.onNodeWithTag("newCard.paste").performClick()
        val card = checks.eventually(lib.store, "pasted card") { newCards().singleOrNull() }

        // Placeholder: the card is there before any byte arrived, loading, titled with its URL.
        checks.waitFor("card.${card.id}.previewLoading")
        assertEquals("github.com/apple/swift-argument-parser", checks.text("card.${card.id}.title"))

        gate.open()
        checks.waitFor("card.${card.id}.previewImage")
        checks.waitForText("card.${card.id}.title", "GitHub - apple/swift-argument-parser: Straightforward, type-safe argument parsing for Swift")
        checks.waitGone("card.${card.id}.previewLoading")
        assertTrue(compose.onAllNodes(hasText("GitHub · github.com")).fetchSemanticsNodes().isNotEmpty())
        assertNotNull(lib.store.item(card.id)!!.content.imageAssetId)
    }

    @Test
    fun videoDrawsItsStoredThumbnailAndChannel() {
        val card = addFromTheSheet("https://www.youtube.com/watch?v=dQw4w9WgXcQ")
        checks.waitFor("card.${card.id}.previewImage")
        checks.waitForText("card.${card.id}.title", "Rick Astley - Never Gonna Give You Up (Official Video) (4K Remaster)")
        assertTrue(compose.onAllNodes(hasText("YouTube · Rick Astley")).fetchSemanticsNodes().isNotEmpty())
    }

    @Test
    fun pdfDrawsItsFirstPageWithABadge() {
        val card = addFromTheSheet("https://arxiv.org/pdf/2306.00001")
        checks.waitFor("card.${card.id}.previewImage", 60_000)
        checks.waitFor("card.${card.id}.pdfBadge")
        checks.waitForText(
            "card.${card.id}.title",
            "TinyissimoYOLO: A Quantized, Low-Memory Footprint, TinyML Object Detection Network for Low Power Microcontrollers",
        )
    }

    @Test
    fun pageWithoutImageDrawsTheSiteIconNextToItsTitle() {
        val card = addFromTheSheet("https://en.wikipedia.org/wiki/Local-first_software")
        checks.waitFor("card.${card.id}.siteIcon")
        checks.waitForText("card.${card.id}.title", "Local-first software - Wikipedia")
        assertTrue(!checks.has("card.${card.id}.previewImage"))
    }

    @Test
    fun botBlockedPageShowsADerivedTitleAndTheFavicon() {
        val card = addFromTheSheet("https://www.amazon.com/Apple-MacBook-13-inch-256GB-Storage/dp/B08N5WRWNW")
        checks.waitFor("card.${card.id}.siteIcon")
        checks.waitForText("card.${card.id}.title", "Apple MacBook 13 inch 256GB Storage · amazon.com")
    }

    @Test
    fun refreshFromTheLongPressMenuReplacesThePreview() {
        checks.waitFor("card.$old")
        assertEquals("Título viejo", checks.text("card.$old.title"))
        compose.onNodeWithTag("card.$old").performTouchInput { longClick() }
        checks.waitFor("menu.refreshPreview")
        compose.onNodeWithTag("menu.refreshPreview").performClick()
        checks.waitForText("card.$old.title", "GitHub - apple/swift-argument-parser: Straightforward, type-safe argument parsing for Swift")
        checks.waitFor("card.$old.previewImage")
        compose.waitUntil(10_000) { compose.onAllNodes(hasText("Vista previa actualizada")).fetchSemanticsNodes().isNotEmpty() }
        assertEquals(LinkPreviewFill.REFRESH_INTENT, lib.store.batches(limit = 1).single().intent)
    }
}

/**
 * CA19, offline: a `.lienzo` made elsewhere with previews (images and site icons in the asset store) imports into a
 * library with previews off and the cards draw them from the imported assets, not from the web.
 */
@RunWith(AndroidJUnit4::class)
class LinkPreviewOfflineUiTest {
    @get:Rule(order = 0)
    val lib = TestLibrary { w -> w.createBoard("Inicio") }

    @get:Rule(order = 1)
    val compose = createAndroidComposeRule<MainActivity>()

    private val checks by lazy { CardChecks(compose) }

    @Test
    fun importedPreviewsDrawOffline() {
        // Another library (another device) resolves the previews and exports the board.
        val elsewhere = LibraryLocation(File(lib.dir, "otra"))
        val file = File(lib.dir, "enlaces.lienzo")
        LienzoStore(elsewhere).use { s ->
            val r = s.write(Actor.USER, "pegar") { w ->
                val b = w.createBoard("Enlaces guardados").board
                listOf(
                    w.addLink(b.id, "https://github.com/apple/swift-argument-parser", placement = Placement.At(0.0, 0.0)).id,
                    w.addLink(b.id, "https://en.wikipedia.org/wiki/Local-first_software", placement = Placement.At(400.0, 0.0)).id,
                ) to b.id
            }
            runBlocking { s.fillLinkPreviews(r.value.first, Actor.USER, r.batch?.id, previewer = HttpFixtures.previewer("github", "wikipedia")) }
            file.outputStream().use { out -> s.writeArchive(s.exportArchive(r.value.second, includeAssetData = false), out) }
        }

        checks.waitFor("fab.newCard")
        compose.runOnUiThread { compose.activity.library.importArchive(Uri.fromFile(file)) }
        val board = checks.eventually(lib.store, "imported board") { s -> s.boards().firstOrNull { it.title == "Enlaces guardados" } }
        val cards = checks.eventually(lib.store, "imported cards") { s -> s.items(board.id).takeIf { it.size == 2 } }
        val article = cards.single { it.content.url!!.contains("github") }
        val wiki = cards.single { it.content.url!!.contains("wikipedia") }
        assertNotNull(article.content.imageAssetId)
        assertNotNull(wiki.content.iconAssetId)
        assertTrue("previews are off here", !LibraryConfig.remoteImages)

        checks.waitFor("card.${article.id}.previewImage")
        checks.waitFor("card.${wiki.id}.siteIcon")
        checks.waitForText("card.${article.id}.title", "GitHub - apple/swift-argument-parser: Straightforward, type-safe argument parsing for Swift")
    }
}
