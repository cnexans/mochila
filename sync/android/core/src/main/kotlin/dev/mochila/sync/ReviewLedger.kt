package dev.mochila.sync

/**
 * The outcome of resolving a review: the two-parent revision now at the head of the document and, for «Conservar
 * ambas», the forked document with its first revision.
 */
data class SyncResolution(
    val review: WireUuid,
    val doc: WireUuid,
    val revision: SyncStoredRevision,
    val fork: SyncStoredRevision?,
)

/**
 * Durable review (RFC «Durable review»; REVIEW.md P0-2) over [SyncStore] and [SyncAdapter]. Twin of
 * ReviewLedger.swift: `open` keys reviews by document and unordered head pair; `storeRemoteInput` persists the remote
 * snapshot, revision, manifest, review and STORED receipt in one transaction without moving heads; `resolve` refuses
 * until ready and commits the choice, fork mapping and two-parent revision together with derived, retry-stable IDs.
 */
class SyncReviewLedger(
    val store: SyncStore,
    val adapter: SyncAdapter,
    private val nowMillis: () -> Long = System::currentTimeMillis,
) {
    /** Reviews not resolved yet, oldest first. */
    fun pending(): List<SyncReviewRecord> = store.reviews()
        .filter { it.state != SyncReviewRecord.State.RESOLVED }
        .sortedWith(compareBy<SyncReviewRecord> { it.openedAtMillis }.thenBy { it.id })

    /** Documents whose review inputs are pinned: exempt from trash cleanup until resolved. */
    fun pinnedDocuments(): Set<WireUuid> = pending().map { it.doc }.toSet()

    /**
     * Opens (or returns) the review for this document and pair. When local work advanced past an open review's local
     * input, the review keeps its ID and remote input and is recomputed against the latest head; when the peer's
     * branch advanced, the new remote input is not durable yet, so the review waits again.
     */
    fun open(doc: WireUuid, localHead: WireUuid, remoteHead: WireUuid, peer: Sha256Hex): SyncReviewRecord =
        store.transaction {
            val id = SyncDerivedId.review(doc, localHead, remoteHead)
            store.review(id)?.let { return@transaction it }
            val open = pending().firstOrNull { it.doc == doc && it.peer == peer }
            if (open != null) {
                val state = if (open.remoteHead != remoteHead) SyncReviewRecord.State.WAITING else open.state
                val updated = open.copy(localHead = localHead, remoteHead = remoteHead, state = state)
                store.saveReview(updated)
                return@transaction updated
            }
            val review = SyncReviewRecord(id, doc, localHead, remoteHead, peer, SyncReviewRecord.State.WAITING, nowMillis())
            store.saveReview(review)
            review
        }

    /**
     * Stores the remote input of a review-mode plan whose manifest and closure are staged and validated (types,
     * scope, hashes, asset closure and capacity were checked as for apply). Returns the STORED receipt to send; a
     * replay returns the same receipt without writing. [history] is the remote ancestry fetched with WANT_HISTORY for
     * this document; it is kept with the revision, so this device can serve it to a third device (relay duty).
     */
    fun storeRemoteInput(
        plan: SyncMessage.Plan,
        revision: SyncStagedRevision,
        history: List<SyncRevisionRecord> = emptyList(),
    ): SyncStoredReceipt {
        // Only final receipts replay (WIRE «Session engine» 10): CONFLICT or rejected is decided again (review round 3).
        SyncReceiptCheck.replay(plan, revision.peer, store.receipt(plan.id))
            ?.takeIf { it.outcome == SyncReceiptOutcome.Committed || it.outcome == SyncReceiptOutcome.Stored }
            ?.let { return it }
        if (plan.mode != SyncPlanMode.REVIEW || revision.manifest.doc != plan.doc || revision.manifest.rev != plan.head ||
            revision.digest != plan.manifestHash || !revision.staging.contains(revision.digest)
        ) {
            throw SyncReconcileException.InvalidReviewPlan(plan.id)
        }
        val manifestBytes = revision.staging.data(revision.digest)
        return store.transaction {
            val found = pending().firstOrNull {
                it.doc == plan.doc && it.peer == revision.peer && it.remoteHead == plan.head
            }
            val base = found ?: store.heads(plan.doc).firstOrNull()?.let { open(plan.doc, it.rev, plan.head, revision.peer) }
                ?: throw SyncReconcileException.InvalidReviewPlan(plan.id)
            val review = base.copy(state = SyncReviewRecord.State.READY)
            adapter.storeReviewInput(revision, review)
            store.saveManifest(manifestBytes, revision.digest)
            if (history.isNotEmpty()) store.saveHistory(plan.doc, history)
            val m = revision.manifest
            store.saveRevision(SyncStoredRevision(m.doc, m.rev, m.parents, revision.digest, m.kind, m.author))
            store.saveReview(review)
            val receipt = SyncStoredReceipt(
                plan.id, revision.peer, plan.doc, plan.head, plan.manifestHash, SyncReceiptOutcome.Stored, nowMillis(),
            )
            store.saveReceipt(receipt)
            receipt
        }
    }

    /**
     * Resolves a ready review offline. Choosing one side produces a revision with both parents; «Conservar ambas»
     * also forks the remote branch under a fresh document ID. Retrying returns the same resolution.
     */
    fun resolve(id: WireUuid, choice: SyncReviewChoice, visibility: SyncVisibility): SyncResolution =
        // Serialized with session capture and apply (review round 3; twin of ReviewLedger.swift): a capture between
        // reading the head and saving its child would overwrite the resolution head with a sibling.
        synchronized(SessionRunner.CAPTURE_LOCK) { resolveLocked(id, choice, visibility) }

    private fun resolveLocked(id: WireUuid, choice: SyncReviewChoice, visibility: SyncVisibility): SyncResolution = store.transaction {
        val review = store.review(id) ?: throw SyncReconcileException.UnknownReview(id)
        val installation = store.installation()
        val revId = SyncDerivedId.resolution(installation, id)
        if (review.state == SyncReviewRecord.State.RESOLVED) {
            // A superseded review maps to the head that already contained both inputs.
            val resolved = store.logicalId(RESOLUTION_MAPPING, id.value) ?: revId
            val revision = store.revision(review.doc, resolved) ?: throw SyncReconcileException.UnknownReview(id)
            val fork = store.logicalId(FORK_MAPPING, id.value)?.let {
                store.revision(it, SyncDerivedId.forkRevision(installation, id))
            }
            return@transaction SyncResolution(id, review.doc, revision, fork)
        }
        if (review.state != SyncReviewRecord.State.READY) throw SyncReconcileException.WaitingForOtherVersion(id)
        // The head may have moved since the review opened (Swift twin documents it): never drop it from the ancestry.
        var localParent = review.localHead
        val current = store.heads(review.doc).firstOrNull()
        if (current != null && current.rev != review.localHead) {
            val ancestors = ancestors(review.doc, current.rev)
            if (review.remoteHead in ancestors && review.localHead in ancestors) {
                supersede(review, current.rev)
                return@transaction SyncResolution(id, review.doc, current, null)
            }
            if (review.localHead !in ancestors) throw SyncReconcileException.WaitingForOtherVersion(id)
            localParent = current.rev
        }

        val forkDoc = if (choice == SyncReviewChoice.KEEP_BOTH) {
            val doc = store.logicalId(FORK_MAPPING, id.value) ?: SyncDerivedId.fork(installation, id)
            store.map(FORK_MAPPING, id.value, doc)
            doc
        } else {
            null
        }
        adapter.resolve(review, choice, forkDoc)

        val parents = listOf(localParent, review.remoteHead).sorted()
        val revision = commit(review.doc, revId, parents, installation, visibility, null)
        store.map(RESOLUTION_MAPPING, id.value, revId)
        val fork = forkDoc?.let {
            commit(
                it, SyncDerivedId.forkRevision(installation, id), emptyList(), installation,
                SyncVisibility(visibility.documents + it), null,
            )
        }
        store.saveReview(review.copy(localHead = localParent, state = SyncReviewRecord.State.RESOLVED))
        SyncResolution(id, review.doc, revision, fork)
    }

    /** Closes every open review of [doc] whose two inputs are ancestors of [head] (Swift twin documents it). */
    fun supersede(doc: WireUuid, head: WireUuid) {
        val open = pending().filter { it.doc == doc }
        if (open.isEmpty()) return
        val ancestors = ancestors(doc, head)
        for (review in open) if (review.localHead in ancestors && review.remoteHead in ancestors) supersede(review, head)
    }

    private fun supersede(review: SyncReviewRecord, head: WireUuid) {
        store.saveReview(review.copy(state = SyncReviewRecord.State.RESOLVED))
        store.map(RESOLUTION_MAPPING, review.id.value, head)
    }

    private fun ancestors(doc: WireUuid, rev: WireUuid): Set<WireUuid> =
        store.ancestry(doc, rev, SyncRevisionGraph.MAX_REVISIONS_PER_ROUND).map { it.rev }.toSet() + rev

    /**
     * Whether a document propagates to the peer: only under an active grant whose outgoing roots cover it (a fork
     * outside recursive scope stays local until explicitly included). Revocation stops propagation; saved reviews
     * and versions stay.
     */
    fun propagates(doc: WireUuid, peer: Sha256Hex): Boolean {
        val grant = store.grant(peer) ?: return false
        if (grant.state != SyncGrantState.ACTIVE) return false
        return doc in adapter.documents(grant.outgoing)
    }

    /** Exports `doc` as `rev`, records it and makes it the head. `kind` overrides the exported kind (restore). */
    internal fun commit(
        doc: WireUuid,
        rev: WireUuid,
        parents: List<WireUuid>,
        author: WireUuid,
        visibility: SyncVisibility,
        kind: SyncHeadKind?,
    ): SyncStoredRevision {
        val exported = adapter.export(doc, rev, parents, author, visibility)
        var manifest = exported.manifest
        var bytes = exported.manifestBytes
        if (kind != null && manifest.kind != kind) {
            manifest = manifest.copy(kind = kind)
            bytes = SyncManifestCodec.encode(manifest)
        }
        val digest = Sha256Hex.digest(bytes)
        val stored = SyncStoredRevision(doc, rev, parents, digest, manifest.kind, author)
        store.saveManifest(bytes, digest)
        store.saveRevision(stored)
        store.setHead(doc, rev)
        return stored
    }

    companion object {
        /** Mapping namespaces in [SyncStore.map] (local = review ID). */
        const val FORK_MAPPING = "sync.fork"
        const val RESOLUTION_MAPPING = "sync.resolution"
    }
}
