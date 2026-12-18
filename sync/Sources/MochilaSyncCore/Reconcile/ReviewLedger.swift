import Foundation

/// The outcome of resolving a review: the two-parent revision now at the head of the document and, for «Conservar
/// ambas», the forked document with its first revision.
public struct SyncResolution: Equatable, Sendable {
    public var review: WireUUID
    public var doc: WireUUID
    public var revision: SyncStoredRevision
    public var fork: SyncStoredRevision?

    public init(review: WireUUID, doc: WireUUID, revision: SyncStoredRevision, fork: SyncStoredRevision?) {
        self.review = review
        self.doc = doc
        self.revision = revision
        self.fork = fork
    }
}

/// Durable review (RFC «Durable review»; REVIEW.md P0-2) over `SyncStore` and `SyncAdapter`.
///
/// - `open` records a review keyed by document and the unordered head pair, in state `waiting`.
/// - `storeRemoteInput` persists the remote snapshot of a review-mode plan, the revision and manifest, the review
///   (now `ready`) and a STORED receipt in one transaction. Heads and the applied cursor never move.
/// - `resolve` refuses until the review is `ready`, then commits the choice, the fork mapping and the outgoing
///   two-parent revision together. IDs are derived, so a retry reuses them and creates no extra copy.
///
/// Kotlin twin: `SyncReviewLedger` in ReviewLedger.kt.
public final class SyncReviewLedger {
    public let store: SyncStore
    public let adapter: SyncAdapter
    private let now: () -> Date

    /// Mapping namespaces in `SyncStore.map` (local = review ID).
    public static let forkMapping = "sync.fork"
    public static let resolutionMapping = "sync.resolution"

    public init(store: SyncStore, adapter: SyncAdapter, now: @escaping () -> Date = Date.init) {
        self.store = store
        self.adapter = adapter
        self.now = now
    }

    /// Reviews not resolved yet, oldest first.
    public func pending() throws -> [SyncReviewRecord] {
        try store.reviews().filter { $0.state != .resolved }
            .sorted { ($0.openedAt, $0.id) < ($1.openedAt, $1.id) }
    }

    /// Documents whose review inputs are pinned: exempt from trash cleanup until resolved.
    public func pinnedDocuments() throws -> Set<WireUUID> {
        Set(try pending().map(\.doc))
    }

    /// Opens (or returns) the review for this document and pair. When this device's work advanced past an open
    /// review's local input, the review keeps its ID and remote input and is recomputed against the latest head; when
    /// the peer's branch advanced, the new remote input is not durable yet, so the review waits again.
    @discardableResult
    public func open(doc: WireUUID, localHead: WireUUID, remoteHead: WireUUID, peer: SHA256Hex) throws
        -> SyncReviewRecord {
        try store.transaction {
            let id = SyncDerivedID.review(doc: doc, localHead, remoteHead)
            if let existing = try store.review(id: id) { return existing }
            if var open = try pending().first(where: { $0.doc == doc && $0.peer == peer }) {
                if open.remoteHead != remoteHead { open.state = .waiting }
                open.localHead = localHead
                open.remoteHead = remoteHead
                try store.saveReview(open)
                return open
            }
            let review = SyncReviewRecord(id: id, doc: doc, localHead: localHead, remoteHead: remoteHead, peer: peer,
                                          state: .waiting, openedAt: now())
            try store.saveReview(review)
            return review
        }
    }

