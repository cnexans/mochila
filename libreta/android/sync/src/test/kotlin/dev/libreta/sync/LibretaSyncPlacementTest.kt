package dev.libreta.sync

import dev.libreta.core.Folder
import dev.libreta.core.LibretaClock
import dev.libreta.core.LibretaStore
import dev.libreta.core.allFolders
import dev.libreta.core.createFolder
import dev.libreta.core.createNotebook
import dev.libreta.core.folder
import dev.libreta.core.moveFolder
import dev.libreta.core.moveNotebook
import dev.libreta.core.notebook
import dev.libreta.core.restoreNotebook
import dev.libreta.core.runMaintenance
import dev.libreta.core.trashFolder
import dev.libreta.core.JsonValue
import dev.libreta.core.SyncDocumentKind
import dev.mochila.sync.SqlSyncStore
import dev.mochila.sync.SyncGrantState
import dev.mochila.sync.SyncHeadKind
import dev.mochila.sync.SyncVisibility
import dev.mochila.sync.WireUuid
import dev.mochila.sync.SyncMemoryTransport
import dev.mochila.sync.SyncMessage
import dev.mochila.sync.SyncReceiptOutcome
import dev.mochila.sync.SyncSessionSummary
import java.io.File
import java.nio.file.Files
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Folder placement across a sync (WIRE.md «Libreta documents»), Swift twin `LibretaSyncPlacementTests`: recursive folder
 * grants keep the hierarchy, a parent that has not arrived is waited for instead of created as a placeholder, a move to
 * the library root propagates in a library grant, and a remote folder delete trashes only that folder.
 */
class LibretaSyncPlacementTest {
    private val root: File = Files.createTempDirectory("libreta-sync-placement").toFile()
    private val open = ArrayList<SyncLibrary>()

    @After fun tearDown() {
        open.forEach { it.close() }
        root.deleteRecursively()
    }

    private fun lib(name: String, clock: LibretaClock = LibretaClock.system) = SyncLibrary(name, root, clock = clock).also { open += it }

    private fun pair(a: SyncLibrary, b: SyncLibrary) {
        a.service.trust(b.peer)
        b.service.trust(a.peer)
    }

    private fun session(a: SyncLibrary, b: SyncLibrary): Pair<SyncSessionSummary, SyncSessionSummary> = runBlocking {
        val (ta, tb) = SyncMemoryTransport.pair(a.pin, b.pin)
        coroutineScope {
            val ra = async { a.service.round(ta, a.pin) }
            val rb = async { b.service.round(tb, b.pin) }
            ra.await() to rb.await()
        }
    }

    /** One session that must end cleanly with every plan committed. */
    private fun run(a: SyncLibrary, b: SyncLibrary): Pair<SyncSessionSummary, SyncSessionSummary> {
        val (x, y) = session(a, b)
        assertEquals(SyncSessionSummary.End.Done, x.end)
        assertEquals(SyncSessionSummary.End.Done, y.end)
        for (o in x.sent.values + x.received.values + y.sent.values + y.received.values) {
            assertEquals("no conflict or rejection", SyncReceiptOutcome.Committed, o)
        }
        return x to y
    }

    private fun share(roots: List<SyncMessage.SubscribeRoot>, from: SyncLibrary, to: SyncLibrary) {
        from.service.propose(to.pin, roots)
        to.service.approve(from.pin)
        run(from, to)
        assertEquals(SyncGrantState.ACTIVE, from.grantState(to))
    }

    private fun folder(lib: SyncLibrary, title: String): Folder? = lib.store.allFolders().firstOrNull { it.title == title && it.deletedAt == null }

