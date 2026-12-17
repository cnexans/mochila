import Foundation
@testable import MochilaSyncCore

/// In-memory `SyncStore` for the reconciliation tests. `transaction` rolls the whole state back on a throw, like the
/// SQLite savepoint the real store uses; `restarted()` models a process restart over the same durable state.
final class MemorySyncStore: SyncStore {
    struct State {
        var installation: WireUUID
        var consent = false
        var paused = false
        var peers: [SHA256Hex: SyncPeer] = [:]
        var grants: [SHA256Hex: SyncGrant] = [:]
        var revisions: [String: SyncStoredRevision] = [:]
        var heads: [WireUUID: WireUUID] = [:]
        var acknowledged: [String: WireUUID] = [:]
        var manifests: [SHA256Hex: Data] = [:]
        var receipts: [WireUUID: SyncStoredReceipt] = [:]
        var mappings: [String: WireUUID] = [:]
        var pending: [SyncPendingTransfer] = []
        var reviews: [WireUUID: SyncReviewRecord] = [:]
        var markers: [String: SyncTrashMarker] = [:]
    }

    var state: State
    private var depth = 0

    init(installation: WireUUID) { state = State(installation: installation) }

    func restarted() -> MemorySyncStore {
        let copy = MemorySyncStore(installation: state.installation)
        copy.state = state
        return copy
    }

    var sql: SyncSQL { fatalError("not used by the reconciliation tests") }
    func enable() throws {}
    func isEnabled() throws -> Bool { true }
    func installation() throws -> WireUUID { state.installation }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        let saved = state
        depth += 1
        defer { depth -= 1 }
        do { return try body() } catch {
            state = saved
            throw error
        }
    }

    func consent() throws -> Bool { state.consent }
    func setConsent(_ granted: Bool) throws { state.consent = granted }
    func paused() throws -> Bool { state.paused }
    func setPaused(_ paused: Bool) throws { state.paused = paused }

    func peer(pin: SHA256Hex) throws -> SyncPeer? { state.peers[pin] }
    func peers() throws -> [SyncPeer] { Array(state.peers.values) }
    func trust(_ peer: SyncPeer) throws { state.peers[peer.pin] = peer }
    func forget(pin: SHA256Hex) throws {
        state.peers[pin] = nil
        state.grants[pin] = nil
    }
    func recordContact(pin: SHA256Hex, at: Date) throws { state.peers[pin]?.lastContact = at }

    func grant(peer: SHA256Hex) throws -> SyncGrant? { state.grants[peer] }
    func saveGrant(_ grant: SyncGrant) throws { state.grants[grant.peer] = grant }

    private func key(_ doc: WireUUID, _ rev: WireUUID) -> String { "\(doc.string)/\(rev.string)" }

    func saveRevision(_ revision: SyncStoredRevision) throws {
        if let known = state.revisions[key(revision.doc, revision.rev)] {
            guard known.digest == revision.digest else { throw SyncNotImplemented("digest mismatch") }
            return
        }
        state.revisions[key(revision.doc, revision.rev)] = revision
    }
    func revision(doc: WireUUID, rev: WireUUID) throws -> SyncStoredRevision? { state.revisions[key(doc, rev)] }
    func ancestry(doc: WireUUID, from rev: WireUUID, budget: Int) throws -> [SyncRevisionRecord] {
        var out: [SyncRevisionRecord] = []
        var queue = [rev]
        var seen = Set<WireUUID>()
        while let next = queue.popLast(), out.count < budget {
            guard seen.insert(next).inserted, let r = state.revisions[key(doc, next)] else { continue }
            out.append(r.record)
            queue.append(contentsOf: r.parents)
        }
        return out
    }
    func heads(doc: WireUUID) throws -> [SyncStoredRevision] {
        guard let rev = state.heads[doc], let r = state.revisions[key(doc, rev)] else { return [] }
        return [r]
    }
    func setHead(doc: WireUUID, rev: WireUUID) throws { state.heads[doc] = rev }
    func acknowledgedHead(peer: SHA256Hex, doc: WireUUID) throws -> WireUUID? {
        state.acknowledged["\(peer.string)/\(doc.string)"]
    }
    func setAcknowledgedHead(peer: SHA256Hex, doc: WireUUID, rev: WireUUID) throws {
        state.acknowledged["\(peer.string)/\(doc.string)"] = rev
    }
    func manifest(digest: SHA256Hex) throws -> Data? { state.manifests[digest] }
    func saveManifest(_ bytes: Data, digest: SHA256Hex) throws { state.manifests[digest] = bytes }

    func receipt(plan: WireUUID) throws -> SyncStoredReceipt? { state.receipts[plan] }
    func saveReceipt(_ receipt: SyncStoredReceipt) throws { state.receipts[receipt.plan] = receipt }

    func logicalID(kind: String, local: String) throws -> WireUUID? { state.mappings["\(kind)/\(local)"] }
    func localID(kind: String, logical: WireUUID) throws -> String? {
        state.mappings.first { $0.key.hasPrefix("\(kind)/") && $0.value == logical }
            .map { String($0.key.dropFirst(kind.count + 1)) }
    }
    func map(kind: String, local: String, logical: WireUUID) throws { state.mappings["\(kind)/\(local)"] = logical }

    func pendingTransfers(peer: SHA256Hex) throws -> [SyncPendingTransfer] { state.pending.filter { $0.peer == peer } }
    func savePendingTransfer(_ transfer: SyncPendingTransfer) throws { state.pending.append(transfer) }
    func removePendingTransfer(plan: WireUUID, hash: SHA256Hex) throws {
        state.pending.removeAll { $0.plan == plan && $0.hash == hash }
    }

    func reviews() throws -> [SyncReviewRecord] { Array(state.reviews.values) }
    func review(id: WireUUID) throws -> SyncReviewRecord? { state.reviews[id] }
    func saveReview(_ review: SyncReviewRecord) throws { state.reviews[review.id] = review }

    func trashMarkers() throws -> [SyncTrashMarker] { Array(state.markers.values) }
    func saveTrashMarker(_ marker: SyncTrashMarker) throws {
        state.markers["\(marker.doc.string)/\(marker.deletion.string)"] = marker
    }
    func expireTrash(now: Date) throws -> [WireUUID] {
        var out: [WireUUID] = []
        for (k, var m) in state.markers where m.restorable && now >= m.expiresAt {
            m.restorable = false
            state.markers[k] = m
            out.append(m.doc)
        }
        return out.sorted()
    }
}

