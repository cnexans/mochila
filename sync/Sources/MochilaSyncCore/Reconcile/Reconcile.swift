import CryptoKit
import Foundation

// Reconciliation decisions (RFC «Reconciliation», «Deletion and restore»). Pure functions over a classified relation;
// the session (T2) calls them per document after SyncRevisionGraph.classify, and the review and trash ledgers act on
// the result. Kotlin twin: Reconcile.kt. Pinned by conformance/reconcile/.

/// UUIDs derived from a label, for IDs that must be stable on retry without extra state (WIRE.md «Derived IDs»):
/// the first 16 bytes of SHA-256(label) with the version nibble set to 8 and the RFC 4122 variant.
public enum SyncDerivedID {
    public static func uuid(_ label: String) -> WireUUID {
        var bytes = Array(Array(SHA256.hash(data: Data(label.utf8))).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x80
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        let h = Array(hex.utf8)
        func part(_ r: Range<Int>) -> String { String(decoding: h[r], as: UTF8.self) }
        return WireUUID("\(part(0..<8))-\(part(8..<12))-\(part(12..<16))-\(part(16..<20))-\(part(20..<32))")!
    }

    /// A review is keyed by document and the unordered head pair, so both peers and every retry name it alike.
    public static func review(doc: WireUUID, _ a: WireUUID, _ b: WireUUID) -> WireUUID {
        let (lo, hi) = a < b ? (a, b) : (b, a)
        return uuid("review:\(doc.string):\(lo.string):\(hi.string)")
    }

    /// The resolution revision of a review on this installation (two parents). Stable on retry, distinct per device.
    public static func resolution(installation: WireUUID, review: WireUUID) -> WireUUID {
        uuid("resolution:\(installation.string):\(review.string)")
    }

    /// The document ID of the branch kept under «Conservar ambas».
    public static func fork(installation: WireUUID, review: WireUUID) -> WireUUID {
        uuid("fork:\(installation.string):\(review.string)")
    }

    /// The first revision of that forked document.
    public static func forkRevision(installation: WireUUID, review: WireUUID) -> WireUUID {
        uuid("fork-rev:\(installation.string):\(review.string)")
    }

    /// The restore revision that descends from one deletion.
    public static func restore(installation: WireUUID, deletion: WireUUID) -> WireUUID {
        uuid("restore:\(installation.string):\(deletion.string)")
    }
}

/// Why a document goes to durable review instead of advancing.
public enum SyncReviewReason: String, CaseIterable, Sendable {
    /// Both sides moved on from one verified base and no conservative merge applies.
    case divergent
    /// Incomplete ancestry, disjoint histories or several bases.
    case unknownBase = "unknown_base"
    /// One side deleted the document while the other edited it.
    case editVersusDelete = "edit_versus_delete"
}

/// The local trash marker of a document whose current head is its deletion.
public enum SyncMarkerState: String, CaseIterable, Sendable {
    /// Payloads still restorable (within 30 days of local receipt).
    case restorable
    /// Payloads purged; only the compact marker remains. It still prevents resurrection.
    case expired
}

/// What to do with one document after comparing heads (RFC «Reconciliation» table).
public enum SyncReconcileAction: Equatable, Sendable {
    /// Same revision: acknowledge locally, transfer nothing.
    case acknowledge
    /// The local head is an ancestor of the remote one: apply the incoming plan.
    case pull
    /// The local head descends from the remote one: the peer advances (offer a plan).
    case push
    /// An explicit deletion descends from the local head: move the affected content to recoverable trash.
    case trash
    /// The local deletion marker wins over an older or expired-concurrent remote head: no resurrection; offer the
    /// deletion to the peer.
    case keepDeleted
    /// Retain both branches: CONFLICT, WANT_BRANCH and a review-mode plan.
    case review(SyncReviewReason)
    /// Request these revisions with WANT_HISTORY (ascending) and decide again.
    case requestHistory([WireUUID])
    /// Corrupt history: stop this document for the round.
    case abort(SyncRevisionRelation.Abort)

