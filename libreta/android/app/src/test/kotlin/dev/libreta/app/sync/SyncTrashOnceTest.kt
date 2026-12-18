package dev.libreta.app.sync

import dev.libreta.app.TrashPages
import dev.libreta.core.CoverSpec
import dev.libreta.core.Folder
import dev.libreta.core.Notebook
import dev.libreta.core.PaperSpec
import dev.libreta.core.TrashContents
import dev.mochila.sync.FakeSyncService
import dev.mochila.sync.FakeSyncService.Scenario
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * A synchronized deletion is listed once in the Papelera, in the sync section; «Vaciar Papelera» keeps it for the sync
 * retention (review fix 3; Apple `LibraryModelTests.testSynchronizedDeletionsAreListedOnceAndSurviveEmptyTrash`).
 */
class SyncTrashOnceTest {
    private val saved = SyncServices.wireId

    @After
    fun restore() { SyncServices.wireId = saved }

    private fun notebook(id: String) = Notebook(id, null, id, CoverSpec.default, PaperSpec.default, false, "a0", 1, 1, null, 2, null)

    @Test
    fun synchronizedDeletionsAreHiddenFromTheLocalRows() {
        val trash = TrashContents(listOf(Folder("f", null, "Carpeta", "a0", 1, 1, 2)), listOf(notebook("synced"), notebook("local")), emptyList())
        SyncServices.wireId = { if (it == "synced" || it == "f") FakeSyncService.uuid(12) else null }
        val keep = SyncServices.syncTrashed(trash, FakeSyncService.state(Scenario.TRASH, "libreta"))
        assertEquals(setOf("synced", "f"), keep)
        val shown = TrashPages.hiding(trash, keep)
        assertEquals(listOf("local"), shown.notebooks.map { it.id })
        assertTrue(shown.folders.isEmpty())
        // Without consent, or with nothing in the sync trash, every local row shows.
        assertEquals(emptySet<String>(), SyncServices.syncTrashed(trash, FakeSyncService.state(Scenario.OFF, "libreta")))
        assertEquals(emptySet<String>(), SyncServices.syncTrashed(trash, FakeSyncService.state(Scenario.UP_TO_DATE, "libreta")))
        assertEquals(trash, TrashPages.hiding(trash, emptySet()))
    }
}