    /**
     * The app builds [LibretaSyncAdapter] directly (SyncServices.openAdapter) and never sets `scope`: export must still
     * widen visibility with the active grants read from the library, so a notebook in a granted folder keeps its
     * `folderId` and a subfolder its `parentId` (regression: both exported null in the apps). Swift twin
     * `testAdapterBuiltLikeTheAppsWidensWithActiveGrants`.
     */
    @Test fun adapterBuiltLikeTheAppWidensWithActiveGrants() {
        val a = lib("a")
        val b = lib("b")
        pair(a, b)
        val f = a.store.createFolder("Facultad")
        val g = a.store.createFolder("Física", f.id)
        val n = a.store.createNotebook(title = "Óptica", folderId = g.id)
        share(listOf(a.service.rootOfFolder(f.id)), a, b)

        val sql = LibretaSyncSql(a.store)
        val app = LibretaSyncAdapter(a.store, sql, SyncStoreIdMap(SqlSyncStore(sql)))
        assertNull("the app never sets it", app.scope)
        app.enable()
        fun rootField(doc: WireUuid, key: String): String? {
            val r = app.export(doc, WireUuid.random(), emptyList(), WireUuid.random(), SyncVisibility(setOf(doc)))
            return JsonValue.parse(r.records.getValue(r.manifest.records.first { it.id == doc }.hash))[key]?.stringValue
        }
        val ex = a.service.adapter.exporter
        val fl = ex.logical(SyncDocumentKind.FOLDER, f.id)
        val gl = ex.logical(SyncDocumentKind.FOLDER, g.id)
        val nl = ex.logical(SyncDocumentKind.NOTEBOOK, n.id)
        assertEquals(gl.value, rootField(nl, "folderId"))
        assertEquals(fl.value, rootField(gl, "parentId"))
        assertNull("the granted folder's own parent (the library) stays redacted", rootField(fl, "parentId"))
        assertEquals(a.service.scopeDocuments(), app.grantScope())

        a.store.moveNotebook(n.id, f.id)
        run(a, b)
        assertEquals(folder(b, "Facultad")?.id, b.notebooks("Óptica").first().folderId)
    }

    /** Swift twin `testMovingOutOfASharedFolderSendsAScopeExit`. */
    @Test fun movingOutOfASharedFolderSendsAScopeExit() {
        val a = lib("a")
        val b = lib("b")
        pair(a, b)
        val f = a.store.createFolder("Compartida")
        val g = a.store.createFolder("Sub", f.id)
        val n = a.store.createNotebook(title = "Sale", folderId = f.id)
        val m = a.store.createNotebook(title = "Dentro de Sub", folderId = g.id)
        a.store.createNotebook(title = "Vuelve", folderId = f.id)
        a.addStroke(n)
        share(listOf(a.service.rootOfFolder(f.id)), a, b)
        val fb = folder(b, "Compartida")!!
        val gb = folder(b, "Sub")!!
        val nb = b.notebooks("Sale").first()
        assertEquals(fb.id, nb.folderId)

        a.store.moveNotebook(n.id, null)
        run(a, b)
        val doc = a.service.adapter.exporter.logical(SyncDocumentKind.NOTEBOOK, n.id)
        assertEquals(SyncHeadKind.EXIT, a.service.engine.heads(doc).first().kind)
        assertEquals(SyncHeadKind.EXIT, b.service.engine.heads(doc).first().kind)
        assertNull("an exit never trashes", b.store.notebook(nb.id)?.deletedAt)
        assertNull("no longer shown inside the shared folder", b.store.notebook(nb.id)?.folderId)
        assertEquals(1, b.elementCount(nb))

        a.addStroke(n, x = 60.0)
        b.addStroke(nb, x = 90.0)
        repeat(2) {
            val (x, y) = run(a, b)
            assertTrue("edits after the exit stay local", x.sent.isEmpty() && y.sent.isEmpty())
        }
        assertEquals(2, a.elementCount(n))
        assertEquals(2, b.elementCount(nb))

        a.store.moveFolder(g.id, null)
        run(a, b)
        assertNull(b.store.folder(gb.id)?.deletedAt)
        assertNull(b.store.folder(gb.id)?.parentId)
        assertEquals(gb.id, b.notebooks("Dentro de Sub").first().folderId)
        assertEquals(g.id, a.store.notebook(m.id)?.folderId)

        val vb = b.notebooks("Vuelve").first()
        b.store.moveNotebook(vb.id, null)
        run(b, a)
        val va = a.notebooks("Vuelve").first()
        assertNull(va.deletedAt)
        assertNull(va.folderId)
        assertTrue(a.service.engine.reviews().isEmpty() && b.service.engine.reviews().isEmpty())
        assertEquals("ok", a.store.integrityCheck())
        assertEquals("ok", b.store.integrityCheck())
    }

