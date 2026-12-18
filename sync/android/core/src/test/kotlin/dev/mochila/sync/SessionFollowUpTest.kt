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

    /** Overlapping roots (the library and a document inside it) inventory and transfer each document once. */
    @Test
    fun overlappingRootsSendEachDocumentOnce() = runBlocking {
        seed(a, "a1")
        seed(a, "a2")
        Sessions.grantAll(a, b, also = listOf(a.doc("a1")))
        val r = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, r.a.end)
        val heads = r.aMessages.filterIsInstance<SyncMessage.Heads>().flatMap { h -> h.entries.map { it.doc } }
        assertEquals("each document listed once", listOf(a.doc("a1"), a.doc("a2")).sorted(), heads.sorted())
        assertEquals(listOf(SyncReceiptOutcome.Committed, SyncReceiptOutcome.Committed), r.a.sent.values.toList())
        assertTrue(b.adapter.snapshot(a.doc("a1")) != null && b.adapter.snapshot(a.doc("a2")) != null)
        val again = Sessions.run(a, b)
        assertTrue(again.a.sent.isEmpty() && again.b.sent.isEmpty())
    }

    @Test
    fun aNarrowingNeverWidensARootToRecursive() {
        val f = SyncIds.label("folder")
        assertTrue(SessionRunner.coveredByName(listOf(SyncMessage.SubscribeRoot(f, false)), listOf(SyncMessage.SubscribeRoot(f, true))))
        assertTrue("a peer cannot widen a root to recursive through narrowing",
            !SessionRunner.coveredByName(listOf(SyncMessage.SubscribeRoot(f, true)), listOf(SyncMessage.SubscribeRoot(f, false))))
    }

    @Test
    fun theProposerAdoptsExactlyTheRootsItSent() = runBlocking {
        a.trust(b)
        b.trust(a)
        seed(a, "kept")
        seed(a, "gone")
        val roots = listOf(a.doc("gone"), a.doc("kept")).sorted().map { SyncMessage.SubscribeRoot(it, false) }
        a.store.saveGrant(SyncGrant(b.pin, Sessions.EPOCH, roots, emptyList(), SyncGrantState.PROPOSED, 0))
        a.adapter.deleteDoc(a.doc("gone"))
        val r = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, r.a.end)
        assertEquals(listOf(a.doc("kept")), a.activeGrant(b)?.outgoing?.map { it.id })
        assertEquals(listOf(a.doc("kept")), b.activeGrant(a)?.incoming?.map { it.id })
    }

    @Test
    fun aReceiverRevokeMidObjectSendsScopeRevokeThenCancel() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "a1", image = ByteArray(900_000) { (it * 13).toByte() })
        b.hooks.onEvent = { e ->
            if (e is SyncSessionEvent.Transferred) {
                b.store.grants(a.pin).firstOrNull { it.state == SyncGrantState.ACTIVE }?.let { b.store.saveGrant(it.copy(state = SyncGrantState.REVOKED)) }
            }
        }
        val r = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Cancelled, r.b.end)
        assertTrue("the receiver stops reading the object it no longer accepts", r.b.bytesIn < 900_000)
        val tail = r.bMessages.takeLast(2)
        assertEquals(SyncMessage.Scope(Sessions.EPOCH, SyncScopeState.REVOKE), tail.first())
        assertTrue("CANCEL follows SCOPE(revoke): $tail", tail.last() is SyncMessage.Cancel)
        assertTrue(b.adapter.snapshot(a.doc("a1")) == null)
    }

    /** Swift twin `testALocalEditUnderASideEffectIsNotOverwritten`. */
    @Test
    fun aLocalEditUnderASideEffectIsNotOverwritten() = runBlocking {
        Sessions.grantAll(a, b)
        seed(a, "x")
        seed(a, "y")
        Sessions.run(a, b)
        val x = a.doc("x")
        val y = a.doc("y")
        a.adapter.setNote(x, SyncIds.label("note:x"), "A x")
        a.adapter.setNote(y, SyncIds.label("note:y"), "A y")
        b.adapter.applyTouches = mapOf(x to listOf(y), y to listOf(x))
        val docs = HashMap<WireUuid, WireUuid>()
        var edited: WireUuid? = null
        b.hooks.onEvent = { e ->
            if (e is SyncSessionEvent.Planned && e.direction == SyncPlanDirection.INCOMING) docs[e.plan] = e.doc
            if (e is SyncSessionEvent.Transferred && edited == null) {
                val other = if (docs[e.plan] == x) y else x
                edited = other
                b.adapter.setNote(other, SyncIds.label("note:local"), "local B")
            }
        }
        val r = Sessions.run(a, b)
        b.hooks.onEvent = null
        assertEquals(SyncSessionSummary.End.Done, r.b.end)
        assertEquals(true, b.adapter.snapshot(edited!!)?.any { it.contains("local B") })
        assertEquals(1, r.a.sent.values.count { it == SyncReceiptOutcome.Rejected(SyncErrorCode.STALE_BASE) })
        assertEquals(1, r.a.sent.values.count { it == SyncReceiptOutcome.Committed })
    }

    private suspend fun diverge(d: WireUuid) {
        Sessions.grantAll(a, b)
        a.adapter.createDoc(d, "D")
        Sessions.run(a, b)
        a.adapter.setNote(d, SyncIds.label("note:d"), "desde A")
        b.adapter.setNote(d, SyncIds.label("note:d"), "desde B")
        Sessions.run(a, b)
        assertEquals(1, SyncReviewLedger(a.store, a.adapter).pending().size)
        assertEquals(1, SyncReviewLedger(b.store, b.adapter).pending().size)
    }

    private fun everything(p: TestPeer) = SyncVisibility(p.adapter.documents(listOf(SyncMessage.SubscribeRoot(p.library, true))).toSet())

    /** Swift twin `testAFastForwardToThePeersResolutionClosesTheReview`. */
    @Test
    fun aFastForwardToThePeersResolutionClosesTheReview() = runBlocking {
        val d = a.doc("d")
        diverge(d)
        val ledgerA = SyncReviewLedger(a.store, a.adapter)
        val resA = ledgerA.resolve(ledgerA.pending()[0].id, SyncReviewChoice.KEEP_LOCAL, everything(a))
        val r = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, r.b.end)
        assertEquals(resA.revision.rev, b.store.heads(d).first().rev)
        val ledgerB = SyncReviewLedger(b.store, b.adapter)
        assertEquals(emptyList<SyncReviewRecord>(), ledgerB.pending())
        assertEquals(emptySet<WireUuid>(), ledgerB.pinnedDocuments())
        val review = b.store.reviews().first { it.doc == d }
        assertEquals(resA.revision.rev, ledgerB.resolve(review.id, SyncReviewChoice.KEEP_LOCAL, everything(b)).revision.rev)
        assertEquals(resA.revision.rev, b.store.heads(d).first().rev)
        val again = Sessions.run(a, b)
        assertTrue("no new review ping-pong", again.a.sent.isEmpty() && again.a.received.isEmpty())
    }

    /** Swift twin `testResolvingAfterALocalEditKeepsTheCurrentHeadAsParent`. */
    @Test
    fun resolvingAfterALocalEditKeepsTheCurrentHeadAsParent() = runBlocking {
        val d = a.doc("d")
        diverge(d)
        b.adapter.setNote(d, SyncIds.label("note:later"), "después")
        Sessions.run(a, b)
        val edited = b.store.heads(d).first().rev
        val ledgerB = SyncReviewLedger(b.store, b.adapter)
        val review = ledgerB.pending().first()
        val res = ledgerB.resolve(review.id, SyncReviewChoice.KEEP_LOCAL, everything(b))
        assertTrue(edited in res.revision.parents)
        assertTrue(review.remoteHead in res.revision.parents)
        val r = Sessions.run(a, b)
        assertEquals(res.revision.rev, a.store.heads(d).first().rev)
        assertEquals(listOf<SyncReceiptOutcome>(SyncReceiptOutcome.Committed), r.a.received.values.toList())
        assertEquals(emptyList<SyncReviewRecord>(), SyncReviewLedger(a.store, a.adapter).pending())
    }

    /** Swift twin `testAProposalWithLongTitlesIsPagedBySize`. */
    @Test
    fun aProposalWithLongTitlesIsPagedBySize() = runBlocking {
        a.trust(b)
        b.trust(a)
        val docs = ArrayList<WireUuid>()
        for (i in 0 until 150) {
            val d = a.doc("t$i")
            a.adapter.createDoc(d, "ñ".repeat(300) + i)
            docs += d
        }
        val huge = a.doc("huge")
        a.adapter.createDoc(huge, "x".repeat(70_000))
        docs += huge
        a.store.saveGrant(SyncGrant(b.pin, SyncIds.label("epoch:titles"), docs.map { SyncMessage.SubscribeRoot(it, false) }, emptyList(), SyncGrantState.PROPOSED, 0))
        val r = Sessions.run(a, b)
        assertEquals(SyncSessionSummary.End.Done, r.a.end)
        assertEquals(SyncSessionSummary.End.Done, r.b.end)
        val proposal = b.hooks.proposals.first()
        assertEquals(docs.toSet(), proposal.incoming.map { it.id }.toSet())
        assertEquals(512, proposal.incoming.first { it.id == huge }.title.toByteArray().size)
        assertTrue(r.aMessages.count { it is SyncMessage.Roots } > 1)
        assertEquals(SyncIds.label("epoch:titles"), b.activeGrant(a)?.epoch)
    }
}
