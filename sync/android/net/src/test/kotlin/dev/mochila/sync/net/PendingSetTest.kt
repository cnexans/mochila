package dev.mochila.sync.net

import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncHeadKind
import dev.mochila.sync.SyncReviewRecord
import dev.mochila.sync.SyncStore
import dev.mochila.sync.SyncStoredRevision
import dev.mochila.sync.WireUuid
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * Fix round 2 (twin of SyncControllerTests.testADivergentRoundOpensReviewsOnBothDevices' last checks): a document in
 * an open review waits on the user's decision, not on the next encounter, so it is not pending.
 */
class PendingSetTest {
    private val peer = Sha256Hex.parse("a".repeat(64))!!
    private val other = Sha256Hex.parse("b".repeat(64))!!
    private val reviewed = WireUuid.random()
    private val edited = WireUuid.random()
    private val resolved = WireUuid.random()

    private fun store(reviews: List<SyncReviewRecord>): SyncStore = object : SyncStore by TestStore() {
        override fun heads(doc: WireUuid) =
            listOf(SyncStoredRevision(doc, WireUuid.random(), emptyList(), peer, SyncHeadKind.UPDATE, WireUuid.random()))
        override fun acknowledgedHead(peer: Sha256Hex, doc: WireUuid): WireUuid? = null
        override fun reviews() = reviews
    }

    private fun review(doc: WireUuid, state: SyncReviewRecord.State, with: Sha256Hex = peer) =
        SyncReviewRecord(WireUuid.random(), doc, WireUuid.random(), WireUuid.random(), with, state, 0)

    @Test
    fun aDocumentInAnOpenReviewIsNotPending() {
        val store = store(
            listOf(
                review(reviewed, SyncReviewRecord.State.READY),
                review(resolved, SyncReviewRecord.State.RESOLVED),
                review(edited, SyncReviewRecord.State.READY, with = other),
            ),
        )
        val docs = listOf(reviewed, edited, resolved)
        assertEquals(setOf(edited, resolved), SyncController.pendingSet(docs, peer, store, TestAdapter()))
        assertEquals(setOf(reviewed), SyncController.reviewed(peer, store))
    }
}