    /** F-095, Swift twin `testConcurrentCycleFormingFolderMovesConverge`. */
    @Test fun concurrentCycleFormingFolderMovesConverge() {
        val a = lib("a")
        val b = lib("b")
        pair(a, b)
        val p = a.store.createFolder("Padre")
        val x = a.store.createFolder("X", p.id)
        val y = a.store.createFolder("Y", p.id)
        share(listOf(a.service.rootOfFolder(p.id)), a, b)
        val xb = folder(b, "X")!!
        val yb = folder(b, "Y")!!
        val pb = folder(b, "Padre")!!

        a.store.moveFolder(x.id, y.id)
        b.store.moveFolder(yb.id, xb.id)
        repeat(2) { run(a, b) }
        val (l1, l2) = run(a, b)
        assertTrue("converged", l1.sent.isEmpty() && l2.sent.isEmpty())
        assertEquals(p.id, a.store.folder(x.id)?.parentId)
        assertEquals(p.id, a.store.folder(y.id)?.parentId)
        assertEquals(pb.id, b.store.folder(xb.id)?.parentId)
        assertEquals(pb.id, b.store.folder(yb.id)?.parentId)
        assertTrue(a.service.engine.reviews().isEmpty() && b.service.engine.reviews().isEmpty())
        assertEquals("ok", a.store.integrityCheck())
        assertEquals("ok", b.store.integrityCheck())
    }

    @Test fun recursiveFolderGrantKeepsPlacement() {
        val a = lib("a")
        val b = lib("b")
        val c = lib("c")
        pair(a, b)
        pair(a, c)
        val f = a.store.createFolder("Facultad")
        val g = a.store.createFolder("Física", f.id)
        val n1 = a.store.createNotebook(title = "Álgebra", folderId = f.id)
        val n2 = a.store.createNotebook(title = "Óptica", folderId = g.id)
        a.addStroke(n2)
        a.store.createNotebook(title = "Privada")

        // N2 alone with C first: captured with its folder redacted.
        share(listOf(a.service.rootOfNotebook(n2.id)), a, c)
        assertNull(c.notebooks("Óptica").first().folderId)
        assertTrue("no placeholder for a redacted folder", c.store.allFolders().isEmpty())

        share(listOf(a.service.rootOfFolder(f.id)), a, b)
        val fb = folder(b, "Facultad")!!
        val gb = folder(b, "Física")!!
        assertNull("the granted folder's own parent is redacted: root", fb.parentId)
        assertEquals(fb.id, gb.parentId)
        assertEquals(fb.id, b.notebooks("Álgebra").first().folderId)
        val n2b = b.notebooks("Óptica").first()
        assertEquals(gb.id, n2b.folderId)
        assertEquals(1, b.elementCount(n2b))
        assertTrue(b.notebooks("Privada").isEmpty())
        assertEquals("no placeholder folders", 2, b.store.allFolders().size)

        b.addStroke(n2b, x = 90.0)
        run(b, a)
        assertEquals(2, a.elementCount(n2))
        assertEquals(g.id, a.store.notebook(n2.id)?.folderId)
        assertEquals(f.id, a.store.notebook(n1.id)?.folderId)
        assertEquals(f.id, a.store.folder(g.id)?.parentId)
        val again = run(a, b)
        assertEquals(0L, again.first.bytesIn + again.first.bytesOut)
        run(a, c)
        assertEquals(2, c.elementCount(c.notebooks("Óptica").first()))
        assertTrue("a parent outside C's grant is never created as a placeholder", c.store.allFolders().isEmpty())
        assertNull(c.notebooks("Óptica").first().folderId)
    }

    @Test fun notebookWaitsForItsFolderWithoutPlaceholder() {
        val a = lib("a")
        val b = lib("b")
        val c = lib("c")
        pair(a, b)
        pair(a, c)
        val f = a.store.createFolder("Clases")
        val n = a.store.createNotebook(title = "Apuntes", folderId = f.id)
        share(listOf(a.service.rootOfFolder(f.id)), a, c)
        share(listOf(a.service.rootOfNotebook(n.id)), a, b)
        val nb = b.notebooks("Apuntes").first()
        assertNull(nb.folderId)
        assertTrue("no placeholder", b.store.allFolders().isEmpty())
        b.addStroke(nb)
        run(b, a)
        assertEquals("B's waiting placement never moved A's notebook", f.id, a.store.notebook(n.id)?.folderId)
        share(listOf(a.service.rootOfFolder(f.id)), a, b)
        val fb = folder(b, "Clases")!!
        assertEquals(fb.id, b.store.notebook(nb.id)?.folderId)
        assertTrue(b.service.engine.reviews().isEmpty())
        val again = run(b, a)
        assertEquals("adopting the folder is not a new edit", 0, again.first.sent.size)
        assertEquals(f.id, a.store.notebook(n.id)?.folderId)
    }

