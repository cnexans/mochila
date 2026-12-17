import Foundation
import LienzoCore
import MochilaSyncCore

/// The Lienzo `SyncAdapter` (RFC «Adapter obligations», Lienzo): a board is a document, its hierarchy gives folders,
/// pending agent batches are excluded (their boards are deferred by the change feed), out-of-scope targets are redacted
/// and deletions go to the recoverable trash.
public final class LienzoSyncAdapter: SyncAdapter {
    public static let appID = "lienzo"

    public let store: LienzoStore
    public let ids: LienzoSyncIDs
    /// Unsaved editor state probe (CanvasModel.editing): true defers apply (RFC: defer if unsaved edits exist).
    public var isEditing: (_ boardId: String) -> Bool = { _ in false }
    /// Documents every peer of this device may see (the union of its grants' scopes). The engine captures one
    /// revision per change for all peers and passes only the document itself as visible; this widens it so that a
    /// card naming another shared board (a child board, a ref) keeps its target instead of being redacted. Targets
    /// outside every scope stay redacted. nil (the default, used by the apps) reads the grants from the engine tables
    /// in this library (`grantScope()`), so every host widens the same way; tests may override it.
    public var scope: (() throws -> Set<WireUUID>)?
    /// The grant scope the previous capture in this process saw. When it changes (a grant activated, narrowed or was
    /// revoked) every board in the old or new scope is exported again, so its link targets follow the new visibility;
    /// the engine skips exports equal to the head.
    private var capturedScope: Set<WireUUID>?

    public init(store: LienzoStore) {
        self.store = store
        self.ids = LienzoSyncIDs(store: store)
    }

    /// Creates the adapter tables and turns change capture on (idempotent; never run by a migration).
    public func enable() throws {
        try ids.enable()
        try reviews.enable()
        try store.setSyncTracking(true)
    }

    public var app: String { Self.appID }
    public var adapterVersion: Int { 1 }

    /// Structural and element types with a working codec, ascending.
    public static var supportedTypes: [String] {
        (SyncStructuralType.allCases.map(\.syncTypeID) + ItemKind.allCases.map(\.syncTypeID)).sorted(by: SyncWire.precedes)
    }

    public var supportedTypes: [String] { Self.supportedTypes }

    // MARK: Selection

    /// The library root (stable logical ID) plus every live board: boards with live children are folders, leaves are
    /// documents. `parent` is the parent board's logical ID (local only).
    public func roots() throws -> [SyncRoot] {
        var out = [SyncRoot(id: Self.libraryID, kind: .library, title: "Lienzo", parent: nil, bytes: 0)]
        let boards = try store.boards()
        let parents = Set(boards.compactMap(\.parentId))
        for b in boards {
            let id = try ids.logicalOrCreate(.board, b.id)
            let parent = try b.parentId.map { try ids.logicalOrCreate(.board, $0) }
            out.append(SyncRoot(id: id, kind: parents.contains(b.id) ? .folder : .document, title: b.title, parent: parent,
                                bytes: try boardBytes(b.id)))
        }
        return out
    }

    /// The library root («Todo Lienzo»): the same logical ID on every device (WIRE.md «Lienzo records»), so a
    /// receiver recognizes a library selection it does not own and expands it over its own boards («Library scope
    /// unions both libraries»). Never a board and never a document.
    public static let libraryID = WireUUID("6c69656e-7a6f-4000-8000-6c6962726172")!

    /// Legacy local key of a per-device library root in the ID map (builds before the shared `libraryID`).
    static let libraryLocalID = "library"

    func boardBytes(_ boardId: String) throws -> Int {
        var total = 0
        var assets = Set<String>()
        for i in try store.items(in: boardId) {
            total += i.content.text?.utf8.count ?? 0
            total += 256
            assets.formUnion(i.content.assetIds)
        }
        for a in assets { total += try store.asset(a)?.size ?? 0 }
        return total
    }

    public func documents(in roots: [SyncMessage.SubscribeRoot]) throws -> [WireUUID] {
        var out = Set<WireUUID>()
        for root in roots {
            if root.id == Self.libraryID {
                for b in try store.boards() { out.insert(try ids.logicalOrCreate(.board, b.id)) }
                continue
            }
            guard let local = try ids.local(.board, root.id) else {
                out.insert(root.id)
                continue
            }
            if local == Self.libraryLocalID {
                for b in try store.boards() { out.insert(try ids.logicalOrCreate(.board, b.id)) }
                continue
            }
            // A selected board counts even before it arrives (or after it went to the trash): children that came
            // first hang under its allocated local ID, so the receiver's scope covers them too.
            out.insert(root.id)
            if root.recursive {
                for d in try ids.scopeDescendants(of: local) { out.insert(try ids.logicalOrCreate(.board, d)) }
            }
        }
        return out.sorted()
    }

