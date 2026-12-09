package dev.lienzo.app

import android.app.Application
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.ViewModelStore
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.lienzo.core.Actor
import dev.lienzo.core.BatchStatus
import dev.lienzo.core.ItemKind
import dev.lienzo.core.ItemPatch
import dev.lienzo.core.LibraryLocation
import dev.lienzo.core.LienzoStore
import dev.lienzo.core.LinkPreviewer
import dev.lienzo.core.addLink
import dev.lienzo.core.batch
import dev.lienzo.core.batches
import dev.lienzo.core.createBoard
import dev.lienzo.core.editItem
import dev.lienzo.core.undoBatch
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.nio.file.Files

/**
 * Undoing the addition of a link or video undoes its preview too, from the overflow "Deshacer" or Activity: the
 * preview joins the card's batch when it arrives (and libraries from earlier builds, where it came in a batch of its
 * own, still undo as one step). Undo reports changes it had to skip, and errors reach the user in Spanish.
 */
@RunWith(AndroidJUnit4::class)
class LinkPreviewUndoTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val app = instrumentation.targetContext.applicationContext as Application
    private lateinit var dir: File
    private lateinit var location: LibraryLocation
    private lateinit var store: LienzoStore
    private val owner = ViewModelStore()

    /** Previews off (as in every UI test): cards stay placeholders. */
    private val offline = LinkPreviewer(isEnabled = false)

    @Before
    fun setUp() {
        dir = Files.createTempDirectory(app.cacheDir.toPath(), "lienzo-preview-").toFile()
        location = LibraryLocation(File(dir, "library"))
        store = LienzoStore(location)
    }

    @After
    fun tearDown() {
        instrumentation.runOnMainSync { owner.clear() }
        store.close()
        dir.deleteRecursively()
    }

    private fun viewModel(previewer: LinkPreviewer): LibraryViewModel {
        val factory = viewModelFactory { initializer { LibraryViewModel(app, location, previewer) } }
        lateinit var vm: LibraryViewModel
        instrumentation.runOnMainSync { vm = ViewModelProvider(owner, factory)[LibraryViewModel::class.java] }
        return vm
    }

    private suspend fun LibraryViewModel.until(what: String, timeoutMs: Long = 20_000, check: (LibraryState) -> Boolean): LibraryState =
        withTimeoutOrNull(timeoutMs) { state.first(check) } ?: throw AssertionError("timed out waiting for $what: ${state.value}")

    private suspend fun boardOpen(vm: LibraryViewModel): String {
        vm.createBoard("Enlaces")
        return vm.until("board") { it.board?.board?.title == "Enlaces" }.board!!.board.id
    }

    /**
     * A library from an earlier build, where a late preview came in its own batch: card in batch A, preview in batch
     * B; undoing A removes the card.
     */
    @Test
    fun undoingTheAddUndoesALatePreview() {
        val board = store.write(Actor.USER, "seed") { it.createBoard("Tablero").board }.value
        val add = store.write(Actor.USER, "nuevo enlace") { it.addLink(board.id, "https://example.com/a") }
        val link = add.value
        store.write(Actor.USER, ContentImport.PREVIEW_INTENT) { it.editItem(link.id, ItemPatch(title = "Ejemplo", summary = "Resumen")) }
        val addBatch = add.batch!!.id

        assertEquals(1, ContentImport.previewFollowUps(store, addBatch).size)
        val report = store.write(Actor.USER, "deshacer") { ContentImport.undo(it, addBatch) }.value
        assertTrue(report.conflicts.toString(), report.conflicts.isEmpty())
        assertNull(store.item(link.id))
        assertEquals(BatchStatus.UNDONE, store.batch(addBatch)!!.status)
    }

    /** A real edit after the add is still a conflict: the card stays and the skip is reported. */
    @Test
    fun editsByTheUserAreNotFoldedIntoTheAdd() {
        val board = store.write(Actor.USER, "seed") { it.createBoard("Tablero").board }.value
        val add = store.write(Actor.USER, "nuevo enlace") { it.addLink(board.id, "https://example.com/a") }
        val link = add.value
        store.write(Actor.USER, ContentImport.PREVIEW_INTENT) { it.editItem(link.id, ItemPatch(title = "Ejemplo")) }
        store.write(Actor.USER, "editar título") { it.editItem(link.id, ItemPatch(title = "Mi título")) }

        val report = store.write(Actor.USER, "deshacer") { ContentImport.undo(it, add.batch!!.id) }.value
        assertEquals(1, report.conflicts.size)
        assertEquals("Mi título", store.item(link.id)!!.content.title)
        // Undoing only the preview batch (from Activity) is unaffected by the add.
        assertTrue(ContentImport.previewFollowUps(store, store.batches(limit = 3).first { it.intent == ContentImport.PREVIEW_INTENT }.id).isEmpty())
    }

    @Test
    fun linkWhosePreviewArrivesLateIsUndoneFromTheOverflowMenu() = runBlocking<Unit> {
        val gate = GatedTransport(HttpFixtures.transport("github"))
        val vm = viewModel(LinkPreviewer(transport = gate))
        boardOpen(vm)
        vm.addLink("https://github.com/apple/swift-argument-parser", 0.0, 0.0)
        val card = vm.until("placeholder card") { s -> s.board?.items?.any { it.kind == ItemKind.LINK } == true }
            .board!!.items.single { it.kind == ItemKind.LINK }
        assertNull(card.content.title)

        gate.open()
        vm.until("preview") { s -> s.board?.items?.any { it.content.siteName == "GitHub" } == true && s.loadingPreviews.isEmpty() }
        // The preview joined the card's batch: nothing of its own.
        assertTrue(store.batches(limit = 10).none { it.intent == ContentImport.PREVIEW_INTENT || it.intent == LinkPreviewFill.INTENT })

        vm.undoLast()
        // The state is refreshed before the message is set.
        val after = vm.until("undo message") { it.message?.startsWith("Deshecho") == true }
        assertEquals("Deshecho", after.message)
        assertTrue(after.board!!.items.isEmpty())
        assertNull(store.item(card.id))
    }

    @Test
    fun linkWhosePreviewArrivesLateIsUndoneFromActivity() = runBlocking<Unit> {
        val gate = GatedTransport(HttpFixtures.transport("youtube"))
        val vm = viewModel(LinkPreviewer(transport = gate))
        boardOpen(vm)
        vm.addLink("https://www.youtube.com/watch?v=dQw4w9WgXcQ", 0.0, 0.0)
        vm.until("video card") { s -> s.board?.items?.any { it.kind == ItemKind.VIDEO } == true }
        gate.open()
        vm.until("preview") { s -> s.board?.items?.any { it.content.channel == "Rick Astley" } == true }

        val addBatch = store.batches(limit = 5).first { it.intent == "nuevo enlace" }
        vm.undoBatch(addBatch.id)
        val after = vm.until("undo message") { it.message?.startsWith("Lote deshecho") == true }
        assertEquals("Lote deshecho", after.message)
        assertTrue(after.board!!.items.isEmpty())
    }

    /** "Deshacer" no longer says "Deshecho" when it had to leave something as it was. */
    @Test
    fun undoLastReportsChangesItSkipped() = runBlocking<Unit> {
        val vm = viewModel(offline)
        boardOpen(vm)
        vm.addNoteNear("Primera versión", 0.0, 0.0)
        val note = vm.until("note") { s -> s.board?.items?.size == 1 }.board!!.items.single()
        // Edited elsewhere afterwards (the share sheet, another window): not one of this session's batches.
        store.write(Actor.USER, "editar nota") { it.editItem(note.id, ItemPatch(text = "Segunda versión")) }

        vm.undoLast()
        val after = vm.until("undo message") { it.message?.startsWith("Deshecho") == true }
        assertEquals("Deshecho · 1 cambio omitido (editados después)", after.message)
        assertEquals("Segunda versión", store.item(note.id)!!.content.text)
    }

    @Test
    fun errorsAreShownInSpanish() = runBlocking<Unit> {
        val vm = viewModel(offline)
        boardOpen(vm)
        vm.createBoard("Ideas/2025")
        assertEquals(
            "No se pudo crear el tablero: el título de un tablero no puede contener «/»",
            vm.until("error") { it.message?.startsWith("No se pudo crear") == true }.message,
        )

        // Undone elsewhere (Activity of another window), then "Deshacer lote" from an older snackbar.
        vm.addNoteNear("Nota", 0.0, 0.0)
        vm.until("note") { s -> s.board?.items?.size == 1 }
        val batch = store.batches(limit = 5).first { it.intent == "nueva nota" }
        store.write(Actor.USER, "deshacer lote") { it.undoBatch(batch.id) }
        vm.undoBatch(batch.id)
        assertEquals(
            "No se pudo deshacer: ese lote ya estaba deshecho",
            vm.until("error") { it.message?.startsWith("No se pudo deshacer") == true }.message,
        )
        // The overflow "Deshacer" skips that batch (already undone) and undoes the one before it: the board.
        vm.undoLast()
        assertEquals("Deshecho", vm.until("undo") { it.message == "Deshecho" }.message)
        assertTrue(store.boards().isEmpty())
    }
}
