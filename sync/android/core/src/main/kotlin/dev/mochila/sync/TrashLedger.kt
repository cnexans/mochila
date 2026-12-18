package dev.mochila.sync

/**
 * Deletion retention and restore (RFC «Deletion and restore»). Twin of TrashLedger.swift.
 *
 * Received deletions keep their payloads for 30 days from local receipt; the compact marker stays after expiry, so a
 * long-offline peer cannot resurrect the content. A restore is a descendant of the deletion.
 */
class SyncTrashLedger(
    val store: SyncStore,
    val adapter: SyncAdapter,
    private val nowMillis: () -> Long = System::currentTimeMillis,
) {
    /**
     * Records a deletion applied or made on this device (call inside the apply transaction). Idempotent: a replay
     * keeps the original receipt time, so the retention never restarts.
     */
    fun recordDeletion(doc: WireUuid, deletion: WireUuid, affected: List<WireUuid>): SyncTrashMarker {
        store.trashMarkers().firstOrNull { it.doc == doc && it.deletion == deletion }?.let { return it }
        val marker = SyncTrashMarker(doc, deletion, affected.sorted(), nowMillis(), restorable = true)
        store.saveTrashMarker(marker)
        return marker
    }

    /** The marker of the document's current deletion head, if the document is deleted here. */
    fun marker(doc: WireUuid): SyncTrashMarker? {
        val heads = store.heads(doc).map { it.rev }
        return store.trashMarkers().firstOrNull { it.doc == doc && it.deletion in heads }
    }

    /** The marker state [SyncReconciler.decide] needs for a document whose local head is a deletion. */
    fun markerState(doc: WireUuid): SyncMarkerState? {
        val marker = marker(doc) ?: return null
        return if (marker.restorable && nowMillis() < marker.expiresAtMillis) SyncMarkerState.RESTORABLE
        else SyncMarkerState.EXPIRED
    }

    /** Documents currently in trash (head still at the deletion), by document ID. */
    fun trashed(): List<SyncTrashMarker> = store.trashMarkers()
        .filter { marker -> store.heads(marker.doc).any { it.rev == marker.deletion } }
        .sortedBy { it.doc }

    /**
     * Restores a trashed document: the adapter brings it back and the engine records a `restore` revision whose
     * parent is the deletion. A retry returns the same revision.
     */
    fun restore(doc: WireUuid, visibility: SyncVisibility): SyncStoredRevision =
        // Serialized with session capture and apply (review round 3; twin of TrashLedger.swift).
        synchronized(SessionRunner.CAPTURE_LOCK) { restoreLocked(doc, visibility) }

    private fun restoreLocked(doc: WireUuid, visibility: SyncVisibility): SyncStoredRevision = store.transaction {
        val installation = store.installation()
        val head = store.heads(doc).firstOrNull()
        if (head != null && head.kind == SyncHeadKind.RESTORE && head.parents.size == 1 &&
            head.rev == SyncDerivedId.restore(installation, head.parents[0])
        ) {
            return@transaction head
        }
        val marker = marker(doc)
        if (marker == null || !marker.restorable || nowMillis() >= marker.expiresAtMillis) {
            throw SyncReconcileException.NotRestorable(doc)
        }
        adapter.restore(doc)
        SyncReviewLedger(store, adapter, nowMillis).commit(
            doc, SyncDerivedId.restore(installation, marker.deletion), listOf(marker.deletion), installation,
            visibility, SyncHeadKind.RESTORE,
        )
    }

    /**
     * Purges payloads whose retention ended, never earlier and never while a review pins the document. Markers stay
     * (no compaction yet). Returns the purged documents.
     */
    fun maintenance(pinned: Set<WireUuid>): List<WireUuid> {
        val t = nowMillis()
        val purged = ArrayList<WireUuid>()
        for (marker in trashed()) {
            if (!marker.restorable || t < marker.expiresAtMillis || marker.doc in pinned) continue
            // Serialized with session capture and apply (the host runs it beside rounds, off the main thread).
            synchronized(SessionRunner.CAPTURE_LOCK) {
                store.transaction {
                    adapter.purge(marker.doc)
                    store.saveTrashMarker(marker.copy(restorable = false))
                }
            }
            purged += marker.doc
        }
        return purged
    }

    companion object {
        private const val DAY_MILLIS = 24L * 60 * 60 * 1000

        /** Whole days left before the payload of `marker` expires, rounded up; 0 once expired. */
        fun daysLeft(marker: SyncTrashMarker, nowMillis: Long): Long {
            val remaining = marker.expiresAtMillis - nowMillis
            if (!marker.restorable || remaining <= 0) return 0
            return (remaining + DAY_MILLIS - 1) / DAY_MILLIS
        }
    }
}
