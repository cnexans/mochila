package dev.lienzo.app

import android.content.Intent
import android.net.Uri
import androidx.compose.ui.test.assertTextEquals
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.lienzo.core.Board
import dev.lienzo.core.ItemKind
import dev.lienzo.core.createBoard
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/**
 * CA15 share target: what Chrome and YouTube send with ACTION_SEND (simulated intents) becomes a link /
 * video card in the board chosen in the "Guardar en Lienzo" sheet; images become image cards.
 */
@RunWith(AndroidJUnit4::class)
class ShareTest {
    private lateinit var inbox: Board
    private lateinit var reading: Board

    @get:Rule(order = 0)
    val lib = TestLibrary { w ->
        inbox = w.createBoard("Bandeja").board
        reading = w.createBoard("Lecturas").board
    }

    @get:Rule(order = 1)
    val compose = createEmptyComposeRule()

    private val context get() = InstrumentationRegistry.getInstrumentation().targetContext

    private fun send(build: Intent.() -> Unit): ActivityScenario<ShareActivity> =
        ActivityScenario.launch(Intent(context, ShareActivity::class.java).apply(build))

    private fun waitFor(tag: String) =
        compose.waitUntil(10_000) { compose.onAllNodes(hasTestTag(tag)).fetchSemanticsNodes().isNotEmpty() }

    private fun chooseBoard(board: Board) {
        waitFor("share.board.open")
        compose.onNodeWithTag("share.board.open").performClick()
        waitFor("share.board.${board.id}")
        compose.onNodeWithTag("share.board.${board.id}").performClick()
    }

    @Test
    fun chromeSharesAPageAsALinkCard() {
        send {
            action = Intent.ACTION_SEND
            type = "text/plain"
            putExtra(Intent.EXTRA_TEXT, "https://example.com/articulo")
            putExtra(Intent.EXTRA_SUBJECT, "Un artículo interesante")
        }.use {
            waitFor("share.sheet")
            chooseBoard(reading)
            compose.onNodeWithTag("share.save").performClick()
            val card = lib.eventually(what = "link card") { s -> s.items(reading.id).firstOrNull() }
            assertEquals(ItemKind.LINK, card.kind)
            assertEquals("https://example.com/articulo", card.content.url)
            assertEquals("Un artículo interesante", card.content.title)
            assertTrue(lib.items(inbox.id).isEmpty())
            assertEquals(reading.id, LibraryConfig.lastBoard(context, lib.location))
        }
    }

    @Test
    fun sheetRestoredAfterProcessDeathStillLoadsAndSaves() {
        send {
            action = Intent.ACTION_SEND
            type = "text/plain"
            putExtra(Intent.EXTRA_TEXT, "https://example.com/despues")
        }.use { scenario ->
            waitFor("share.board.open")
            // Process death while the sheet is open: Android later restores the activity (savedInstanceState set)
            // with a brand-new view model. Clearing the store before recreating reproduces exactly that.
            scenario.onActivity { it.viewModelStore.clear() }
            scenario.recreate()
            var restored: ShareViewModel? = null
            scenario.onActivity { restored = it.share }
            compose.waitUntil(10_000) { restored?.state?.value?.let { !it.loading && it.boards.isNotEmpty() } == true }
            chooseBoard(reading)
            compose.onNodeWithTag("share.save").performClick()
            val card = lib.eventually(what = "link card after restore") { s -> s.items(reading.id).firstOrNull() }
            assertEquals("https://example.com/despues", card.content.url)
        }
    }

    @Test
    fun youTubeSharesAVideoCard() {
        send {
            action = Intent.ACTION_SEND
            type = "text/plain"
            putExtra(Intent.EXTRA_TEXT, "https://youtu.be/dQw4w9WgXcQ?si=xyz")
            putExtra(Intent.EXTRA_SUBJECT, "Watch \"Never Gonna Give You Up\" on YouTube")
        }.use {
            waitFor("share.sheet")
            compose.onNodeWithTag("share.save").performClick()
            // Default board: the first one (no board opened yet in this library).
            val card = lib.eventually(what = "video card") { s -> s.items(inbox.id).firstOrNull() }
            assertEquals(ItemKind.VIDEO, card.kind)
            assertEquals("dQw4w9WgXcQ", card.content.videoId)
            assertEquals("Never Gonna Give You Up", card.content.title)
        }
    }

    @Test
    fun sharedImagesBecomeImageCards() {
        val a = Uri.fromFile(TestLibrary.pngFile("compartida-1.png", 80, 40))
        val b = Uri.fromFile(TestLibrary.pngFile("compartida-2.png", 40, 40))
        send {
            action = Intent.ACTION_SEND_MULTIPLE
            type = "image/png"
            putParcelableArrayListExtra(Intent.EXTRA_STREAM, arrayListOf(a, b))
        }.use {
            waitFor("share.sheet")
            chooseBoard(reading)
            compose.onNodeWithTag("share.save").performClick()
            val images = lib.eventually(what = "image cards") { s -> s.items(reading.id).filter { it.kind == ItemKind.IMAGE }.takeIf { it.size == 2 } }
            for (i in images) assertNotNull(lib.store.asset(i.content.assetId!!))
            // Aspect ratio from the image: 80×40 → h = w / 2.
            val wide = images.first { lib.store.asset(it.content.assetId!!)!!.width == 80 }
            assertEquals(wide.w / 2, wide.h!!, 1.0)
        }
    }