final class MemoryStaging: SyncStaging {
    var objects: [SHA256Hex: Data]
    init(_ objects: [SHA256Hex: Data]) { self.objects = objects }
    func contains(_ hash: SHA256Hex) -> Bool { objects[hash] != nil }
    func data(_ hash: SHA256Hex) throws -> Data {
        guard let d = objects[hash] else { throw SyncAdapterError(.invalidObject, "staging") }
        return d
    }
    func fileURL(_ hash: SHA256Hex) throws -> URL { throw SyncNotImplemented("files") }
}

/// A one-record-per-document adapter: each document is a text note. Counts the writes the ledgers trigger.
final class NoteAdapter: SyncAdapter {
    let app = "libreta"
    let adapterVersion = 1
    let supportedTypes = ["libreta.note.v1"]

    var notes: [WireUUID: String] = [:]
    var trash: [WireUUID: String] = [:]
    var purged: Set<WireUUID> = []
    var reviewInputs: [WireUUID: String] = [:]
    var resolveCalls = 0
    var storeCalls = 0
    var failNextStore = false
    /// Docs under each recursive root (the library root covers everything).
    var library = WireUUID("00000000-0000-4000-8000-000000000000")!
    var children: [WireUUID: [WireUUID]] = [:]

    func roots() throws -> [SyncRoot] { [] }
    func documents(in roots: [SyncMessage.SubscribeRoot]) throws -> [WireUUID] {
        var out = Set<WireUUID>()
        for root in roots {
            if root.id == library { out.formUnion(notes.keys) } else {
                out.insert(root.id)
                if root.recursive { out.formUnion(children[root.id] ?? []) }
            }
        }
        return out.sorted()
    }
    func title(doc: WireUUID) throws -> String? { notes[doc] ?? trash[doc] }
    func generation() throws -> Int64 { 0 }
    func changes(since generation: Int64) throws -> SyncChangeFeed { SyncChangeFeed(generation: 0, documents: []) }

