package dev.lienzo.sync

import dev.lienzo.core.Actor
import dev.lienzo.core.ItemPatch
import dev.lienzo.core.connect
import dev.lienzo.core.editItem
import dev.lienzo.core.ItemKind
import dev.lienzo.core.NewItem
import dev.lienzo.core.addItem
import dev.lienzo.core.createBoard
import dev.lienzo.core.deleteBoard
import dev.lienzo.core.moveBoard
import dev.mochila.sync.SyncDefaultCapacityEstimator
import dev.mochila.sync.SyncFixedFreeSpace
import dev.mochila.sync.SyncHeadKind
import dev.mochila.sync.SyncManifestCodec
import dev.mochila.sync.SyncMemoryTransport
import dev.mochila.sync.SyncMessage
import dev.mochila.sync.SyncReceiptOutcome
import dev.mochila.sync.SyncSession
import dev.mochila.sync.SyncSessionConfiguration
import dev.mochila.sync.SyncSessionContext
import dev.mochila.sync.SyncScopeProposal
import dev.mochila.sync.SyncScopeState
import dev.mochila.sync.SyncSessionEvent
import dev.mochila.sync.SyncSessionHooks
import dev.mochila.sync.SyncSessionSummary
import dev.mochila.sync.WireUuid
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** Twin of TreeChangeTests.swift: deletions inside a shared scope and moves between visible parents stay clean. */
class TreeChangeTest {
    private lateinit var a: SyncDevice
    private lateinit var b: SyncDevice

    @Before
    fun open() {
        a = SyncDevice("a")
        b = SyncDevice("b")
        a.trust(b)
        b.trust(a)
    }

    @After
    fun close() {
        a.close()
        b.close()
    }

    /** A session over a bare adapter, as the apps build it. */
    private fun appSession(d: SyncDevice, hooks: SyncSessionHooks = d.hooks, shared: Boolean = false): SyncSession {
        val adapter = if (shared) d.service.adapter else LienzoSyncAdapter(d.store).also { it.enable() }
        val config = SyncSessionConfiguration(LienzoSyncAdapter.APP_ID, adapter.adapterVersion, localPin = d.pin)
        return SyncSession(
            SyncSessionContext(config, d.service.engine, adapter, SyncDefaultCapacityEstimator(), SyncFixedFreeSpace(1L shl 40), hooks, d.service.stagingDirectory),
        )
    }

    private fun run(x: SyncDevice, y: SyncDevice, xHooks: SyncSessionHooks = x.hooks, shared: Boolean = false) = runBlocking {
        x.hooks.reset()
        y.hooks.reset()
        val (tx, ty) = SyncMemoryTransport.pair(x.pin, y.pin)
        val rx = async { appSession(x, xHooks, shared).run(tx) }
        val ry = async { appSession(y).run(ty) }
        rx.await() to ry.await()
    }