    /// Stores the remote input of a review-mode plan whose manifest and closure are staged and validated (types,
    /// scope, hashes, asset closure and capacity were checked as for apply). Returns the STORED receipt to send; a
    /// replay returns the same receipt without writing. `history` is the remote ancestry fetched with WANT_HISTORY for
    /// this document; it is kept with the revision, so this device can serve it to a third device (relay duty).
    public func storeRemoteInput(plan: SyncMessage.Plan, revision: SyncStagedRevision,
                                 history: [SyncRevisionRecord] = []) throws -> SyncStoredReceipt {
        // Only final receipts replay (WIRE «Session engine» 10): a plan once answered CONFLICT or rejected is decided
        // again, so a review that opens later for the same pair of heads stores its input (review round 3).
        if let stored = try SyncReceiptCheck.replay(plan, peer: revision.peer, stored: store.receipt(plan: plan.id)),
           stored.outcome == .committed || stored.outcome == .stored {
            return stored
        }
        guard plan.mode == .review, revision.manifest.doc == plan.doc, revision.manifest.rev == plan.head,
              revision.digest == plan.manifestHash, revision.staging.contains(revision.digest) else {
            throw SyncReconcileError.invalidReviewPlan(plan: plan.id)
        }
        let manifestBytes = try revision.staging.data(revision.digest)
        return try store.transaction {
            var review: SyncReviewRecord
            if let open = try pending().first(where: { $0.doc == plan.doc && $0.peer == revision.peer
                && $0.remoteHead == plan.head }) {
                review = open
            } else if let local = try store.heads(doc: plan.doc).first {
                review = try open(doc: plan.doc, localHead: local.rev, remoteHead: plan.head, peer: revision.peer)
            } else {
                throw SyncReconcileError.invalidReviewPlan(plan: plan.id)
            }
            review.state = .ready
            try adapter.storeReviewInput(revision, review: review)
            try store.saveManifest(manifestBytes, digest: revision.digest)
            if !history.isEmpty { try store.saveHistory(doc: plan.doc, records: history) }
            let m = revision.manifest
            try store.saveRevision(SyncStoredRevision(doc: m.doc, rev: m.rev, parents: m.parents,
                                                      digest: revision.digest, kind: m.kind, author: m.author))
            try store.saveReview(review)
            let receipt = SyncStoredReceipt(plan: plan.id, peer: revision.peer, doc: plan.doc, head: plan.head,
                                            manifestHash: plan.manifestHash, outcome: .stored, at: now())
            try store.saveReceipt(receipt)
            return receipt
        }
    }

    /// Resolves a ready review offline. Choosing one side produces a revision with both parents; «Conservar ambas»
    /// also forks the remote branch under a fresh document ID. Retrying returns the same resolution.
    /// Serialized with session capture and apply (review round 3): a capture between reading the head and saving its
    /// child would otherwise overwrite the two-parent resolution head with a sibling, orphaning the resolution.
    public func resolve(id: WireUUID, choice: SyncReviewChoice, visibility: SyncVisibility) throws -> SyncResolution {
        try SessionRunner.captureLock.withLock { try resolveLocked(id: id, choice: choice, visibility: visibility) }
    }

    private func resolveLocked(id: WireUUID, choice: SyncReviewChoice, visibility: SyncVisibility) throws -> SyncResolution {
        try store.transaction {
            guard var review = try store.review(id: id) else { throw SyncReconcileError.unknownReview(id) }
            let installation = try store.installation()
            let revID = SyncDerivedID.resolution(installation: installation, review: id)
            if review.state == .resolved {
                // A superseded review maps to the head that already contained both inputs.
                let resolved = try store.logicalID(kind: Self.resolutionMapping, local: id.string) ?? revID
                guard let revision = try store.revision(doc: review.doc, rev: resolved) else {
                    throw SyncReconcileError.unknownReview(id)
                }
                var fork: SyncStoredRevision?
                if let forkDoc = try store.logicalID(kind: Self.forkMapping, local: id.string) {
                    fork = try store.revision(doc: forkDoc, rev: SyncDerivedID.forkRevision(installation: installation,
                                                                                            review: id))
                }
                return SyncResolution(review: id, doc: review.doc, revision: revision, fork: fork)
            }
            guard review.state == .ready else { throw SyncReconcileError.waitingForOtherVersion(review: id) }
            // The head may have moved since the review opened: a local edit captured later, or a fast-forward to a
            // peer's resolution. The resolution never drops the current head from the ancestry.
            var localParent = review.localHead
            if let current = try store.heads(doc: review.doc).first, current.rev != review.localHead {
                let ancestors = try self.ancestors(doc: review.doc, of: current.rev)
                if ancestors.contains(review.remoteHead) && ancestors.contains(review.localHead) {
                    try supersede(review, by: current.rev)
                    return SyncResolution(review: id, doc: review.doc, revision: current, fork: nil)
                }
                // Moved sideways: the next round compares the new head and reopens the review against it.
                guard ancestors.contains(review.localHead) else { throw SyncReconcileError.waitingForOtherVersion(review: id) }
                localParent = current.rev
            }

            var forkDoc: WireUUID?
            if choice == .keepBoth {
                let doc = try store.logicalID(kind: Self.forkMapping, local: id.string)
                    ?? SyncDerivedID.fork(installation: installation, review: id)
                try store.map(kind: Self.forkMapping, local: id.string, logical: doc)
                forkDoc = doc
            }
            try adapter.resolve(review, choice: choice, fork: forkDoc)

            review.localHead = localParent
            let parents = [localParent, review.remoteHead].sorted()
            let revision = try commit(doc: review.doc, rev: revID, parents: parents, author: installation,
                                      visibility: visibility, kind: nil)
            try store.map(kind: Self.resolutionMapping, local: id.string, logical: revID)
            var fork: SyncStoredRevision?
            if let forkDoc {
                var forkVisibility = visibility
                forkVisibility.documents.insert(forkDoc)
                fork = try commit(doc: forkDoc, rev: SyncDerivedID.forkRevision(installation: installation, review: id),
                                  parents: [], author: installation, visibility: forkVisibility, kind: nil)
            }
            review.state = .resolved
            try store.saveReview(review)
            return SyncResolution(review: id, doc: review.doc, revision: revision, fork: fork)
        }
    }

