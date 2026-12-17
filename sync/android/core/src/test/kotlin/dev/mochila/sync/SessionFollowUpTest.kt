package dev.mochila.sync

import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File

/**
 * Engine regressions found in review round 2 (twin of SessionFollowUpTests.swift): later rounds after a held deletion,
 * deletions an adapter no longer lists, review-mode plans, per-plan capacity and scope arbitration.
 */
class SessionFollowUpTest {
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

    private fun seed(p: TestPeer, label: String, note: String = "hola", image: ByteArray? = null) {
        val d = p.doc(label)
        p.adapter.createDoc(d, "Doc $label")
        p.adapter.setNote(d, SyncIds.label("note:$label"), note)
        if (image != null) p.adapter.addImage(d, SyncIds.label("image:$label"), image)
    }

    private fun outcomes(s: SyncSessionSummary, doc: WireUuid, r: Sessions.Result): List<SyncReceiptOutcome> {
        val plans = r.all.filterIsInstance<SyncMessage.Plan>().filter { it.doc == doc }.map { it.id }.toSet()
        return s.sent.filterKeys { it in plans }.values.toList() + s.received.filterKeys { it in plans }.values.toList()
    }

    @Test
    fun aHeldSubtreeDeletionAppliesInALaterRoundOnceTheChildIsReconciled() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "folder")
        seed(a, "child")
        val folder = a.doc("folder")
        val child = a.doc("child")
        Sessions.run(a, b)
        a.adapter.deleteAffects = mapOf(folder to listOf(child))
        a.adapter.deleteDoc(folder)
        b.adapter.setNote(child, SyncIds.label("note:child"), "editado en B")
        val r1 = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, r1.a.end)
        assertTrue("concurrent work below the deleted root holds the deletion",
            outcomes(r1.a, folder, r1).single() is SyncReceiptOutcome.Conflict)
        assertNotEquals(listOf("deleted"), b.adapter.snapshot(folder))
        assertEquals(a.store.heads(child).map { it.rev }, b.store.heads(child).map { it.rev })
        val r2 = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, r2.a.end)
        assertEquals("a CONFLICT receipt is not final", listOf(SyncReceiptOutcome.Committed), outcomes(r2.a, folder, r2))
        assertEquals(listOf("deleted"), b.adapter.snapshot(folder))
        assertEquals(SyncReceiptOutcome.Committed, b.store.receipt(r2.a.sent.keys.first())?.outcome)
    }

    @Test
    fun aDeletionStillReachesThePeerWhenTheAdapterNoLongerListsTheDocument() = runBlocking {
        a.adapter.hideDeleted = true
        b.adapter.hideDeleted = true
        Sessions.grantAll(a, b)
        seed(a, "gone")
        seed(a, "kept")
        val gone = a.doc("gone")
        Sessions.run(a, b)
        a.adapter.deleteDoc(gone)
        val r = Sessions.run(a, b)
        assertEquals("never UNAUTHORIZED for a document both sides shared", SyncSessionSummary.End.Done, r.a.end)
        assertEquals(SyncSessionSummary.End.Done, r.b.end)
        assertEquals(listOf(SyncReceiptOutcome.Committed), r.a.sent.values.toList())
        assertEquals(listOf("deleted"), b.adapter.snapshot(gone))
        val again = Sessions.run(b, a)
        assertEquals(SyncSessionSummary.End.Done, again.a.end)
        assertEquals(SyncSessionSummary.End.Done, again.b.end)
        assertTrue(again.a.sent.isEmpty() && again.b.sent.isEmpty())
    }

    @Test
    fun aPlanTooLargeForTheReceiverIsDeferredAndTheOthersStillSync() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "small")
        seed(a, "big", image = ByteArray(600_000) { 7 })
        seed(b, "fromB")
        b.free.bytes = 100_000
        val r = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, r.a.end)
        assertEquals(SyncSessionSummary.End.Done, r.b.end)
        assertEquals(listOf(SyncReceiptOutcome.Committed), outcomes(r.a, a.doc("small"), r))
        assertEquals("deferred, not the whole batch", listOf(SyncReceiptOutcome.Rejected(SyncErrorCode.NO_SPACE)), outcomes(r.a, a.doc("big"), r))
        assertEquals("the other direction still syncs", listOf(SyncReceiptOutcome.Committed), outcomes(r.a, b.doc("fromB"), r))
        assertTrue(b.adapter.snapshot(a.doc("small")) != null)
        assertTrue(b.adapter.snapshot(a.doc("big")) == null)
        val cap = b.hooks.events.filterIsInstance<SyncSessionEvent.Capacity>().first()
        assertTrue("CAPACITY still reports the whole batch", !cap.local.ready)
        b.free.bytes = 1L shl 40
        val later = Sessions.run(a, b)
        assertEquals(listOf(SyncReceiptOutcome.Committed), later.a.sent.values.toList())
        assertTrue(b.adapter.snapshot(a.doc("big")) != null)
    }

    @Test
    fun aHostileObjectsTotalSaturatesInsteadOfWrapping() {
        val huge = listOf(SyncMessage.ObjectEntry(Sha256Hex.digest(byteArrayOf(1)), Long.MAX_VALUE),
            SyncMessage.ObjectEntry(Sha256Hex.digest(byteArrayOf(2)), Long.MAX_VALUE))
        assertEquals(Long.MAX_VALUE, SessionRunner.total(huge))
    }
}