    /// Wire-ish label used by the conformance corpus.
    public var label: String {
        switch self {
        case .acknowledge: "acknowledge"
        case .pull: "pull"
        case .push: "push"
        case .trash: "trash"
        case .keepDeleted: "keep_deleted"
        case .review(let reason): "review:\(reason.rawValue)"
        case .requestHistory: "history"
        case .abort(let reason): "abort:\(reason.rawValue)"
        }
    }
}

public enum SyncReconciler {
    /// Decides one document. `local` is nil when this device holds no head for it. `marker` describes the local trash
    /// marker when the local head is a deletion this device holds a marker for.
    public static func decide(relation: SyncRevisionRelation?, localKind: SyncHeadKind?, remoteKind: SyncHeadKind,
                              marker: SyncMarkerState?) -> SyncReconcileAction {
        guard let relation, let localKind else {
            // Content new to this device. A deletion of something never held trashes nothing.
            return remoteKind == .delete || remoteKind == .exit ? .acknowledge : .pull
        }
        switch relation {
        case .same:
            return .acknowledge
        case .ancestor:
            return remoteKind == .delete ? .trash : .pull
        case .descendant:
            return localKind == .delete ? .keepDeleted : .push
        case .needsHistory(let missing):
            return .requestHistory(missing)
        case .abort(let reason):
            return .abort(reason)
        case .divergent, .unknownBase:
            let localDeleted = localKind == .delete
            let remoteDeleted = remoteKind == .delete
            if localDeleted != remoteDeleted {
                // A long-offline peer cannot resurrect content whose payload already expired here.
                if localDeleted && marker == .expired { return .keepDeleted }
                return .review(.editVersusDelete)
            }
            if case .divergent = relation { return .review(.divergent) }
            return .review(.unknownBase)
        }
    }
}

/// Subtree deletions (RFC «Deletion and restore»): every affected descendant is checked for concurrent work first.
public enum SyncSubtreeCheck {
    public enum Verdict: Equatable, Sendable {
        /// Apply the whole deletion: these held documents move to trash together (ascending).
        case apply(trash: [WireUUID])
        /// Concurrent work below the deleted root: hold the whole subtree for review; apply nothing.
        case hold(diverged: [WireUUID])
        /// Ancestry is missing for these documents: fetch it and check again.
        case needsHistory([WireUUID: [WireUUID]])
    }

    /// The documents a revision deletes on this device: the deleted document and its `affected` IDs that this device
    /// holds. Only `delete` manifests delete; dropping a reference in an update never deletes its target.
    public static func deletedDocuments(_ manifest: SyncManifest, held: Set<WireUUID>) -> [WireUUID] {
        guard manifest.kind == .delete else { return [] }
        return Set([manifest.doc] + manifest.affected).intersection(held).sorted()
    }

    /// `actions` holds the decision for each held document of the subtree (the deleted root included), computed
    /// against the peer's advertised head for it. A held document without an entry was never seen by the deleting
    /// peer: concurrent work, so it holds the subtree.
    public static func evaluate(documents: [WireUUID], actions: [WireUUID: SyncReconcileAction]) -> Verdict {
        var missing: [WireUUID: [WireUUID]] = [:]
        var diverged: [WireUUID] = []
        var trash: [WireUUID] = []
        for doc in documents.sorted() {
            switch actions[doc] {
            case .requestHistory(let revs): missing[doc] = revs
            case .trash: trash.append(doc)
            case .acknowledge, .keepDeleted: break
            case .pull, .push, .review, .abort, .none: diverged.append(doc)
            }
        }
        if !missing.isEmpty { return .needsHistory(missing) }
        if !diverged.isEmpty { return .hold(diverged: diverged) }
        return .apply(trash: trash)
    }
}

/// Matching acknowledgments to plans (WIRE «Planning and receipts»): all fields must agree.
public enum SyncReceiptCheck {
    public static func matches(_ receipt: SyncMessage.Receipt, _ plan: SyncMessage.Plan) -> Bool {
        receipt.id == plan.id && receipt.doc == plan.doc && receipt.head == plan.head
            && receipt.manifestHash == plan.manifestHash
    }

    /// A replayed plan ID: the stored receipt when the metadata is identical (returned unchanged, nothing rewritten),
    /// nil for a new plan, and `replayMismatch` when the ID is reused with changed metadata.
    public static func replay(_ plan: SyncMessage.Plan, peer: SHA256Hex, stored: SyncStoredReceipt?) throws
        -> SyncStoredReceipt? {
        guard let stored else { return nil }
        guard stored.peer == peer, stored.doc == plan.doc, stored.head == plan.head,
              stored.manifestHash == plan.manifestHash else {
            throw SyncReconcileError.replayMismatch(plan: plan.id)
        }
        return stored
    }
}

/// Failures of the reconciliation layer. `code` is the ERROR to send when the failure concerns a peer's plan.
public enum SyncReconcileError: Error, Equatable, Sendable {
    /// One input is not durable yet («Esperando la otra versión»): resolution is disabled.
    case waitingForOtherVersion(review: WireUUID)
    case unknownReview(WireUUID)
    /// A plan ID reused with different metadata.
    case replayMismatch(plan: WireUUID)
    /// A review input arrived under an apply-mode plan, or its manifest does not match the plan.
    case invalidReviewPlan(plan: WireUUID)
    /// The document is not in trash, or its payload expired.
    case notRestorable(doc: WireUUID)

    public var code: SyncErrorCode? {
        switch self {
        case .replayMismatch, .invalidReviewPlan: .invalidObject
        case .waitingForOtherVersion, .unknownReview, .notRestorable: nil
        }
    }
}
