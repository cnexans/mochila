package dev.libreta.sync

import dev.libreta.core.SyncDocumentKind
import dev.libreta.core.SyncStructure
import dev.libreta.core.notebookLinks
import dev.libreta.core.receiveArchive
import dev.libreta.core.receivedItems
import dev.libreta.core.syncGeneration
import dev.libreta.core.syncTypeID
import dev.mochila.sync.SyncGrantState
import dev.mochila.sync.SyncMemoryTransport
import dev.mochila.sync.SyncSessionSummary
import dev.mochila.sync.WireUuid
import java.io.File
import java.nio.file.Files
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Swift twin `LibretaSyncLecturasHandoffTests` (WIRE.md «Libreta documents», Lecturas handoffs). */
class LibretaSyncHandoffTest {
    private val root: File = Files.createTempDirectory("libreta-sync-handoff").toFile()
    private val open = ArrayList<SyncLibrary>()

    @After fun tearDown() {
        open.forEach { it.close() }
        root.deleteRecursively()
    }

    private fun lib(name: String) = SyncLibrary(name, root).also { open += it }

    private fun pair(a: SyncLibrary, b: SyncLibrary) {
        a.service.trust(b.peer)
        b.service.trust(a.peer)
    }

    private fun share(roots: List<dev.mochila.sync.SyncMessage.SubscribeRoot>, from: SyncLibrary, to: SyncLibrary) {
        from.service.propose(to.pin, roots)
        to.service.approve(from.pin)
        val (x, y) = runBlocking {
            val (ta, tb) = SyncMemoryTransport.pair(from.pin, to.pin)
            coroutineScope {
                val ra = async { from.service.round(ta, from.pin) }
                val rb = async { to.service.round(tb, to.pin) }
                ra.await() to rb.await()
            }
        }
        assertEquals(SyncSessionSummary.End.Done, x.end)
        assertEquals(SyncSessionSummary.End.Done, y.end)
        assertEquals(SyncGrantState.ACTIVE, from.grantState(to))
    }

    /**
     * RFC «Exclude partial Lecturas handoffs»: a receive from Lecturas is one write, so a capture sees the whole notebook
     * or nothing. The handoff state (`notebook_links`, `received_items`) stays on the device that received it.
     */
    @Test fun lecturasReceiveIsCapturedWholeAndLinksStayLocal() {
        val a = lib("a")
        val b = lib("b")
        pair(a, b)
        val archives = File(System.getProperty("libreta.conformance.dir"), "archives")
        val before = a.store.syncGeneration()
        val received = a.store.receiveArchive(File(archives, "lecturas-a.libreta"))
        assertEquals("one write, one generation", before + 1, a.store.syncGeneration())
        val doc = a.service.adapter.exporter.logical(SyncDocumentKind.NOTEBOOK, received.notebook.id)
        assertEquals("only the target notebook: no staging notebook", listOf(doc), a.service.adapter.changes(before).documents)
        val export = a.service.adapter.exporter.export(doc, WireUuid.random(), emptyList(), WireUuid.random(), null)
        assertEquals(received.appendedPageIds.size, export.manifest.records.count { it.type == SyncStructure.PAGE.syncTypeID })

        share(listOf(a.service.rootOfNotebook(received.notebook.id)), a, b)
        val title = received.notebook.title
        assertEquals(1, b.notebooks(title).size)
        assertTrue("the link to the book stays on the receiving device", b.store.notebookLinks().isEmpty())
        assertTrue(b.store.receivedItems().isEmpty())
        val second = b.store.receiveArchive(File(archives, "lecturas-b.libreta"))
        assertTrue(second.created)
        assertEquals(2, b.notebooks(title).size)
    }
}
