package dev.libreta.sync

import dev.libreta.core.allFolders
import dev.libreta.core.createFolder
import dev.libreta.core.createNotebook
import dev.libreta.core.elements
import dev.libreta.core.moveNotebook
import dev.libreta.core.notebook
import dev.libreta.core.pages
import dev.mochila.sync.SyncMemoryTransport
import dev.mochila.sync.SyncMessage
import dev.mochila.sync.SyncReceiptOutcome
import dev.mochila.sync.SyncSessionSummary
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files

/** Swift twin `LibretaSyncScopeExitTests` (review round 2 blockers). */
class LibretaSyncScopeExitTest {
    private val root: File = Files.createTempDirectory("libreta-sync-exit").toFile()
    private val open = ArrayList<SyncLibrary>()

    @After fun tearDown() {
        open.forEach { it.close() }
        root.deleteRecursively()
    }

    private fun lib(name: String) = SyncLibrary(name, root).also { open += it }

    private fun run(a: SyncLibrary, b: SyncLibrary): Pair<SyncSessionSummary, SyncSessionSummary> = runBlocking {
        val (ta, tb) = SyncMemoryTransport.pair(a.pin, b.pin)
        coroutineScope {
            val ra = async { a.service.round(ta, a.pin) }
            val rb = async { b.service.round(tb, b.pin) }
            ra.await() to rb.await()
        }
    }

    @Test fun aNotebookMovedOutOfASharedFolderIsDetachedOnThePeer() {
        val a = lib("a")
        val b = lib("b")
        a.service.trust(b.peer)
        b.service.trust(a.peer)
        val f = a.store.createFolder("Facultad")
        val n = a.store.createNotebook(title = "Álgebra", folderId = f.id)
        a.addStroke(n)
        a.service.propose(b.pin, listOf(a.service.rootOfFolder(f.id)))
        b.service.approve(a.pin)
        run(a, b)
        val nb = b.notebooks("Álgebra").single()
        assertNotNull(b.store.notebook(nb.id)?.folderId)

        a.store.moveNotebook(n.id, null)
        val r1 = run(a, b)
        assertEquals(SyncSessionSummary.End.Done, r1.first.end)
        assertEquals(SyncSessionSummary.End.Done, r1.second.end)
        assertEquals("A sends a scope exit", listOf<SyncReceiptOutcome>(SyncReceiptOutcome.Committed), r1.first.sent.values.toList())
        val detached = b.store.notebook(nb.id)!!
        assertNull("B detaches its copy to the root", detached.folderId)
        assertNull("a scope exit never deletes", detached.deletedAt)
        assertEquals(1, b.elementCount(nb))

        b.addStroke(nb, x = 90.0)
        a.addStroke(n, x = 120.0)
        for ((x, y) in listOf(b to a, a to b)) {
            val r = run(x, y)
            assertEquals(SyncSessionSummary.End.Done, r.first.end)
            assertEquals(SyncSessionSummary.End.Done, r.second.end)
            assertTrue("${r.first.sent} ${r.second.sent}", r.first.sent.isEmpty() && r.second.sent.isEmpty())
        }
        assertEquals(2, a.elementCount(n))
        assertEquals(2, b.elementCount(nb))
        assertTrue(b.service.engine.reviews().isEmpty())
    }

    /** Swift twin `testRelinkingADetachedNotebookKeepsThePeersDetachedEdits` (review fix 3). */
    @Test fun relinkingADetachedNotebookKeepsThePeersDetachedEdits() {
        val a = lib("a")
        val b = lib("b")
        a.service.trust(b.peer)
        b.service.trust(a.peer)
        val f = a.store.createFolder("Facultad")
        val n = a.store.createNotebook(title = "Álgebra", folderId = f.id)
        a.addStroke(n)
        a.service.propose(b.pin, listOf(a.service.rootOfFolder(f.id)))
        b.service.approve(a.pin)
        run(a, b)
        val nb = b.notebooks("Álgebra").single()
        a.store.moveNotebook(n.id, null)
        run(a, b)
        assertNull("detached on B", b.store.notebook(nb.id)?.folderId)

        b.addStroke(nb, x = 90.0)
        for ((x, y) in listOf(b to a, a to b)) {
            val r = run(x, y)
            assertTrue("detached edits stay local", r.first.sent.isEmpty() && r.second.sent.isEmpty())
        }
        a.store.moveNotebook(n.id, f.id)
        a.addStroke(n, x = 150.0)
        fun xs(l: SyncLibrary, notebook: dev.libreta.core.Notebook) =
            l.store.pages(notebook.id).flatMap { l.store.elements(it.id) }.map { Math.round(it.bounds.minX).toInt() }.sorted()
        for ((x, y) in listOf(a to b, b to a, a to b)) {
            val r = run(x, y)
            assertEquals(SyncSessionSummary.End.Done, r.first.end)
            assertEquals(SyncSessionSummary.End.Done, r.second.end)
        }
        val kept = xs(b, nb)
        assertTrue("B's detached edit is never overwritten: $kept", kept.any { Math.abs(it - 90) < 5 })
        assertTrue("nor merged silently: $kept", kept.none { Math.abs(it - 150) < 5 })

        // B puts its copy back in the shared folder: the divergent versions become a review, nothing is lost.
        val fb = b.store.allFolders().first { it.title == "Facultad" }
        b.store.moveNotebook(nb.id, fb.id)
        for ((x, y) in listOf(b to a, a to b, b to a)) run(x, y)
        assertTrue("the relink of divergent edits is a review", a.service.engine.reviews().size + b.service.engine.reviews().size > 0)
        val still = xs(b, nb)
        assertTrue("$still", still.any { Math.abs(it - 90) < 5 })
    }

    @Test fun threeDevicesWithDifferentScopesNeverLockThePair() {
        val a = lib("a")
        val b = lib("b")
        val c = lib("c")
        for ((x, y) in listOf(a to b, a to c, b to c)) { x.service.trust(y.peer); y.service.trust(x.peer) }
        val f = a.store.createFolder("Facultad")
        val inside = a.store.createNotebook(title = "Dentro", folderId = f.id)
        val n = a.store.createNotebook(title = "Suelta")
        a.addStroke(n)
        fun share(roots: List<SyncMessage.SubscribeRoot>, x: SyncLibrary, y: SyncLibrary) {
            x.service.propose(y.pin, roots)
            y.service.approve(x.pin)
            assertEquals(SyncSessionSummary.End.Done, run(x, y).first.end)
        }
        share(listOf(a.service.libraryRoot()), a, c)
        share(listOf(c.service.libraryRoot()), c, b)
        share(listOf(a.service.rootOfFolder(f.id)), a, b)
        val nb = b.notebooks("Suelta").single()
        val fb = b.store.allFolders().first { it.title == "Facultad" }
        b.store.moveNotebook(nb.id, fb.id)
        a.addStroke(inside, x = 60.0)
        for ((x, y) in listOf(a to b, b to a)) {
            val r = run(x, y)
            assertEquals("never UNAUTHORIZED", SyncSessionSummary.End.Done, r.first.end)
            assertEquals(SyncSessionSummary.End.Done, r.second.end)
        }
        assertEquals("the rest of the shared folder still syncs", 1, b.elementCount(b.notebooks("Dentro").single()))
    }
}
