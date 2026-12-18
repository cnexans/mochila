package dev.mochila.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/** Twin of ReviewLedgerTests.swift. */
class ReviewLedgerTest {
    private val doc = SyncDerivedId.uuid("doc:notebook")
    private lateinit var a: TestDevice
    private lateinit var b: TestDevice

    @Before
    fun setUp() {
        a = TestDevice("a")
        b = TestDevice("b")
        b.receive(a.edit(doc, "base"), a)
    }

    /** Both edit offline; A sees the conflict, opens the review and asks for B's branch. */
    private fun conflict(): SyncReviewRecord {
        a.edit(doc, "A version")
        b.edit(doc, "B version")
        assertEquals(SyncReconcileAction.Review(SyncReviewReason.DIVERGENT), a.decide(doc, b))
        assertEquals(SyncReconcileAction.Review(SyncReviewReason.DIVERGENT), b.decide(doc, a))
        return a.reviews.open(doc, a.store.heads(doc).first().rev, b.store.heads(doc).first().rev, b.pin)
    }

    @Test
    fun resolutionIsRefusedUntilBothInputsAreDurable() {
        val review = conflict()
        assertEquals(SyncReviewRecord.State.WAITING, review.state)
        assertEquals(SyncDerivedId.review(doc, review.remoteHead, review.localHead), review.id)
        val e = assertThrows(SyncReconcileException.WaitingForOtherVersion::class.java) {
            a.reviews.resolve(review.id, SyncReviewChoice.KEEP_LOCAL, a.everything)
        }
        assertEquals(review.id, e.review)
        assertEquals(0, a.adapter.resolveCalls)
    }

    @Test
    fun storedNeverMovesHeadsAndReplayReturnsTheSameReceipt() {
        val review = conflict()
        val headBefore = a.store.heads(doc)
        val (plan, staged) = b.branch(doc, a)
        val receipt = a.reviews.storeRemoteInput(plan, staged)
        assertEquals(SyncReceiptOutcome.Stored, receipt.outcome)
        assertEquals(headBefore, a.store.heads(doc))
        assertNull(a.store.acknowledgedHead(b.pin, doc))
        assertEquals(SyncReviewRecord.State.READY, a.store.review(review.id)?.state)
        assertNotNull(a.store.revision(doc, plan.head))
        assertEquals("B version", a.adapter.reviewInputs[review.id])

        a.clock += 60_000
        assertEquals(receipt, a.reviews.storeRemoteInput(plan, staged))
        assertEquals(1, a.adapter.storeCalls)

        assertThrows(SyncReconcileException.ReplayMismatch::class.java) {
            a.reviews.storeRemoteInput(plan.copy(head = WireUuid.random(), bytes = plan.bytes + 1), staged)
        }
        val applyMode = plan.copy(id = WireUuid.random(), mode = SyncPlanMode.APPLY)
        assertThrows(SyncReconcileException.InvalidReviewPlan::class.java) { a.reviews.storeRemoteInput(applyMode, staged) }
    }

    /** Review round 3 (twin): a CONFLICT receipt is not replayed for a review plan; the input is stored. */
    @Test
    fun aConflictReceiptIsNotReplayedForAReviewPlan() {
        val review = conflict()
        val (plan, staged) = b.branch(doc, a)
        a.store.saveReceipt(SyncStoredReceipt(plan.id, b.pin, doc, plan.head, plan.manifestHash,
            SyncReceiptOutcome.Conflict(listOf(review.localHead, plan.head)), a.clock))
        assertEquals(SyncReceiptOutcome.Stored, a.reviews.storeRemoteInput(plan, staged).outcome)
        assertEquals(SyncReviewRecord.State.READY, a.store.review(review.id)?.state)
        assertEquals(SyncReceiptOutcome.Stored, a.store.receipt(plan.id)?.outcome)
    }

    @Test
    fun interruptedWantBranchResumesAtTheNextEncounter() {
        val review = conflict()
        val (plan, staged) = b.branch(doc, a)
        a.adapter.failNextStore = true
        assertThrows(SyncAdapterException::class.java) { a.reviews.storeRemoteInput(plan, staged) }
        assertNull(a.store.receipt(plan.id))
        assertEquals(SyncReviewRecord.State.WAITING, a.store.review(review.id)?.state)
        assertNull(a.store.revision(doc, plan.head))

        assertEquals(SyncReceiptOutcome.Stored, a.reviews.storeRemoteInput(plan, staged).outcome)
        assertEquals(SyncReviewRecord.State.READY, a.store.review(review.id)?.state)
    }

    /** PRD «Conflicto sin conexión»: capture, disconnect, restart, resolve offline, reconnect; no extra copy on retry. */
    @Test
    fun offlineConflictResolvesAfterRestartWithoutExtraCopies() {
        val review = conflict()
        val (planB, stagedB) = b.branch(doc, a)
        a.reviews.storeRemoteInput(planB, stagedB)
        val reviewB = b.reviews.open(doc, planB.head, review.localHead, a.pin)
        assertEquals("both sides key the review by doc and unordered pair", review.id, reviewB.id)
        val (planA, stagedA) = a.branch(doc, b)
        b.reviews.storeRemoteInput(planA, stagedA)

        a.store = a.store.restarted()
        val pending = a.reviews.pending()
        assertEquals(listOf(review.id), pending.map { it.id })
        assertEquals(SyncReviewRecord.State.READY, pending.first().state)

        val resolution = a.reviews.resolve(review.id, SyncReviewChoice.KEEP_REMOTE, a.everything)
        assertEquals(listOf(review.localHead, review.remoteHead).sorted(), resolution.revision.parents)
        assertEquals(resolution.revision.rev, a.store.heads(doc).first().rev)
        assertEquals("B version", a.adapter.notes[doc])
        assertNull(resolution.fork)

        assertEquals(resolution, a.reviews.resolve(review.id, SyncReviewChoice.KEEP_REMOTE, a.everything))
        assertEquals(1, a.adapter.resolveCalls)
        assertEquals(1, a.adapter.notes.size)

        b.store.saveRevision(a.store.revision(doc, review.localHead)!!)
        assertEquals(SyncReconcileAction.Pull, b.decide(doc, a))
        b.receive(resolution.revision, a)
        assertEquals(SyncReconcileAction.Acknowledge, b.decide(doc, a))
    }

