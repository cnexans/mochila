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

/**
 * Engine regressions from review round 2 (twin of SessionFixRound2Tests.swift): out-of-scope plans, deletions never
 * held, review plans checked against the local relation, revoked selections and re-paired keys.
 */
class SessionFixRound2Test {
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
    fun aPlanForADocumentHeldOutsideTheReceiversScopeIsRefusedWithoutClosingTheRound() = runBlocking {
        val c = TestPeer("c", root)
        seed(a, "shared")
        seed(a, "relayed")
        Sessions.grantAll(a, c, SyncIds.label("epoch:ac"))
        Sessions.run(a, c)
        Sessions.grantAll(c, b, SyncIds.label("epoch:cb"), listOf(a.library))
        Sessions.run(c, b)
        assertNotNull("B holds it through C", b.adapter.snapshot(a.doc("relayed")))
        a.trust(b)
        b.trust(a)
        val epoch = SyncIds.label("epoch:ab")
        a.store.saveGrant(SyncGrant(b.pin, epoch, listOf(SyncMessage.SubscribeRoot(a.library, true)), emptyList(), SyncGrantState.ACTIVE, 0))
        b.store.saveGrant(SyncGrant(a.pin, epoch, emptyList(), listOf(SyncMessage.SubscribeRoot(a.doc("shared"), false)), SyncGrantState.ACTIVE, 0))
        a.adapter.setNote(a.doc("shared"), SyncIds.label("note:shared"), "editado en A")
        for ((x, y) in listOf(a to b, b to a)) {
            val r = Sessions.run(x, y)
            assertEquals("never UNAUTHORIZED for the whole pair", SyncSessionSummary.End.Done, r.a.end)
            assertEquals(SyncSessionSummary.End.Done, r.b.end)
            val relayed = outcomes(r.a, a.doc("relayed"), r) + outcomes(r.b, a.doc("relayed"), r)
            assertTrue("$relayed", relayed.all { it == SyncReceiptOutcome.Rejected(SyncErrorCode.INVALID_OBJECT) })
        }
        assertEquals("the shared document still syncs", a.adapter.snapshot(a.doc("shared")), b.adapter.snapshot(a.doc("shared")))
        assertEquals(a.store.heads(a.doc("shared")), b.store.heads(a.doc("shared")))
    }

    @Test
    fun aDeletionOfADocumentNeverHeldChangesNothing() = runBlocking {
        val c = TestPeer("c", root)
        seed(a, "gone")
        val gone = a.doc("gone")
        Sessions.grantAll(a, c, SyncIds.label("epoch:ac"))
        Sessions.run(a, c)
        a.adapter.deleteDoc(gone)
        Sessions.grantAll(a, b)
        val r = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, r.a.end)
        assertEquals(listOf<SyncReceiptOutcome>(SyncReceiptOutcome.Committed), r.a.sent.values.toList())
        assertNull("the adapter is never asked to write it", b.adapter.snapshot(gone))
        assertEquals(0, b.adapter.totalApplies())
        val ledger = SyncTrashLedger(b.store, b.adapter) { System.currentTimeMillis() }
        assertNull("nothing in the Papelera", ledger.marker(gone))
        assertTrue(ledger.trashed().isEmpty())
        assertTrue(b.hooks.events.none { it is SyncSessionEvent.Trashed })
        assertEquals(a.store.heads(gone).map { it.rev }, b.store.heads(gone).map { it.rev })
        val again = Sessions.run(b, a)
        assertEquals(SyncSessionSummary.End.Done, again.a.end)
        assertTrue("both compare equal", again.a.sent.isEmpty() && again.b.sent.isEmpty())
    }

    private val big = ByteArray(600_000) { (it * 31 + 7).toByte() }

    @Test
    fun aRevokeMidDataLeavesNoStagedBytesOrPendingRows() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "a1", image = big)
        var done = false
        b.hooks.onEvent = { e ->
            if (e is SyncSessionEvent.Transferred && !done) {
                done = true
                b.store.grants(a.pin).firstOrNull { it.state == SyncGrantState.ACTIVE }?.let { b.store.saveGrant(it.copy(state = SyncGrantState.REVOKED)) }
            }
        }
        val r = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Cancelled, r.b.end)
        assertEquals("no bytes of a revoked selection stay staged", 0L, b.stagedBytes())
        assertEquals(emptyList<SyncPendingTransfer>(), b.store.pendingTransfers(a.pin))
    }

    @Test
    fun aHostRevokeBetweenRoundsDropsTheInterruptedTransferOnTheNextRound() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "a1", image = big)
        val cut = Sessions.run(a, b, faultsA = SyncFaultTransport.Faults(closeBeforeBinary = 3))
        assertTrue(cut.b.end != SyncSessionSummary.End.Done)
        assertTrue("a resumable prefix is kept while the grant is active", b.stagedBytes() > 0)
        assertTrue(b.store.pendingTransfers(a.pin).isNotEmpty())
        b.store.saveGrant(b.activeGrant(a)!!.copy(state = SyncGrantState.REVOKED))
        val next = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, next.b.end)
        assertEquals(0L, b.stagedBytes())
        assertEquals(emptyList<SyncPendingTransfer>(), b.store.pendingTransfers(a.pin))
    }

    @Test
    fun replacingAPeersKeyDropsItsNonFinalReceiptsSoTheSamePlanIsDecidedAgain() {
        a.trust(b)
        val held = SyncIds.label("plan:held")
        val done = SyncIds.label("plan:done")
        val doc = SyncIds.label("doc:x")
        val head = SyncIds.label("rev:x")
        val hash = Sha256Hex.digest(byteArrayOf(1))
        a.store.saveReceipt(SyncStoredReceipt(held, b.pin, doc, head, hash, SyncReceiptOutcome.Conflict(listOf(SyncIds.label("rev:mine"), head)), 0))
        a.store.saveReceipt(SyncStoredReceipt(done, b.pin, doc, SyncIds.label("rev:y"), hash, SyncReceiptOutcome.Committed, 0))
        val newPin = Sha256Hex.digest("b-new-key".toByteArray())
        a.store.trust(SyncPeer(newPin, SyncIds.label("installation:b"), "b", SyncPlatform.MAC, 0))
        assertNull("a conflict is not final: the plan is decided again", a.store.receipt(held))
        assertEquals("committed stays final", SyncReceiptOutcome.Committed, a.store.receipt(done)?.outcome)
        a.store.saveReceipt(SyncStoredReceipt(held, newPin, doc, head, hash, SyncReceiptOutcome.Committed, 0))
    }

    @Test
    fun aReviewPlanThatIsAFastForwardHereAppliesWithoutAReview() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "a1")
        Sessions.run(a, b)
        a.adapter.setNote(a.doc("a1"), SyncIds.label("note:a1"), "editado en A")
        val asReview = { m: SyncMessage -> if (m is SyncMessage.Plan && m.base != null) m.copy(mode = SyncPlanMode.REVIEW) else m }
        val r = Sessions.run(a, b, faultsA = SyncFaultTransport.Faults(rewrite = asReview))
        assertEquals(SyncSessionSummary.End.Done, r.a.end)
        assertEquals(listOf<SyncReceiptOutcome>(SyncReceiptOutcome.Committed), r.a.sent.values.toList())
        assertEquals(emptyList<SyncReviewRecord>(), b.store.reviews())
        assertEquals(a.store.heads(a.doc("a1")), b.store.heads(a.doc("a1")))
        assertEquals(a.adapter.snapshot(a.doc("a1")), b.adapter.snapshot(a.doc("a1")))
    }
}
