package dev.mochila.sync

import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File

/** Engine regressions from review round 3 (twin of SessionFixRound3Tests.swift). */
class SessionFixRound3Test {
    private lateinit var root: File
    private lateinit var a: TestPeer
    private lateinit var b: TestPeer

    @Before
    fun setUp() {
        root = Sessions.tempRoot()
        a = TestPeer("a", root)
        b = TestPeer("b", root)
    }

    @After
    fun tearDown() {
        root.deleteRecursively()
    }

    @Test
    fun narrowingToADocumentThePeerNeverHeldIsAdoptedOnBothSides() = runBlocking {
        Sessions.grantAll(a, b)
        a.adapter.createDoc(a.doc("a1"), "A1")
        Sessions.run(a, b)
        val x = b.doc("x")
        b.adapter.createDoc(x, "X")
        val narrowed = listOf(SyncMessage.SubscribeRoot(x, false))
        assertTrue(SyncScopeCoverage.narrows(narrowed, emptyList(), b.activeGrant(a)!!, b.adapter))
        val bx = SyncIds.label("epoch:bx")
        b.store.saveGrant(SyncGrant(a.pin, bx, narrowed, emptyList(), SyncGrantState.ACTIVE, 1))
        val r = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, r.a.end)
        assertEquals(SyncSessionSummary.End.Done, r.b.end)
        assertEquals(bx, a.activeGrant(b)?.epoch)
        assertEquals(bx, b.activeGrant(a)?.epoch)
        val r2 = Sessions.run(b, a)
        assertEquals(SyncSessionSummary.End.Done, r2.a.end)
        assertNotNull("the narrowed-to document now syncs", a.adapter.snapshot(x))
    }

    @Test
    fun aNarrowingJudgedDifferentlyRevokesOnBothSidesInTheSameRound() = runBlocking {
        Sessions.grantAll(a, b)
        val x = b.doc("x")
        b.adapter.createDoc(x, "X")
        Sessions.run(a, b)
        assertNotNull(a.adapter.snapshot(x))
        a.adapter.hideDeleted = true
        a.adapter.deleteDoc(x)
        b.store.saveGrant(SyncGrant(a.pin, SyncIds.label("epoch:bx"), listOf(SyncMessage.SubscribeRoot(x, false)), emptyList(),
            SyncGrantState.ACTIVE, 1))
        val r = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, r.a.end)
        assertEquals(SyncSessionSummary.End.Done, r.b.end)
        assertNull(a.activeGrant(b))
        assertNull(b.activeGrant(a))
    }

    private fun deletedFlag(p: TestPeer, doc: WireUuid): Long? =
        p.sql.query("SELECT deleted FROM fake_docs WHERE doc = ?", listOf(SyncSqlValue.Text(doc.value))).firstOrNull()?.long("deleted")

    @Test
    fun aDeletionRecordedWithoutHoldingTheDocumentReachesAThirdDevice() = runBlocking {
        val c = TestPeer("c", root)
        Sessions.grantAll(a, b)
        Sessions.grantAll(a, c, SyncIds.label("epoch:ac"), listOf(b.library))
        Sessions.grantAll(b, c, SyncIds.label("epoch:bc"))
        val x = b.doc("x")
        b.adapter.createDoc(x, "X")
        Sessions.run(b, c)
        assertNotNull(c.adapter.snapshot(x))
        b.adapter.deleteDoc(x)
        Sessions.run(a, b)
        assertEquals(SyncHeadKind.DELETE, a.store.heads(x).firstOrNull()?.kind)
        assertNull("A never held X", a.adapter.title(x))
        repeat(2) {
            val r = Sessions.run(a, c)
            assertEquals(SyncSessionSummary.End.Done, r.a.end)
            assertEquals(SyncSessionSummary.End.Done, r.b.end)
        }
        assertEquals(SyncHeadKind.DELETE, c.store.heads(x).firstOrNull()?.kind)
        assertEquals(1L, deletedFlag(c, x))
        val again = Sessions.run(a, c)
        assertTrue(again.a.received.isEmpty() && again.a.sent.isEmpty())
    }

    @Test
    fun aDeletionOnTopOfALocalExitIsRefusedAtCommit() = runBlocking {
        Sessions.grantAll(a, b)
        val x = a.doc("x")
        a.adapter.createDoc(x, "X")
        Sessions.run(a, b)
        val head = a.store.heads(x).first()
        val exit = SyncManifest(app = "fake", doc = x, rev = SyncIds.label("rev:exit"), author = a.store.installation(),
            parents = listOf(head.rev), kind = SyncHeadKind.EXIT, root = null, records = emptyList(), affected = listOf(x), group = null)
        val bytes = SyncManifestCodec.encode(exit)
        val digest = Sha256Hex.digest(bytes)
        for (p in listOf(a, b)) {
            p.store.saveRevision(SyncStoredRevision(x, exit.rev, exit.parents, digest, SyncHeadKind.EXIT, exit.author))
            p.store.saveManifest(bytes, digest)
            p.store.setHead(x, exit.rev)
        }
        b.store.setAcknowledgedHead(a.pin, x, head.rev) // a peer that ignores the exit
        b.adapter.deleteDoc(x)
        val r = Sessions.run(b, a)
        assertEquals(SyncSessionSummary.End.Done, r.a.end)
        assertEquals(SyncSessionSummary.End.Done, r.b.end)
        assertEquals("A keeps its exit", exit.rev, a.store.heads(x).first().rev)
        assertEquals("A's document is not trashed", 0L, deletedFlag(a, x))
        assertTrue((r.a.sent.values + r.b.received.values).contains(SyncReceiptOutcome.Rejected(SyncErrorCode.INVALID_OBJECT)))
    }

    @Test
    fun resolveAndRestoreWaitForTheCaptureLock() {
        val reviews = SyncReviewLedger(a.store, a.adapter, System::currentTimeMillis)
        val trash = SyncTrashLedger(a.store, a.adapter, System::currentTimeMillis)
        val calls = listOf<Pair<String, () -> Unit>>(
            "resolve" to { runCatching { reviews.resolve(WireUuid.random(), SyncReviewChoice.KEEP_LOCAL, SyncVisibility(emptySet())) } },
            "restore" to { runCatching { trash.restore(WireUuid.random(), SyncVisibility(emptySet())) } },
        )
        for ((name, call) in calls) {
            val done = java.util.concurrent.CountDownLatch(1)
            val holding = java.util.concurrent.CountDownLatch(1)
            val release = java.util.concurrent.CountDownLatch(1)
            val holder = Thread {
                synchronized(SessionRunner.CAPTURE_LOCK) {
                    holding.countDown()
                    release.await()
                }
            }.apply { start() }
            holding.await()
            Thread {
                call()
                done.countDown()
            }.start()
            assertTrue("$name ran while a capture held the lock", !done.await(200, java.util.concurrent.TimeUnit.MILLISECONDS))
            release.countDown()
            assertTrue(done.await(5, java.util.concurrent.TimeUnit.SECONDS))
            holder.join()
        }
    }
}