    /// Boards named by the board and ref cards of the boards in `scope` that are outside it (live here; a redacted
    /// target has no board): «Fuera de la selección» on those cards.
    public func referencedOutside(scope: Set<WireUUID>) throws -> Set<WireUUID> {
        var out = Set<WireUUID>()
        for doc in scope {
            guard let local = try ids.local(.board, doc), try store.board(local) != nil else { continue }
            for item in try store.items(in: local) where item.kind == .board || item.kind == .ref {
                guard let target = item.content.linkedBoardId, try store.board(target) != nil else { continue }
                let logical = try ids.logicalOrCreate(.board, target)
                if !scope.contains(logical) { out.insert(logical) }
            }
        }
        return out
    }

    /// Deleted boards first, then live boards, each deepest first: a child's plan applies before its (old) parent's,
    /// so the parent dropping the ownership card never detaches the child here as a side effect, which would become a
    /// local revision and make the child's own plan (its deletion or its move) stale (WIRE «Lienzo records»).
    public func planOrder(_ docs: [WireUUID]) throws -> [WireUUID] {
        var parent: [String: String] = [:]
        var deleted = Set<String>()
        for b in try store.boards(includeDeleted: true) {
            if let p = b.parentId { parent[b.id] = p }
            if b.deleted { deleted.insert(b.id) }
        }
        func depth(_ id: String) -> Int {
            var d = 0, current: String? = id
            while let c = current, d < 64 { d += 1; current = parent[c] }
            return d
        }
        var keyed: [(group: Int, depth: Int, index: Int, doc: WireUUID)] = []
        for (i, doc) in docs.enumerated() {
            guard let local = try ids.local(.board, doc) else { keyed.append((1, 0, i, doc)); continue }
            keyed.append((deleted.contains(local) ? 0 : 1, -depth(local), i, doc))
        }
        return keyed.sorted { ($0.group, $0.depth, $0.index) < ($1.group, $1.depth, $1.index) }.map(\.doc)
    }

    public func title(doc: WireUUID) throws -> String? {
        guard let local = try ids.local(.board, doc) else { return nil }
        return try store.board(local, includeDeleted: true)?.title
    }

    // MARK: Change feed

    /// The store generation plus one: cursor 0 means «never captured» (every board), and a library whose store
    /// generation is still 0 must not report every board as changed after its first capture (the controller showed
    /// «Cambios pendientes» forever).
    public func generation() throws -> Int64 { try store.syncGeneration() + 1 }

    /// Boards changed after `generation` (all boards from 0), minus boards a pending agent batch touches: those stay
    /// local until the user accepts or discards the batch, which marks them dirty again.
    public func changes(since generation: Int64) throws -> SyncChangeFeed {
        let current = try self.generation()
        var locals = Set(try store.syncDirtyBoards(since: max(0, generation - 1)))
        if generation == 0 { locals.formUnion(try store.boards().map(\.id)) }
        let scope = try self.scope?() ?? grantScope()
        if let last = capturedScope, last != scope {
            for doc in last.union(scope) { if let local = try ids.local(.board, doc) { locals.insert(local) } }
        }
        capturedScope = scope
        locals.subtract(try store.syncPendingBoards())
        let docs = try locals.map { try ids.logicalOrCreate(.board, $0) }.sorted()
        return SyncChangeFeed(generation: current, documents: docs)
    }

    // MARK: Export

    public func export(doc: WireUUID, rev: WireUUID, parents: [WireUUID], author: WireUUID,
                       visibility: SyncVisibility) throws -> SyncExportedRevision {
        var visible = visibility
        visible.documents.formUnion(try scope?() ?? grantScope())
        return try LienzoSyncExporter(store: store, ids: ids).export(doc: doc, rev: rev, parents: parents, author: author, visibility: visible)
    }