    private fun logical(d: SyncDevice, title: String): WireUuid {
        val board = d.store.boards(includeDeleted = true).first { it.title == title }
        return d.service.adapter.ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, board.id)
    }

    private fun live(d: SyncDevice) = d.store.boards().map { it.title }.toSet()

    private fun assertDone(label: String, s: Pair<SyncSessionSummary, SyncSessionSummary>) {
        assertEquals(label, SyncSessionSummary.End.Done, s.first.end)
        assertEquals(label, SyncSessionSummary.End.Done, s.second.end)
    }

    private fun assertClean(label: String) {
        for ((x, y) in listOf(a to b, b to a)) {
            val s = run(x, y)
            assertDone("$label ${x.name}→${y.name}", s)
            assertEquals("$label repeat", listOf(0L, 0L, 0L, 0L), listOf(s.first.bytesIn, s.first.bytesOut, s.second.bytesIn, s.second.bytesOut))
            assertEquals(label, emptyList<Any>(), x.hooks.planErrors + y.hooks.planErrors)
        }
    }

    private fun seed() {
        a.store.write(Actor.USER) { w ->
            val p = w.createBoard("P").board
            w.addItem(p.id, NewItem.note("en P"))
            val c = w.createBoard("C", p.id).board
            w.addItem(c.id, NewItem.note("en C"))
            val r = w.createBoard("R").board
            w.addItem(r.id, NewItem.note("en R"))
        }
    }

    private fun deleteOnA(title: String) {
        val id = a.store.boards().first { it.title == title }.id
        a.store.write(Actor.USER) { it.deleteBoard(id) }
    }

    private fun shareLibrary() = a.service.propose(b.pin, listOf(SyncMessage.SubscribeRoot(LienzoSyncAdapter.LIBRARY_ID, true)))

    /**
     * Exports made before a grant activates hide every other board, so a child's `parentId` is null then. The round
     * that activates the grant must export again with the new visibility even when the status screen read the change
     * feed between the activation and the capture; otherwise the child arrived detached (parent=null). Swift twin.
     */
    @Test
    fun childKeepsItsParentWhenTheStatusScreenReadsTheFeedBeforeTheCapture() {
        seed()
        run(a, b)
        a.service.propose(b.pin, listOf(SyncMessage.SubscribeRoot(logical(a, "P"), true)))
        val reading = object : SyncSessionHooks {
            override suspend fun decide(proposal: SyncScopeProposal) = a.hooks.decide(proposal)
            override fun event(event: SyncSessionEvent) {
                // The controller refreshes its status screen (and the pending count) when a grant activates.
                if (event is SyncSessionEvent.ScopeChanged && event.state == SyncScopeState.ACTIVE) {
                    a.service.adapter.changes(a.service.engine.generationCursor())
                }
                a.hooks.event(event)
            }
        }
        // One adapter for the status screen and the sessions, as SyncController holds it.
        assertDone("activation", run(a, b, reading, shared = true))
        assertEquals(setOf("P", "C"), live(b))
        assertEquals("the child keeps its parent", b.local(logical(a, "P")), b.store.board(b.local(logical(a, "C"))!!)!!.parentId)
        assertClean("after first sync")
    }

    @Test
    fun deletesUnderALibraryGrantReachThePeerAndStayClean() {
        seed()
        shareLibrary()
        run(a, b)
        assertEquals(setOf("P", "C", "R"), live(b))
        deleteOnA("C")
        assertDone("child delete", run(a, b))
        assertEquals(setOf("P", "R"), live(b))
        assertEquals(0, b.store.items(b.local(logical(a, "P"))!!).count { it.kind == ItemKind.BOARD })
        assertClean("after child delete")
        deleteOnA("R")
        assertDone("root delete", run(a, b))
        assertEquals(setOf("P"), live(b))
        assertClean("after root delete")
        a.store.write(Actor.USER) { it.addItem(a.local(logical(a, "P"))!!, NewItem.note("después")) }
        run(a, b)
        assertTrue(b.store.items(b.local(logical(a, "P"))!!).any { it.content.text == "después" })
    }

    @Test
    fun deleteUnderARecursiveBoardGrantReachesThePeerAndStaysClean() {
        seed()
        a.service.propose(b.pin, listOf(SyncMessage.SubscribeRoot(logical(a, "P"), true)))
        run(a, b)
        assertEquals(setOf("P", "C"), live(b))
        deleteOnA("C")
        assertDone("child delete", run(a, b))
        assertEquals(setOf("P"), live(b))
        assertClean("after child delete")
        deleteOnA("P")
        assertDone("root delete", run(a, b))
        assertEquals(emptySet<String>(), live(b))
        assertClean("after root delete")
    }

    @Test
    fun deletedSubtreeArrivesDeletedAndStaysClean() {
        seed()
        shareLibrary()
        run(a, b)
        deleteOnA("P")
        val s = run(a, b)
        assertDone("subtree delete", s)
        assertEquals(emptyList<Any>(), a.hooks.planErrors + b.hooks.planErrors)
        assertEquals(setOf("R"), live(b))
        assertClean("after subtree delete")
    }

    /**
     * RFC «Deletion and restore»: a remote delete of P deletes P only. B edited C (inside P) concurrently, so P's delete
     * does not take C with it: B's work stays live, detached to the root.
     */
    @Test
    fun remoteParentDeleteSparesAChildWithConcurrentWork() {
        seed()
        shareLibrary()
        run(a, b)
        assertEquals(setOf("P", "C", "R"), live(b))
        val cb = b.local(logical(a, "C"))!!
        b.store.write(Actor.USER) { it.addItem(cb, NewItem.note("de b")) }
        deleteOnA("P")
        run(a, b)
        assertEquals(setOf("C", "R"), live(b))
        assertEquals(null, b.store.board(cb)?.parentId)
        assertTrue(b.store.items(cb).any { it.content.text == "de b" })
    }

    private fun checkMoveBetweenVisibleParents(x: SyncDevice, y: SyncDevice) {
        a.store.write(Actor.USER) { it.createBoard("Q") }
        shareLibrary()
        run(a, b)
        assertEquals(setOf("P", "C", "R", "Q"), live(b))
        assertClean("first sync")
        val c = x.local(logical(x, "C"))!!
        val q = x.local(logical(x, "Q"))!!
        x.store.write(Actor.USER) { it.moveBoard(c, q) }
        val s = run(x, y)
        assertDone("move", s)
        assertEquals(emptyList<Any>(), x.hooks.planErrors + y.hooks.planErrors)
        assertTrue("${s.first.sent}", s.first.sent.values.all { it == SyncReceiptOutcome.Committed })
        for (d in listOf(x, y)) {
            val cd = d.local(logical(x, "C"))!!
            val qd = d.local(logical(x, "Q"))!!
            val pd = d.local(logical(x, "P"))!!
            assertEquals(d.name, qd, d.store.board(cd)?.parentId)
            assertEquals(d.name, listOf(cd), d.store.items(qd).filter { it.kind == ItemKind.BOARD }.map { it.content.linkedBoardId })
            assertEquals(d.name, 0, d.store.items(pd).count { it.kind == ItemKind.BOARD })
            assertEquals("ok", d.store.integrityCheck())
        }
        assertClean("after move")
        assertEquals(x.digest(logical(x, "C")), y.digest(logical(x, "C")))
        for ((from, to) in listOf(y to x, x to y)) {
            from.store.write(Actor.USER) { it.addItem(from.local(logical(x, "C"))!!, NewItem.note("de ${from.name}")) }
            val r = run(from, to)
            assertEquals("${r.first.sent}", 1, r.first.sent.values.count { it == SyncReceiptOutcome.Committed })
            assertTrue(to.store.items(to.local(logical(x, "C"))!!).any { it.content.text == "de ${from.name}" })
        }
        assertClean("after edits")
    }

    @Test
    fun moveBetweenVisibleParentsOnTheSenderCommits() {
        seed()
        checkMoveBetweenVisibleParents(a, b)
    }

    @Test
    fun moveBetweenVisibleParentsOnTheReceiverCommits() {
        seed()
        checkMoveBetweenVisibleParents(b, a)
    }

    /**
     * Twin of testMoveOutOfTheSharedSubtreeDetachesTheChildOnThePeer (row «Source only»). Regression: B planned C back
     * (base null) and A, holding C outside its scope, answered UNAUTHORIZED and closed the round.
     */
    @Test
    fun moveOutOfTheSharedSubtreeDetachesTheChildOnThePeer() {
        seed()
        a.store.write(Actor.USER) { it.createBoard("H") }
        a.service.propose(b.pin, listOf(SyncMessage.SubscribeRoot(logical(a, "P"), true)))
        run(a, b)
        assertEquals(setOf("P", "C"), live(b))
        val c = a.local(logical(a, "C"))!!
        val h = a.local(logical(a, "H"))!!
        a.store.write(Actor.USER) { it.moveBoard(c, h) }
        assertDone("move out", run(a, b))
        assertEquals(emptyList<Any>(), a.hooks.planErrors + b.hooks.planErrors)
        assertEquals(setOf("P", "C"), live(b))
        val cb = b.local(logical(a, "C"))!!
        assertEquals(null, b.store.board(cb)?.parentId)
        assertEquals(0, b.store.items(b.local(logical(a, "P"))!!).count { it.kind == ItemKind.BOARD })
        // Regression (twin): A sends a scope exit without destination metadata; B's head for C is that exit.
        val cl = logical(a, "C")
        val exitA = a.service.engine.heads(cl).first()
        assertEquals(SyncHeadKind.EXIT, exitA.kind)
        assertEquals(exitA.rev, b.service.engine.heads(cl).first().rev)
        val bytes = b.service.engine.manifest(exitA.digest)!!
        val m = SyncManifestCodec.decode(bytes, null)
        assertEquals(null, m.root)
        assertEquals(emptyList<Any>(), m.records)
        assertEquals(listOf(cl), m.affected)
        assertFalse("no destination", String(bytes).contains(logical(a, "H").value))
        assertClean("after move out")
        a.store.write(Actor.USER) { it.addItem(c, NewItem.note("ya no compartido")) }
        run(a, b)
        assertTrue(b.store.items(cb).none { it.content.text == "ya no compartido" })
        b.store.write(Actor.USER) { it.addItem(cb, NewItem.note("copia de b")) }
        assertClean("after edits on both detached copies")
        assertTrue(a.store.items(c).none { it.content.text == "copia de b" })
        assertEquals("ok", b.store.integrityCheck())
    }

    /** Twin of testDeletingTheDetachedCopyLeavesTheSourceBoardAlone (review round 3). */
    @Test
    fun deletingTheDetachedCopyLeavesTheSourceBoardAlone() {
        seed()
        a.store.write(Actor.USER) { it.createBoard("H") }
        a.service.propose(b.pin, listOf(SyncMessage.SubscribeRoot(logical(a, "P"), true)))
        run(a, b)
        assertEquals(setOf("P", "C"), live(b))
        val c = a.local(logical(a, "C"))!!
        val h = a.local(logical(a, "H"))!!
        a.store.write(Actor.USER) { it.moveBoard(c, h) }
        run(a, b)
        val cb = b.local(logical(a, "C"))!!
        assertEquals(null, b.store.board(cb)?.parentId)
        b.store.write(Actor.USER) { it.deleteBoard(cb) }
        assertClean("after B deletes its detached copy")
        assertTrue("A's board C is not trashed by B's local deletion", "C" in live(a))
        assertEquals("A's board C stays under its private parent", h, a.store.board(c)?.parentId)
        assertFalse("C" in live(b))
    }

    /** Twin of testMoveBackIntoTheSharedSubtreeAfterAScopeExit. */
    @Test
    fun moveBackIntoTheSharedSubtreeAfterAScopeExit() {
        seed()
        a.store.write(Actor.USER) { it.createBoard("H") }
        a.service.propose(b.pin, listOf(SyncMessage.SubscribeRoot(logical(a, "P"), true)))
        run(a, b)
        val c = a.local(logical(a, "C"))!!
        val h = a.local(logical(a, "H"))!!
        val p = a.local(logical(a, "P"))!!
        a.store.write(Actor.USER) { it.moveBoard(c, h) }
        run(a, b)
        assertEquals(SyncHeadKind.EXIT, b.service.engine.heads(logical(a, "C")).first().kind)
        a.store.write(Actor.USER) { it.addItem(c, NewItem.note("afuera")) }
        a.store.write(Actor.USER) { it.moveBoard(c, p) }
        assertDone("move back", run(a, b))
        assertEquals(emptyList<Any>(), a.hooks.planErrors + b.hooks.planErrors)
        val cb = b.local(logical(a, "C"))!!
        assertEquals(b.local(logical(a, "P")), b.store.board(cb)?.parentId)
        assertTrue(b.store.items(cb).any { it.content.text == "afuera" })
        assertEquals(SyncHeadKind.UPDATE, b.service.engine.heads(logical(a, "C")).first().kind)
        assertClean("after move back")
    }

    /**
     * Twin of testChildKeepsItsParentWhenTheGrantActivatesAfterARestart: exports made before the grant activates hide
     * every other board; the activating round must export again from the persisted scope (`lienzo_sync_scope`) even
     * after a restart (each [run] builds a fresh adapter, as an app restart does).
     */
    @Test
    fun childKeepsItsParentWhenTheGrantActivatesAfterARestart() {
        seed()
        run(a, b) // paired, nothing shared: this capture exports every board with nothing else visible
        assertTrue(a.service.adapter.storedScope() != null)
        a.service.propose(b.pin, listOf(SyncMessage.SubscribeRoot(logical(a, "P"), true)))
        assertDone("activation", run(a, b))
        assertEquals(setOf("P", "C"), live(b))
        assertEquals("the child keeps its parent", b.local(logical(a, "P")), b.store.board(b.local(logical(a, "C"))!!)!!.parentId)
        assertClean("after first sync")
    }

    /** Twin of testHarnessScenarioMoveOutAfterEditsStaysClean (the sync/e2e orchestrator's Lienzo scenario). */
    @Test
    fun harnessScenarioMoveOutAfterEditsStaysClean() {
        a.store.write(Actor.USER) { w ->
            val t = w.createBoard("T").board
            w.addItem(t.id, NewItem.note("Idea inicial"))
            w.addItem(t.id, NewItem.note("Segunda idea"))
            val c = w.createBoard("C", t.id).board
            w.addItem(c.id, NewItem.note("Borrador"))
            val h = w.createBoard("H").board
            w.addItem(h.id, NewItem.note("Nota privada"))
        }
        b.store.write(Actor.USER) { w ->
            val s = w.createBoard("S").board
            w.addItem(s.id, NewItem.note("Nota local de B"))
        }
        a.service.propose(b.pin, listOf(SyncMessage.SubscribeRoot(logical(a, "T"), true)))
        fun poll() { for (d in listOf(a, b)) d.service.adapter.changes(d.service.engine.generationCursor()) }
        fun polled(x: SyncDevice, y: SyncDevice): Pair<SyncSessionSummary, SyncSessionSummary> { poll(); val r = run(x, y); poll(); return r }
        polled(a, b)
        assertEquals(setOf("S", "T", "C"), live(b))
        fun edit(d: SyncDevice, n: Int) {
            val t = d.local(logical(a, "T"))!!
            d.store.write(Actor.USER) { w ->
                val items = d.store.items(t)
                val first = items.first { it.content.text?.startsWith("Idea inicial") == true }
                val second = items.first { it.content.text == "Segunda idea" }
                w.editItem(first.id, ItemPatch(text = "Idea inicial\nEdición $n desde ${d.name}"))
                val note = w.addItem(t, NewItem.note("Nota $n desde ${d.name}"))
                w.connect(second.id, note.id, label = "flecha $n")
            }
        }
        edit(a, 1)
        polled(a, b)
        edit(b, 2)
        polled(b, a)
        assertClean("after edits")
        val c = a.local(logical(a, "C"))!!
        val h = a.local(logical(a, "H"))!!
        a.store.write(Actor.USER) { it.moveBoard(c, h) }
        val s = polled(a, b)
        assertDone("move out", s)
        assertEquals(emptyList<Any>(), a.hooks.planErrors + b.hooks.planErrors)
        val cb = b.local(logical(a, "C"))!!
        assertEquals(null, b.store.board(cb)?.parentId)
        assertTrue(b.store.boards().none { it.title == "H" })
        assertClean("after move out")
    }

    /** Twin of testMoveIntoTheSharedSubtreeInstallsTheChildOnThePeer (row «Destination only»). */
    @Test
    fun moveIntoTheSharedSubtreeInstallsTheChildOnThePeer() {
        a.store.write(Actor.USER) { w ->
            val h = w.createBoard("H").board
            val c = w.createBoard("C", h.id).board
            w.addItem(c.id, NewItem.note("en C"))
            w.createBoard("Q")
        }
        a.service.propose(b.pin, listOf(SyncMessage.SubscribeRoot(logical(a, "Q"), true)))
        run(a, b)
        assertEquals(setOf("Q"), live(b))
        val c = a.local(logical(a, "C"))!!
        val q = a.local(logical(a, "Q"))!!
        a.store.write(Actor.USER) { it.moveBoard(c, q) }
        assertDone("move in", run(a, b))
        assertEquals(emptyList<Any>(), a.hooks.planErrors + b.hooks.planErrors)
        assertEquals(setOf("Q", "C"), live(b))
        val cb = b.local(logical(a, "C"))!!
        val qb = b.local(logical(a, "Q"))!!
        assertEquals(qb, b.store.board(cb)?.parentId)
        assertEquals(listOf(cb), b.store.items(qb).filter { it.kind == ItemKind.BOARD }.map { it.content.linkedBoardId })
        assertTrue(b.store.items(cb).any { it.content.text == "en C" })
        assertClean("after move in")
    }
}
