import Foundation

// First pairing of existing libraries (RFC «Bilateral grants»; PRD «Existing libraries») and stale move groups (RFC
// «Lienzo moves across grants»). Kotlin twin: Duplicates.kt.

/// A local and a remote document that look alike (same kind and normalized title) but share no lineage: different
/// logical IDs, so nothing relates their histories. Shown before linking; kept independent unless the user confirms.
public struct SyncDuplicateCandidate: Equatable, Sendable {
    public var local: WireUUID
    public var remote: WireUUID
    public var kind: SyncRootKind
    public var localTitle: String
    public var remoteTitle: String

    public init(local: WireUUID, remote: WireUUID, kind: SyncRootKind, localTitle: String, remoteTitle: String) {
        self.local = local
        self.remote = remote
        self.kind = kind
        self.localTitle = localTitle
        self.remoteTitle = remoteTitle
    }
}

public enum SyncDuplicates {
    /// Mapping namespace in `SyncStore.map`: local = the document's previous logical ID, logical = the linked remote ID.
    public static let linkMapping = "sync.link"

    /// Title comparison key: Unicode NFC, whitespace runs collapsed to one space and trimmed, lowercased (root locale).
    /// Display only: titles never decide lineage on their own.
    public static func normalizedTitle(_ title: String) -> String {
        let nfc = title.precomposedStringWithCanonicalMapping
        let words = nfc.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        return words.joined(separator: " ").lowercased()
    }

    /// Suspected duplicates after library-scope activation and before the first transfer: every pair of a local and a
    /// remote folder or document with the same kind and normalized title whose logical IDs differ. A document either
    /// side lists under the same ID already shares its lineage and is never a candidate. Library roots are excluded
    /// (both libraries are unioned). Sorted by (local, remote).
    public static func suspected(local: [SyncRoot], remote: [SyncMessage.RootEntry]) -> [SyncDuplicateCandidate] {
        let localIDs = Set(local.map(\.id))
        let remoteIDs = Set(remote.map(\.id))
        var byKey: [String: [SyncMessage.RootEntry]] = [:]
        for r in remote where r.kind != .library && !localIDs.contains(r.id) {
            byKey["\(r.kind.rawValue)\u{0}\(normalizedTitle(r.title))", default: []].append(r)
        }
        var out: [SyncDuplicateCandidate] = []
        for l in local where l.kind != .library && !remoteIDs.contains(l.id) {
            for r in byKey["\(l.kind.rawValue)\u{0}\(normalizedTitle(l.title))"] ?? [] {
                out.append(SyncDuplicateCandidate(local: l.id, remote: r.id, kind: l.kind, localTitle: l.title,
                                                  remoteTitle: r.title))
            }
        }
        return out.sorted { ($0.local, $0.remote) < ($1.local, $1.remote) }
    }

    /// The parentless revision a confirmed link gives the local content under the remote ID. Stable on retry.
    public static func linkRevision(installation: WireUUID, remote: WireUUID) -> WireUUID {
        SyncDerivedID.uuid("link:\(installation.string):\(remote.string)")
    }

    /// Confirmed link (the user said the two are the same document). The local document takes the remote logical ID
    /// (`SyncAdapter.relink`) under a fresh revision without parents, so the next comparison finds disjoint histories
    /// (unknown base) and opens a review: never a silent merge. The previous ID is kept in `sync.link`. A retry returns
    /// the same revision. Refused when this device already holds the remote document.
    @discardableResult
    public static func link(_ candidate: SyncDuplicateCandidate, store: SyncStore, adapter: SyncAdapter) throws
        -> SyncStoredRevision {
        try store.transaction {
            let installation = try store.installation()
            let rev = linkRevision(installation: installation, remote: candidate.remote)
            let heads = try store.heads(doc: candidate.remote)
            if let head = heads.first(where: { $0.rev == rev }) { return head }
            guard heads.isEmpty, candidate.local != candidate.remote else {
                throw SyncAdapterError(.invalidObject, "link.remote")
            }
            try adapter.relink(doc: candidate.local, to: candidate.remote)
            try store.map(kind: linkMapping, local: candidate.local.string, logical: candidate.remote)
            let ledger = SyncReviewLedger(store: store, adapter: adapter)
            return try ledger.commit(doc: candidate.remote, rev: rev, parents: [], author: installation,
                                     visibility: SyncVisibility(documents: [candidate.remote]), kind: nil)
        }
    }

    /// The remote ID a local document was linked to, if any.
    public static func linkedRemote(of local: WireUUID, store: SyncStore) throws -> WireUUID? {
        try store.logicalID(kind: linkMapping, local: local.string)
    }
}

/// Move groups (RFC «Lienzo moves across grants»): a group commits only when every visible member's local head is
/// still the plan's base. A stale base holds the whole group for review with the prior graph intact.
public enum SyncMoveGroupCheck {
    public struct Member: Equatable, Sendable {
        public var doc: WireUUID
        /// The plan's base (nil for a document new to this device).
        public var base: WireUUID?
        /// The incoming head for this member.
        public var head: WireUUID
        public init(doc: WireUUID, base: WireUUID?, head: WireUUID) {
            self.doc = doc
            self.base = base
            self.head = head
        }
    }

    public enum Verdict: Equatable, Sendable {
        case commit
        /// Members whose local head moved past the base (ascending). Nothing of the group is applied.
        case review(stale: [WireUUID])
    }

    public static func evaluate(_ members: [Member], localHead: (WireUUID) throws -> WireUUID?) rethrows -> Verdict {
        var stale: [WireUUID] = []
        for m in members where try localHead(m.doc) != m.base { stale.append(m.doc) }
        return stale.isEmpty ? .commit : .review(stale: stale.sorted())
    }

    /// Checks the group against the store's heads and, when stale, opens a review for every stale member that holds a
    /// local head (keyed by its head pair, so a retry reuses it). Heads never move here.
    public static func hold(_ members: [Member], peer: SHA256Hex, ledger: SyncReviewLedger) throws
        -> (verdict: Verdict, reviews: [SyncReviewRecord]) {
        let store = ledger.store
        let verdict = try evaluate(members) { try store.heads(doc: $0).first?.rev }
        guard case .review(let stale) = verdict else { return (verdict, []) }
        var reviews: [SyncReviewRecord] = []
        for doc in stale {
            guard let member = members.first(where: { $0.doc == doc }),
                  let local = try store.heads(doc: doc).first else { continue }
            reviews.append(try ledger.open(doc: doc, localHead: local.rev, remoteHead: member.head, peer: peer))
        }
        return (verdict, reviews)
    }
}

extension SyncAdapter {
    /// Gives the local document `doc` the logical ID `remote` (a confirmed duplicate link). Default: unsupported.
    public func relink(doc: WireUUID, to remote: WireUUID) throws {
        throw SyncNotImplemented("\(Self.self).relink")
    }
}
