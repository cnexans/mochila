import Foundation

/// Deletion retention and restore (RFC «Deletion and restore»). Kotlin twin: `SyncTrashLedger`.
///
/// Received deletions keep their payloads for 30 days from local receipt; the compact marker stays after expiry, so a
/// long-offline peer cannot resurrect the content. A restore is a descendant of the deletion.
public final class SyncTrashLedger {
    public let store: SyncStore
    public let adapter: SyncAdapter
    private let now: () -> Date

    public init(store: SyncStore, adapter: SyncAdapter, now: @escaping () -> Date = Date.init) {
        self.store = store
        self.adapter = adapter
        self.now = now
    }

    /// Records a deletion applied or made on this device (call inside the apply transaction). Idempotent: a replay
    /// keeps the original receipt time, so the retention never restarts.
    @discardableResult
    public func recordDeletion(doc: WireUUID, deletion: WireUUID, affected: [WireUUID]) throws -> SyncTrashMarker {
        if let existing = try store.trashMarkers().first(where: { $0.doc == doc && $0.deletion == deletion }) {
            return existing
        }
        let marker = SyncTrashMarker(doc: doc, deletion: deletion, affected: affected.sorted(), receivedAt: now(),
                                     restorable: true)
        try store.saveTrashMarker(marker)
        return marker
    }

    /// The marker of the document's current deletion head, if the document is deleted here.
    public func marker(doc: WireUUID) throws -> SyncTrashMarker? {
        let heads = try store.heads(doc: doc).map(\.rev)
        return try store.trashMarkers().first { $0.doc == doc && heads.contains($0.deletion) }
    }

    /// The marker state `SyncReconciler.decide` needs for a document whose local head is a deletion.
    public func markerState(doc: WireUUID) throws -> SyncMarkerState? {
        guard let marker = try marker(doc: doc) else { return nil }
        return marker.restorable && now() < marker.expiresAt ? .restorable : .expired
    }

    /// Documents currently in trash (head still at the deletion), by document ID.
    public func trashed() throws -> [SyncTrashMarker] {
        var out: [SyncTrashMarker] = []
        for marker in try store.trashMarkers() {
            if try store.heads(doc: marker.doc).contains(where: { $0.rev == marker.deletion }) { out.append(marker) }
        }
        return out.sorted { $0.doc < $1.doc }
    }

    /// Whole days left before the payload of `marker` expires, rounded up; 0 once expired.
    public static func daysLeft(_ marker: SyncTrashMarker, now: Date) -> Int {
        let remaining = marker.expiresAt.timeIntervalSince(now)
        guard marker.restorable, remaining > 0 else { return 0 }
        return Int((remaining / 86_400).rounded(.up))
    }

    /// Restores a trashed document: the adapter brings it back and the engine records a `restore` revision whose
    /// parent is the deletion. A retry returns the same revision.
    /// Serialized with session capture and apply (review round 3): a round's capture reads the head, exports and saves
    /// a child of it; a restore committed in between would be overwritten by a sibling of the restore revision.
    public func restore(doc: WireUUID, visibility: SyncVisibility) throws -> SyncStoredRevision {
        try SessionRunner.captureLock.withLock { try restoreLocked(doc: doc, visibility: visibility) }
    }

    private func restoreLocked(doc: WireUUID, visibility: SyncVisibility) throws -> SyncStoredRevision {
        try store.transaction {
            let installation = try store.installation()
            if let head = try store.heads(doc: doc).first, head.kind == .restore,
               head.parents.count == 1,
               head.rev == SyncDerivedID.restore(installation: installation, deletion: head.parents[0]) {
                return head
            }
            guard let marker = try marker(doc: doc), marker.restorable, now() < marker.expiresAt else {
                throw SyncReconcileError.notRestorable(doc: doc)
            }
            try adapter.restore(doc: doc)
            let reviews = SyncReviewLedger(store: store, adapter: adapter, now: now)
            return try reviews.commit(doc: doc,
                                      rev: SyncDerivedID.restore(installation: installation, deletion: marker.deletion),
                                      parents: [marker.deletion], author: installation, visibility: visibility,
                                      kind: .restore)
        }
    }

    /// Purges payloads whose retention ended, never earlier and never while a review pins the document. Markers stay
    /// (no compaction yet). Returns the purged documents.
    @discardableResult
    public func maintenance(pinned: Set<WireUUID>) throws -> [WireUUID] {
        let t = now()
        var purged: [WireUUID] = []
        for var marker in try trashed() where marker.restorable && t >= marker.expiresAt && !pinned.contains(marker.doc) {
            // Serialized with session capture and apply (the host runs it beside rounds, off the main thread).
            try SessionRunner.captureLock.withLock { try store.transaction {
                try adapter.purge(doc: marker.doc)
                marker.restorable = false
                try store.saveTrashMarker(marker)
            } }
            purged.append(marker.doc)
        }
        return purged
    }
}