    @Test fun moveToRootPropagatesInLibraryGrant() {
        val a = lib("a")
        val b = lib("b")
        pair(a, b)
        val f = a.store.createFolder("Carpeta")
        val n = a.store.createNotebook(title = "Movida", folderId = f.id)
        val m = a.store.createNotebook(title = "Quieta", folderId = f.id)
        share(listOf(a.service.libraryRoot()), a, b)
        val fb = folder(b, "Carpeta")!!
        val nb = b.notebooks("Movida").first()
        assertEquals(fb.id, nb.folderId)

        a.store.moveNotebook(n.id, null)
        run(a, b)
        assertNull("the move to the root propagated", b.store.notebook(nb.id)?.folderId)
        assertEquals(fb.id, b.notebooks("Quieta").first().folderId)

        val mb = b.notebooks("Quieta").first()
        b.store.moveNotebook(mb.id, null)
        run(b, a)
        assertNull(a.store.notebook(m.id)?.folderId)
        val again = run(a, b)
        assertEquals(0L, again.first.bytesIn + again.first.bytesOut)
    }

    @Test fun remoteFolderDeleteSparesConcurrentWork() {
        val a = lib("a")
        val b = lib("b")
        pair(a, b)
        val f = a.store.createFolder("Compartida")
        val edited = a.store.createNotebook(title = "Editada", folderId = f.id)
        val plain = a.store.createNotebook(title = "Intacta", folderId = f.id)
        share(listOf(a.service.rootOfFolder(f.id)), a, b)
        val fb = folder(b, "Compartida")!!
        val local = b.store.createNotebook(title = "Solo B", folderId = fb.id)
        val editedB = b.notebooks("Editada").first()
        val plainB = b.notebooks("Intacta").first()
        b.addStroke(editedB)
        a.store.trashFolder(f.id)
        assertNotNull(a.store.notebook(edited.id)?.deletedAt)
        assertNotNull(a.store.notebook(plain.id)?.deletedAt)

        val (x, y) = session(a, b)
        assertEquals(SyncSessionSummary.End.Done, x.end)
        assertEquals(SyncSessionSummary.End.Done, y.end)
        assertNotNull("the folder itself is trashed", b.store.folder(fb.id)?.deletedAt)
        assertNotNull("a notebook the sender deleted, unchanged here, follows its own delete", b.store.notebook(plainB.id)?.deletedAt)
        assertNull("concurrent work is not trashed", b.store.notebook(editedB.id)?.deletedAt)
        assertEquals(1, b.elementCount(editedB))
        assertNull("never shared with the sender: kept", b.store.notebook(local.id)?.deletedAt)
        assertNull("moved out of the trashed folder", b.store.notebook(local.id)?.folderId)
        assertEquals("ok", b.store.integrityCheck())
    }

    /**
     * A peer's restore of a notebook whose folder is in the local trash (redacted on that peer, so the restore names no
     * folder) revives it at the root, never inside the trashed folder: the folder's purge 30 days later keeps the live
     * notebook and sends no delete back. Twin of Swift `testRestoreFromPeerOutOfATrashedFolderSurvivesThePurge`.
     */
    @Test fun restoreFromPeerOutOfATrashedFolderSurvivesThePurge() {
        val skew = AtomicLong(0)
        val a = lib("a", LibretaClock { System.currentTimeMillis() + skew.get() })
        val b = lib("b")
        pair(a, b)
        val f = a.store.createFolder("Archivo")
        val n = a.store.createNotebook(title = "Recuperada", folderId = f.id)
        a.addStroke(n)
        share(listOf(a.service.rootOfNotebook(n.id)), a, b)
        val nb = b.notebooks("Recuperada").first()

        a.store.trashFolder(f.id)
        run(a, b)
        assertNotNull("the folder's trash reached B as the notebook's delete", b.store.notebook(nb.id)?.deletedAt)
        b.store.restoreNotebook(nb.id)
        run(b, a)

        val back = a.store.notebook(n.id)!!
        assertNull("the peer's restore revives the notebook", back.deletedAt)
        assertNull("never live inside a trashed folder: at the root, like a local restore", back.folderId)
        assertNotNull("the folder stays in the trash", a.store.folder(f.id)?.deletedAt)

        skew.addAndGet((LibretaStore.TRASH_RETENTION_DAYS + 1) * 86_400_000L)
        val report = a.store.runMaintenance()
        assertEquals(1, report.purgedFolders)
        assertNull(a.store.folder(f.id))
        val kept = a.store.notebook(n.id)
        assertNotNull("the purge keeps the live notebook", kept)
        assertNull(kept!!.deletedAt)
        assertEquals(1, a.elementCount(back))
        run(a, b)
        assertNull("no delete is sent back", b.store.notebook(nb.id)?.deletedAt)
        assertEquals("ok", a.store.integrityCheck())
    }
}