    @Test
    fun keepBothForksUnderAStableDocumentId() {
        val review = conflict()
        val (plan, staged) = b.branch(doc, a)
        a.reviews.storeRemoteInput(plan, staged)
        val resolution = a.reviews.resolve(review.id, SyncReviewChoice.KEEP_BOTH, a.everything)
        val fork = resolution.fork!!
        assertEquals(SyncDerivedId.fork(a.store.installation(), review.id), fork.doc)
        assertEquals(fork.doc, a.store.logicalId(SyncReviewLedger.FORK_MAPPING, review.id.value))
        assertEquals(emptyList<WireUuid>(), fork.parents)
        assertEquals("A version", a.adapter.notes[doc])
        assertEquals("B version", a.adapter.notes[fork.doc])
        assertEquals(fork.rev, a.store.heads(fork.doc).first().rev)
        assertEquals(resolution, a.reviews.resolve(review.id, SyncReviewChoice.KEEP_BOTH, a.everything))

        assertEquals(SyncReconcileAction.Pull, b.decide(fork.doc, a))
        b.receive(fork, a)
        assertEquals("B version", b.adapter.notes[fork.doc])
        assertEquals(SyncReconcileAction.Acknowledge, b.decide(fork.doc, a))
    }

    @Test
    fun forkOutsideRecursiveScopeStaysLocalAndRevocationKeepsReviews() {
        val review = conflict()
        val (plan, staged) = b.branch(doc, a)
        a.reviews.storeRemoteInput(plan, staged)
        val fork = a.reviews.resolve(review.id, SyncReviewChoice.KEEP_BOTH, a.everything).fork!!

        val epoch = SyncDerivedId.uuid("epoch:1")
        val onlyNotebook = SyncGrant(
            b.pin, epoch, listOf(SyncMessage.SubscribeRoot(doc, false)), emptyList(), SyncGrantState.ACTIVE, a.clock,
        )
        a.store.saveGrant(onlyNotebook)
        assertTrue(a.reviews.propagates(doc, b.pin))
        assertFalse(a.reviews.propagates(fork.doc, b.pin))
        a.store.saveGrant(onlyNotebook.copy(outgoing = listOf(SyncMessage.SubscribeRoot(a.adapter.library, true))))
        assertTrue(a.reviews.propagates(fork.doc, b.pin))

        val reviewB = b.reviews.open(doc, plan.head, review.localHead, a.pin)
        val (planA, stagedA) = a.branch(doc, b)
        b.reviews.storeRemoteInput(planA, stagedA)
        b.store.saveGrant(
            SyncGrant(a.pin, epoch, listOf(SyncMessage.SubscribeRoot(doc, false)), emptyList(), SyncGrantState.REVOKED, b.clock),
        )
        assertFalse(b.reviews.propagates(doc, a.pin))
        assertEquals(listOf(reviewB.id), b.reviews.pending().map { it.id })
        b.reviews.resolve(reviewB.id, SyncReviewChoice.KEEP_LOCAL, b.everything)
    }

    @Test
    fun localWorkAdvancingRecomputesAgainstTheLatestHead() {
        val review = conflict()
        val (plan, staged) = b.branch(doc, a)
        a.reviews.storeRemoteInput(plan, staged)
        val newer = a.edit(doc, "A version, later")
        val recomputed = a.reviews.open(doc, newer.rev, plan.head, b.pin)
        assertEquals(review.id, recomputed.id)
        assertEquals(newer.rev, recomputed.localHead)
        assertEquals("the remote input is still durable", SyncReviewRecord.State.READY, recomputed.state)
        assertEquals(1, a.reviews.pending().size)

        val laterB = b.edit(doc, "B version, later")
        val waiting = a.reviews.open(doc, newer.rev, laterB.rev, b.pin)
        assertEquals(SyncReviewRecord.State.WAITING, waiting.state)
        assertThrows(SyncReconcileException.WaitingForOtherVersion::class.java) {
            a.reviews.resolve(waiting.id, SyncReviewChoice.KEEP_LOCAL, a.everything)
        }
        val (plan2, staged2) = b.branch(doc, a)
        a.reviews.storeRemoteInput(plan2, staged2)
        val resolution = a.reviews.resolve(waiting.id, SyncReviewChoice.KEEP_LOCAL, a.everything)
        assertEquals(listOf(newer.rev, laterB.rev).sorted(), resolution.revision.parents)
        assertEquals("A version, later", a.adapter.notes[doc])
    }

    @Test
    fun unknownBaseGoesToReview() {
        val c = TestDevice("c")
        c.edit(doc, "C only")
        assertEquals(SyncReconcileAction.Review(SyncReviewReason.UNKNOWN_BASE), a.decide(doc, c))
    }
}
