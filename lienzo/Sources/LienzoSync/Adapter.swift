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
    /// Documents agreed with one peer, which bound what that peer's revisions may adopt or move here
    /// (`LienzoSyncApplier.pairScope`). nil (the default) reads that peer's active grants (`peerScope`); tests may
    /// override it, and an override returning nil lifts the restriction.
    public var pairScope: ((SHA256Hex) throws -> Set<WireUUID>?)?

    public init(store: LienzoStore) {
        self.store = store
        self.ids = LienzoSyncIDs(store: store)
    }

    /// Creates the adapter tables and turns change capture on (idempotent; never run by a migration).
    public func enable() throws {
        try ids.enable()
        try reviews.enable()
        try store.setSyncTracking(true)
        // Generation 0 means «never captured»: `changes(since: 0)` lists every board. Starting at 1 lets the engine's
        // cursor move past 0 at its first capture even when no tracked write follows (a library enabled and synced
        // without edits), or every board would count as waiting forever and «Al día» would never show.
        try store.syncTransaction {
            try store.syncExecute("UPDATE sync_generation SET generation = 1 WHERE id = 1 AND generation = 0")
        }
    }

    public var app: String { Self.appID }
    public var adapterVersion: Int { 1 }

    /// Structural and element types with a working codec, ascending.
    public static var supportedTypes: [String] {
        (SyncStructuralType.allCases.map(\.syncTypeID) + ItemKind.allCases.map(\.syncTypeID)).sorted(by: SyncWire.precedes)
    }

    /// The types this build sends in HELLO. Narrowed only to model an older build (tests, `lienzo sync serve
    /// --without-type`, a test-environment substitute): a board with a card of a missing type is refused with
    /// UNSUPPORTED_TYPE and arrives after the upgrade.
    public var supportedTypes: [String] = LienzoSyncAdapter.supportedTypes

    // MARK: Selection

    /// The library root (stable logical ID) plus every live board in its approved state: boards with live children
    /// are folders (container documents: every board is a document, listed as such on the device page), leaves are
    /// documents. `parent` is the parent board's logical ID (local only). A board a pending
    /// agent batch touches shows its title, parent and size from before the batch, and a board that exists only
    /// through a pending batch is left out: a selection proposal (ROOTS) never discloses unapproved agent work
    /// (RFC «Adapter obligations», Lienzo).
    public func roots() throws -> [SyncRoot] {
        var out = [SyncRoot(id: Self.libraryID, kind: .library, title: "Lienzo", parent: nil, bytes: 0)]
        let pending = try store.syncPendingBoards()
        var boards: [(board: Board, items: [Item]?)] = []
        for b in try store.boards() {
            guard pending.contains(b.id) else { boards.append((b, nil)); continue }
            let state = try store.syncApprovedState(boardId: b.id)
            guard let approved = state.board, !approved.deleted else { continue }
            boards.append((approved, state.items))
        }
        let parents = Set(boards.compactMap(\.board.parentId))
        for (b, items) in boards {
            let id = try ids.logicalOrCreate(.board, b.id)
            let parent = try b.parentId.map { try ids.logicalOrCreate(.board, $0) }
            out.append(SyncRoot(id: id, kind: parents.contains(b.id) ? .folder : .document, title: b.title, parent: parent,
                                bytes: try boardBytes(b.id, items: items), containerDocument: parents.contains(b.id)))
        }
        return out
    }

    /// The library root («Todo Lienzo»): the same logical ID on every device (WIRE.md «Lienzo records»), so a
    /// receiver recognizes a library selection it does not own and expands it over its own boards («Library scope
    /// unions both libraries»). Never a board and never a document.
    public static let libraryID = WireUUID("6c69656e-7a6f-4000-8000-6c6962726172")!

    /// Legacy local key of a per-device library root in the ID map (builds before the shared `libraryID`).
    static let libraryLocalID = "library"

    func boardBytes(_ boardId: String, items: [Item]? = nil) throws -> Int {
        var total = 0
        var assets = Set<String>()
        for i in try items ?? store.items(in: boardId) {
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
                out.formUnion(try libraryDocuments())
                continue
            }
            guard let local = try ids.local(.board, root.id) else {
                out.insert(root.id)
                continue
            }
            if local == Self.libraryLocalID {
                out.formUnion(try libraryDocuments())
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

    /// Every live board plus every trashed board that was synced (has a logical ID): a deletion stays in the library
    /// scope, or the peer that still advertises the board would find it outside this device's scope (UNAUTHORIZED).
    func libraryDocuments() throws -> Set<WireUUID> {
        var out = Set<WireUUID>()
        for b in try store.boards() { out.insert(try ids.logicalOrCreate(.board, b.id)) }
        for b in try ids.trashedMappedChildren(of: nil) { if let l = try ids.logical(.board, b) { out.insert(l) } }
        return out
    }

    /// Trashed boards whose parent is live come first (the receiver deletes them where they are, so the parent's update
    /// that drops their ownership card never releases a board about to be deleted to the root, out of a recursive
    /// scope); then live boards, parents before children (a parent's ownership card meets its child already placed);
    /// boards not held here next; other trashed boards last, deepest first (a deleted subtree's children arrive as
    /// their own deletes before their parent's, and a child moved out of a deleted parent is placed before the delete).
    public func planOrder(_ docs: [WireUUID]) throws -> [WireUUID] {
        var parentOf: [String: String] = [:]
        var deleted: Set<String> = []
        var live: Set<String> = []
        for b in try store.boards(includeDeleted: true) {
            if let p = b.parentId { parentOf[b.id] = p }
            if b.deleted { deleted.insert(b.id) } else { live.insert(b.id) }
        }
        func depth(_ id: String) -> Int {
            var d = 0, current: String? = id
            while let c = current, d < 64 { d += 1; current = parentOf[c] }
            return d
        }
        var keyed: [(group: Int, depth: Int, index: Int, doc: WireUUID)] = []
        for (i, doc) in docs.enumerated() {
            guard let local = try ids.local(.board, doc), try store.board(local, includeDeleted: true) != nil else {
                keyed.append((2, 0, i, doc)); continue
            }
            if !deleted.contains(local) {
                keyed.append((1, depth(local), i, doc))
            } else if let p = parentOf[local], live.contains(p) {
                keyed.append((0, -depth(local), i, doc))
            } else {
                keyed.append((3, -depth(local), i, doc))
            }
        }
        return keyed.sorted { ($0.group, $0.depth, $0.index) < ($1.group, $1.depth, $1.index) }.map(\.doc)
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
    /// local until the user accepts or discards the batch, which marks them dirty again. A board with a card whose
    /// asset file is missing here is deferred too (exporting it without the image would make the peer drop its copy):
    /// the returned generation stays below its mark, so the next capture looks at it again.
    public func changes(since generation: Int64) throws -> SyncChangeFeed {
        try markScopeChange(try self.scope?() ?? grantScope())
        var current = try self.generation()
        var locals = Set(try store.syncDirtyBoards(since: max(0, generation - 1)))
        if generation == 0 { locals.formUnion(try store.boards().map(\.id)) }
        locals.subtract(try store.syncPendingBoards())
        for board in locals.sorted() where try missesAsset(board) {
            locals.remove(board)
            let mark: Int64 = try store.syncQuery("SELECT generation FROM sync_dirty WHERE board_id = ?", [.text(board)])
                .first.flatMap { row -> Int64? in if case .int(let g)? = row.values.first { return g } else { return nil } } ?? 0
            current = max(generation, min(current, mark)) // cursor = store generation + 1
        }
        let docs = try locals.map { try ids.logicalOrCreate(.board, $0) }.sorted()
        return SyncChangeFeed(generation: current, documents: docs)
    }

    /// When the grant scope differs from the one the feed last saw (a grant activated, narrowed or was revoked), marks
    /// every board in the old or new scope dirty under a new generation, so the next capture exports it again with the
    /// new visibility (a child exported while nothing else was visible gains its `parentId`, a parent its board card);
    /// the engine skips exports equal to the head. The scope is persisted (`lienzo_sync_scope`), never kept in memory:
    /// a read of the feed (the status screen polls it) or a restart between the activation and the capture must not
    /// lose the change, or the child arrives detached (parent=null). The first read only records it, like a fresh
    /// install whose first capture lists every board anyway. A board applied from the peer joins the recorded scope
    /// in `apply` (its export equals the head), so the receiver does not show «Cambios pendientes» after a clean
    /// round. Kotlin twin: `markScopeChange`.
    func markScopeChange(_ scope: Set<WireUUID>) throws {
        // Read first: the status screen polls the feed, and an unchanged scope must not open a write transaction.
        guard try storedScope() != scope else { return }
        try store.syncTransaction {
            let stored = try storedScope()
            guard stored != scope else { return }
            // Only boards held here can be exported again: a scope that differs only in boards not here yet (the
            // children a received parent names, before they arrive) is recorded without marking anything.
            func held(_ docs: Set<WireUUID>) throws -> Set<String> {
                Set(try docs.compactMap { doc in
                    try ids.local(.board, doc).flatMap { try store.board($0, includeDeleted: true) == nil ? nil : $0 }
                })
            }
            if let stored, case let old = try held(stored), case let new = try held(scope), old != new {
                let boards = old.union(new).sorted()
                do {
                    try store.syncExecute("UPDATE sync_generation SET generation = generation + 1 WHERE id = 1")
                    for board in boards {
                        try store.syncExecute("""
                            INSERT INTO sync_dirty (board_id, generation) SELECT ?, generation FROM sync_generation WHERE id = 1
                            ON CONFLICT(board_id) DO UPDATE SET generation = excluded.generation
                            """, [.text(board)])
                    }
                }
            }
            // Scope exits (RFC «Lienzo moves across grants», row «Source only»): a board that leaves the recorded scope
            // while it is still held here (moved under an unselected parent, or deselected) exports as an `exit` until
            // it is back in scope (`export`); a board back in scope exports normally again.
            try store.syncExecute("CREATE TABLE IF NOT EXISTS \(Self.exitTable) (doc TEXT PRIMARY KEY)")
            if let stored {
                for doc in stored.subtracting(scope).sorted() {
                    try store.syncExecute("INSERT OR IGNORE INTO \(Self.exitTable) (doc) VALUES (?)", [.text(doc.string)])
                }
            }
            for doc in scope.sorted() { try store.syncExecute("DELETE FROM \(Self.exitTable) WHERE doc = ?", [.text(doc.string)]) }
            try store.syncExecute("CREATE TABLE IF NOT EXISTS \(Self.scopeTable) (doc TEXT PRIMARY KEY)")
            try store.syncExecute("DELETE FROM \(Self.scopeTable)")
            for doc in scope.sorted() { try store.syncExecute("INSERT INTO \(Self.scopeTable) (doc) VALUES (?)", [.text(doc.string)]) }
        }
    }

    /// The grant scope the feed last saw: nil before its first read.
    func storedScope() throws -> Set<WireUUID>? {
        guard !(try store.syncQuery("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?", [.text(Self.scopeTable)])).isEmpty
        else { return nil }
        return Set(try store.syncQuery("SELECT doc FROM \(Self.scopeTable)", []).compactMap { row -> WireUUID? in
            if case .text(let s)? = row.values.first { return WireUUID(s) } else { return nil }
        })
    }

    static let scopeTable = "lienzo_sync_scope"
    static let exitTable = "lienzo_sync_exits"

    /// True when `doc` is a live board here that left every grant's scope since it was shared (`markScopeChange`):
    /// it exports as a scope exit, never revealing where it went.
    func exitsScope(_ doc: WireUUID, scope: Set<WireUUID>) throws -> Bool {
        guard !scope.contains(doc), let local = try ids.local(.board, doc), try store.board(local) != nil,
              !(try store.syncQuery("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?", [.text(Self.exitTable)])).isEmpty
        else { return false }
        return !(try store.syncQuery("SELECT 1 FROM \(Self.exitTable) WHERE doc = ?", [.text(doc.string)])).isEmpty
    }

    /// True when a live card of `board` names an asset whose row or file is missing here.
    func missesAsset(_ board: String) throws -> Bool {
        for item in try store.items(in: board) {
            for a in item.content.assetIds where SHA256Hex(a) != nil {
                if try store.asset(a) == nil || !FileManager.default.fileExists(atPath: store.assetURL(a).path) { return true }
            }
        }
        return false
    }

    // MARK: Export

    public func export(doc: WireUUID, rev: WireUUID, parents: [WireUUID], author: WireUUID,
                       visibility: SyncVisibility) throws -> SyncExportedRevision {
        let shared = try scope?() ?? grantScope()
        if try exitsScope(doc, scope: shared) {
            // RFC «Lienzo moves across grants», row «Source only»: a scope exit without destination metadata (root
            // null, no records, affected [doc]). The peer keeps its copy detached with a notice; later edits stay here.
            let manifest = SyncManifest(app: Self.appID, doc: doc, rev: rev, author: author, parents: parents,
                                        kind: .exit, root: nil, records: [], affected: [doc], group: nil)
            return SyncExportedRevision(manifest: manifest, manifestBytes: try SyncManifestCodec.encode(manifest), records: [:])
        }
        var visible = visibility
        visible.documents.formUnion(shared)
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
        for peer in try engine.peers() { out.formUnion(try peerScope(peer.pin)) }
        return out
    }

    /// Record payloads come from the small objects table; assets are read only in the requested range (the engine asks
    /// once per frame, so loading the whole file each time made a large image cost quadratic I/O).
    public func readObject(_ hash: SHA256Hex, offset: Int, length: Int) throws -> Data {
        guard offset >= 0, length >= 0 else { throw SyncAdapterError(.protocolViolation, "offset") }
        if let record = try ids.object(hash) {
            guard offset <= record.count else { throw SyncAdapterError(.protocolViolation, "offset") }
            return record.subdata(in: offset..<min(record.count, offset + length))
        }
        guard try store.asset(hash.string) != nil else { throw SyncAdapterError(.unauthorized, "object") }
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: store.assetURL(hash.string)) } catch {
            throw SyncAdapterError(.invalidObject, "object")
        }
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        guard UInt64(offset) <= size else { throw SyncAdapterError(.protocolViolation, "offset") }
        try handle.seek(toOffset: UInt64(offset))
        return try handle.read(upToCount: min(length, Int(size) - offset)) ?? Data()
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
        let tracked = try storedScope() != nil
        let before = tracked ? try currentScope() : []
        let outcome = try LienzoSyncApplier(store: store, ids: ids, isEditing: isEditing,
                                            pairScope: try scope(for: revision.peer)).apply(revision)
        if outcome == .applied, tracked { try absorbScopeChange(from: before, to: try currentScope(), applied: revision.manifest) }
        return outcome
    }

    func currentScope() throws -> Set<WireUUID> { try scope?() ?? grantScope() }

    func scope(for peer: SHA256Hex) throws -> Set<WireUUID>? {
        if let pairScope { return try pairScope(peer) }
        return try peerScope(peer)
    }

    /// Documents in the scope of the active grants with `peer` (empty when the engine tables do not exist yet).
    public func peerScope(_ peer: SHA256Hex) throws -> Set<WireUUID> {
        guard !(try store.syncQuery("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'mochila_sync_grants'", [])).isEmpty
        else { return [] }
        let engine = SQLSyncStore(sql: LienzoSyncSQL(store: store))
        var out = Set<WireUUID>()
        for g in try engine.grants(peer: peer) where g.state == .active {
            var byID: [WireUUID: Bool] = [:]
            for r in g.outgoing + g.incoming { byID[r.id] = (byID[r.id] ?? false) || r.recursive }
            out.formUnion(try documents(in: byID.map { SyncMessage.SubscribeRoot(id: $0.key, recursive: $0.value) }))
        }
        return out
    }

    /// Records in the stored scope what an apply changed, so the feed never takes it for a local scope change:
    /// - The received board joins the scope as the peer exported it (its export here equals the head), or the receiver
    ///   showed «Cambios pendientes» after a clean round. A received scope exit leaves it outside, and the next feed
    ///   read records its own exit, equal to the received head.
    /// - Other boards the apply moved in or out of the scope (a removed ownership card detaches a child until the card
    ///   of its new parent arrives; a card adopts a child) follow the sender's revisions: recording that as a local
    ///   scope exit made this device send an `exit` for the child and re-export the old parent with the child's links
    ///   redacted after an interrupted move, which opened a review and erased the sender's deep links.
    func absorbScopeChange(from before: Set<WireUUID>, to after: Set<WireUUID>, applied m: SyncManifest) throws {
        var joined = after.subtracting(before), left = before.subtracting(after)
        if m.kind == .exit { joined.remove(m.doc); left.remove(m.doc) } else { joined.insert(m.doc); left.remove(m.doc) }
        try store.syncExecute("CREATE TABLE IF NOT EXISTS \(Self.exitTable) (doc TEXT PRIMARY KEY)")
        for doc in joined.sorted() {
            try store.syncExecute("INSERT OR IGNORE INTO \(Self.scopeTable) (doc) VALUES (?)", [.text(doc.string)])
            try store.syncExecute("DELETE FROM \(Self.exitTable) WHERE doc = ?", [.text(doc.string)])
        }
        for doc in left.sorted() { try store.syncExecute("DELETE FROM \(Self.scopeTable) WHERE doc = ?", [.text(doc.string)]) }
    }

    // MARK: Review

    /// Board-side review storage and resolution (Review.swift).
    public var reviews: LienzoSyncReviews {
        var r = LienzoSyncReviews(store: store, ids: ids, isEditing: isEditing)
        r.pairScope = { try self.scope(for: $0) }
        return r
    }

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