    /**
     * More photos than fit in the app's heap at once (on the S26 Ultra a gallery share of 50/200 MP photos): each
     * is copied to the staging area and imported one at a time, so all of them are saved (holding them all in
     * memory used to fail with OutOfMemoryError and save nothing).
     */
    @Test
    fun sharingMorePhotosThanFitInTheHeapSavesThemAll() {
        val photoSize = 8 * 1024 * 1024
        val heap = Runtime.getRuntime().maxMemory()
        val count = (heap * 5 / 4 / photoSize).toInt() + 1
        val dir = java.io.File(lib.dir, "galeria").apply { mkdirs() }
        val random = kotlin.random.Random(15)
        val header = TestLibrary.png(64, 48).copyOf(33) // signature + IHDR: an image/png of 64×48
        val uris = ArrayList<Uri>()
        val chunk = ByteArray(1024 * 1024)
        repeat(count) { k ->
            val f = java.io.File(dir, "foto-$k.png")
            f.outputStream().buffered().use { out ->
                out.write(header)
                var left = photoSize - header.size
                while (left > 0) {
                    random.nextBytes(chunk)
                    val n = minOf(left, chunk.size)
                    out.write(chunk, 0, n)
                    left -= n
                }
            }
            uris += Uri.fromFile(f)
        }
        assertTrue("$count × 8 MB vs heap $heap", count.toLong() * photoSize > heap)
        send {
            action = Intent.ACTION_SEND_MULTIPLE
            type = "image/png"
            putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
        }.use {
            waitFor("share.sheet")
            chooseBoard(reading)
            compose.onNodeWithTag("share.save").performClick()
            val images = lib.eventually(timeoutMs = 240_000, what = "$count image cards") { s ->
                s.items(reading.id).filter { it.kind == ItemKind.IMAGE }.takeIf { it.size == count }
            }
            for (i in images) assertEquals(photoSize, lib.store.asset(i.content.assetId!!)!!.size)
            assertEquals(count, images.mapTo(HashSet()) { it.content.assetId }.size)
            // Nothing is left in the staging area.
            assertTrue(java.io.File(lib.location.root, ".staging").listFiles().orEmpty().none { it.name.startsWith(StagedFile.STAGING_PREFIX) })
        }
        dir.deleteRecursively()
    }

    /** A file that cannot be read, or is not an image, is reported in Spanish and nothing is saved. */
    @Test
    fun unreadableOrNonImageFilesReportASpanishError() {
        val text = java.io.File(lib.dir, "nota.png").apply { writeText("esto no es una imagen") }
        val missing = java.io.File(lib.dir, "borrada.png")
        send {
            action = Intent.ACTION_SEND_MULTIPLE
            type = "image/png"
            putParcelableArrayListExtra(Intent.EXTRA_STREAM, arrayListOf(Uri.fromFile(text)))
        }.use {
            waitFor("share.sheet")
            compose.onNodeWithTag("share.save").performClick()
            waitFor("share.error")
            compose.onNodeWithTag("share.error").assertTextEquals("No se pudo guardar: «nota.png» no es una imagen")
        }
        send {
            action = Intent.ACTION_SEND
            type = "image/png"
            putExtra(Intent.EXTRA_STREAM, Uri.fromFile(missing))
        }.use {
            waitFor("share.sheet")
            compose.onNodeWithTag("share.save").performClick()
            waitFor("share.error")
            compose.onNodeWithTag("share.error").assertTextEquals("No se pudo guardar: no se puede leer «borrada.png»")
        }
        assertTrue(lib.items(inbox.id).isEmpty())
        assertTrue(lib.store.assets().isEmpty())
    }

    @Test
    fun plainTextBecomesANote() {
        send {
            action = Intent.ACTION_SEND
            type = "text/plain"
            putExtra(Intent.EXTRA_TEXT, "Comprar pan y llamar a Ana")
        }.use {
            waitFor("share.sheet")
            compose.onNodeWithTag("share.save").performClick()
            val note = lib.eventually(what = "note") { s -> s.items(inbox.id).firstOrNull() }
            assertEquals(ItemKind.NOTE, note.kind)
            assertEquals("Comprar pan y llamar a Ana", note.content.text)
        }
    }
}

/** With an empty library the share sheet creates the "Guardados" board. */
@RunWith(AndroidJUnit4::class)
class ShareIntoEmptyLibraryTest {
    @get:Rule(order = 0)
    val lib = TestLibrary()

    @get:Rule(order = 1)
    val compose = createEmptyComposeRule()

    @Test
    fun createsTheGuardadosBoard() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        ActivityScenario.launch<ShareActivity>(
            Intent(context, ShareActivity::class.java).setAction(Intent.ACTION_SEND).setType("text/plain")
                .putExtra(Intent.EXTRA_TEXT, "https://example.org"),
        ).use {
            compose.waitUntil(10_000) { compose.onAllNodes(hasTestTag("share.newBoard")).fetchSemanticsNodes().isNotEmpty() }
            compose.onNodeWithTag("share.save").performClick()
            val board = lib.eventually(what = "board") { s -> s.boards().firstOrNull() }
            assertEquals(ShareViewModel.DEFAULT_BOARD, board.title)
            val link = lib.eventually(what = "link") { s -> s.items(board.id).firstOrNull() }
            assertEquals("https://example.org", link.content.url)
        }
    }
}