    /// Closes every open review of `doc` whose two inputs are both ancestors of (or equal to) `head`: the document
    /// already moved past the divergence (a peer's resolution applied as a fast-forward), so the review is obsolete.
    /// It is marked resolved and maps to `head`. Runs in the apply transaction.
    public func supersede(doc: WireUUID, head: WireUUID) throws {
        let open = try pending().filter { $0.doc == doc }
        guard !open.isEmpty else { return }
        let ancestors = try self.ancestors(doc: doc, of: head)
        for review in open where ancestors.contains(review.localHead) && ancestors.contains(review.remoteHead) {
            try supersede(review, by: head)
        }
    }

    private func supersede(_ review: SyncReviewRecord, by head: WireUUID) throws {
        var r = review
        r.state = .resolved
        try store.saveReview(r)
        try store.map(kind: Self.resolutionMapping, local: r.id.string, logical: head)
    }

    private func ancestors(doc: WireUUID, of rev: WireUUID) throws -> Set<WireUUID> {
        Set(try store.ancestry(doc: doc, from: rev, budget: SyncRevisionGraph.maxRevisionsPerRound).map(\.rev)).union([rev])
    }

    /// Whether a document propagates to the peer: only under an active grant whose outgoing roots cover it (a fork
    /// outside recursive scope stays local until explicitly included). Revocation stops propagation; saved reviews
    /// and versions stay.
    public func propagates(doc: WireUUID, peer: SHA256Hex) throws -> Bool {
        guard let grant = try store.grant(peer: peer), grant.state == .active else { return false }
        return try adapter.documents(in: grant.outgoing).contains(doc)
    }

    /// Exports `doc` as `rev`, records it and makes it the head. `kind` overrides the exported kind (restore).
    func commit(doc: WireUUID, rev: WireUUID, parents: [WireUUID], author: WireUUID, visibility: SyncVisibility,
                kind: SyncHeadKind?) throws -> SyncStoredRevision {
        let exported = try adapter.export(doc: doc, rev: rev, parents: parents, author: author, visibility: visibility)
        var manifest = exported.manifest
        var bytes = exported.manifestBytes
        if let kind, manifest.kind != kind {
            manifest.kind = kind
            bytes = try SyncManifestCodec.encode(manifest)
        }
        let digest = SHA256Hex.digest(of: bytes)
        let stored = SyncStoredRevision(doc: doc, rev: rev, parents: parents, digest: digest, kind: manifest.kind,
                                        author: author)
        try store.saveManifest(bytes, digest: digest)
        try store.saveRevision(stored)
        try store.setHead(doc: doc, rev: rev)
        return stored
    }
}