    /// Documents in the scope of any active grant with any peer, read from the `mochila_sync_*` tables on this
    /// library's connection; empty when the engine tables do not exist yet. A proposed or locally approved grant
    /// discloses nothing yet (PRD «App or scope unauthorized»). Accepted exception (REVIEW.md): one revision serves
    /// every peer, so a link target active with peer C stays visible by ID in a manifest that peer B receives.
    public func grantScope() throws -> Set<WireUUID> {
        guard !(try store.syncQuery("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'mochila_sync_grants'", [])).isEmpty
        else { return [] }
        let engine = SQLSyncStore(sql: LienzoSyncSQL(store: store))
        var out = Set<WireUUID>()
        for peer in try engine.peers() {
            for g in try engine.grants(peer: peer.pin) where g.state == .active {
                var byID: [WireUUID: Bool] = [:]
                for r in g.outgoing + g.incoming { byID[r.id] = (byID[r.id] ?? false) || r.recursive }
                out.formUnion(try documents(in: byID.map { SyncMessage.SubscribeRoot(id: $0.key, recursive: $0.value) }))
            }
        }
        return out
    }

    public func readObject(_ hash: SHA256Hex, offset: Int, length: Int) throws -> Data {
        let data: Data
        if let record = try ids.object(hash) {
            data = record
        } else if try store.asset(hash.string) != nil {
            data = try store.assetData(hash.string)
        } else {
            throw SyncAdapterError(.unauthorized, "object")
        }
        guard offset >= 0, length >= 0, offset <= data.count else { throw SyncAdapterError(.protocolViolation, "offset") }
        return data.subdata(in: offset..<min(data.count, offset + length))
    }

    public func holds(_ hash: SHA256Hex) throws -> Bool {
        if try ids.object(hash) != nil { return true }
        guard try store.asset(hash.string) != nil else { return false }
        return FileManager.default.fileExists(atPath: store.assetURL(hash.string).path)
    }

    // MARK: Apply

    /// Local costs beyond the download: no scratch (records are decoded in memory), assets move by rename from staging
    /// on the same volume (no extra copy), and the journal holds about twice the record bytes plus index rows.
    public func estimateApply(_ manifest: SyncManifest) throws -> SyncApplyCost {
        LienzoSyncEstimator.cost(of: manifest)
    }

    public func validate(_ revision: SyncStagedRevision) throws {
        _ = try LienzoSyncApplier(store: store, ids: ids).decode(revision)
    }

    public func apply(_ revision: SyncStagedRevision, expectedHead: WireUUID?) throws -> SyncApplyOutcome {
        // The engine checked `expectedHead` against its own heads under this transaction; the board itself carries no
        // revision, so a stale base is the engine's call (STALE_BASE) and the adapter only defers on unsaved edits.
        _ = expectedHead
        return try LienzoSyncApplier(store: store, ids: ids, isEditing: isEditing).apply(revision)
    }

    // MARK: Review

    /// Board-side review storage and resolution (Review.swift).
    public var reviews: LienzoSyncReviews { LienzoSyncReviews(store: store, ids: ids, isEditing: isEditing) }

    public func storeReviewInput(_ revision: SyncStagedRevision, review: SyncReviewRecord) throws {
        try reviews.storeInput(revision, review: review)
    }

    public func reviewPreview(_ review: SyncReviewRecord) throws -> SyncReviewPreview {
        try reviews.preview(review)
    }

    public func resolve(_ review: SyncReviewRecord, choice: SyncReviewChoice, fork: WireUUID?) throws {
        try reviews.resolve(review, choice: choice, fork: fork)
    }

    public func relink(doc: WireUUID, to remote: WireUUID) throws {
        try reviews.relink(doc: doc, to: remote)
    }

    // MARK: Trash

    public func restore(doc: WireUUID) throws {
        // A board that is live already (restored by an earlier attempt) needs nothing.
        guard let local = try ids.local(.board, doc), try store.board(local) == nil else { return }
        guard let entry = try store.trashEntry(forEntity: local) else {
            throw SyncAdapterError(.invalidObject, "restore.doc")
        }
        try store.write(actor: Actor.user, intent: "restaurar de la papelera") { _ = try $0.restoreTrash(entry.id) }
    }

    public func purge(doc: WireUUID) throws {
        guard let local = try ids.local(.board, doc) else { return }
        try store.write(actor: Actor.user, intent: "vaciar papelera") { w in
            for entry in try self.store.trashList() where entry.entity == .board && entry.entityId == local { try w.purgeTrash(entry.id) }
        }
    }
}

/// Apply cost model (M14 capacity): journal growth ~2x the record bytes plus 4 KiB per record for links/FTS rows.
public enum LienzoSyncEstimator {
    public static func cost(of manifest: SyncManifest) -> SyncApplyCost {
        let recordBytes = manifest.records.reduce(0) { $0 + $1.bytes }
        return SyncApplyCost(scratchBytes: 0, finalCopyBytes: 0, journalBytes: 2 * recordBytes + 4096 * manifest.records.count + 65536)
    }
}