    static func recordID(_ doc: WireUUID) -> WireUUID { SyncDerivedID.uuid("record:\(doc.string)") }

    func export(doc: WireUUID, rev: WireUUID, parents: [WireUUID], author: WireUUID, visibility: SyncVisibility) throws
        -> SyncExportedRevision {
        let manifest: SyncManifest
        var records: [SHA256Hex: Data] = [:]
        if let text = notes[doc] {
            let data = Data(text.utf8)
            let hash = SHA256Hex.digest(of: data)
            records[hash] = data
            let id = Self.recordID(doc)
            manifest = SyncManifest(app: app, doc: doc, rev: rev, author: author, parents: parents, kind: .update,
                                    root: id, records: [SyncRecordDescriptor(id: id, type: "libreta.note.v1",
                                                                             hash: hash, bytes: data.count, refs: [],
                                                                             assets: [])],
                                    affected: [], group: nil)
        } else {
            manifest = SyncManifest(app: app, doc: doc, rev: rev, author: author, parents: parents, kind: .delete,
                                    root: nil, records: [], affected: [doc], group: nil)
        }
        return SyncExportedRevision(manifest: manifest, manifestBytes: try SyncManifestCodec.encode(manifest),
                                    records: records)
    }

    /// A staged copy of an exported revision, as the session hands it over after the object flow.
    func staged(_ exported: SyncExportedRevision, peer: SHA256Hex) -> SyncStagedRevision {
        var objects = exported.records
        objects[exported.digest] = exported.manifestBytes
        return SyncStagedRevision(manifest: exported.manifest, digest: exported.digest, peer: peer,
                                  staging: MemoryStaging(objects))
    }

    func readObject(_ hash: SHA256Hex, offset: Int, length: Int) throws -> Data { Data() }
    func holds(_ hash: SHA256Hex) throws -> Bool { false }
    func estimateApply(_ manifest: SyncManifest) throws -> SyncApplyCost {
        SyncApplyCost(scratchBytes: 0, finalCopyBytes: 0, journalBytes: 0)
    }
    func validate(_ revision: SyncStagedRevision) throws {}
    func apply(_ revision: SyncStagedRevision, expectedHead: WireUUID?) throws -> SyncApplyOutcome { .applied }

    func storeReviewInput(_ revision: SyncStagedRevision, review: SyncReviewRecord) throws {
        if failNextStore {
            failNextStore = false
            throw SyncAdapterError(.invalidObject, "interrupted")
        }
        storeCalls += 1
        let hash = try firstRecord(revision)
        reviewInputs[review.id] = String(decoding: try revision.staging.data(hash), as: UTF8.self)
    }

    private func firstRecord(_ revision: SyncStagedRevision) throws -> SHA256Hex {
        guard let hash = revision.manifest.records.first?.hash else { throw SyncAdapterError(.invalidObject, "records") }
        return hash
    }

    func reviewPreview(_ review: SyncReviewRecord) throws -> SyncReviewPreview {
        SyncReviewPreview(title: notes[review.doc] ?? "", localSummary: notes[review.doc] ?? "",
                          remoteSummary: reviewInputs[review.id] ?? "")
    }

    func resolve(_ review: SyncReviewRecord, choice: SyncReviewChoice, fork: WireUUID?) throws {
        resolveCalls += 1
        let remote = reviewInputs[review.id] ?? ""
        switch choice {
        case .keepLocal: break
        case .keepRemote: notes[review.doc] = remote
        case .keepBoth: notes[fork!] = remote
        }
    }

    func restore(doc: WireUUID) throws {
        guard let text = trash.removeValue(forKey: doc) else { throw SyncAdapterError(.invalidObject, "trash") }
        notes[doc] = text
    }

    func purge(doc: WireUUID) throws {
        trash[doc] = nil
        purged.insert(doc)
    }

    /// A confirmed duplicate link: the note moves to the remote logical ID.
    func relink(doc: WireUUID, to remote: WireUUID) throws {
        guard let text = notes.removeValue(forKey: doc) else { throw SyncAdapterError(.invalidObject, "relink") }
        notes[remote] = text
    }

    /// Local deletion: the note moves to the Papelera.
    func delete(doc: WireUUID) {
        trash[doc] = notes.removeValue(forKey: doc)
    }
}
