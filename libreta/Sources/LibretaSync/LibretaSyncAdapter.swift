import Foundation
@_spi(Sync) import LibretaCore
import MochilaSyncCore

/// The Libreta `SyncAdapter` (RFC «Adapter obligations»): folders and notebooks are documents (WIRE.md «Libreta
/// documents»), export and apply go through `LibretaSyncExporter` and `LibretaSyncApplier`, and record payloads are
/// kept by hash in `libreta_sync_objects` so that unchanged records are never requested again and a relay can serve
/// revisions it received. Kotlin twin: `LibretaSyncAdapter` in dev.libreta:sync.
public final class LibretaSyncAdapter: SyncAdapter {
    public let store: LibretaStore
    public let sql: SyncSQL
    public let exporter: LibretaSyncExporter
    public let applier: LibretaSyncApplier
    /// Review inputs, resolution, trash and duplicate links (M26–M28).
    public let reviews: LibretaSyncReviews
    /// Documents any peer of this device may see. Nil (the apps, the CLI and the service) means `grantScope()`: the
    /// union of the active grants read from this library, so every host widens the same way; tests may override it.
    /// The engine captures one revision per change for all peers and passes only the document itself as visible, so
    /// export widens visibility with this set: a folder or notebook placed in a granted folder keeps its parent
    /// (WIRE.md «Libreta documents»). Parents outside every grant stay redacted.
    public var scope: (() throws -> Set<WireUUID>)?
    /// The scope computed at the start of the current capture (`changes(since:)`), reused by its exports.
    private var capturedScope: Set<WireUUID>?

    public init(store: LibretaStore, sql: SyncSQL, ids: LibretaSyncIDMap, allocator: LibretaSyncIDAllocator = .random,
                probe: LibretaDirtyEditorProbe? = nil) {
        self.store = store
        self.sql = sql
        exporter = LibretaSyncExporter(store: store, ids: ids, allocator: allocator)
        applier = LibretaSyncApplier(exporter: exporter, probe: probe)
        reviews = LibretaSyncReviews(applier: applier)
        applier.scope = { [weak self] peer in try self?.pairScope(peer) ?? [] }
    }

    /// Adapter tables on enable (never at migration: Lecturas stores never get them).
    public static let schema = """
        CREATE TABLE IF NOT EXISTS libreta_sync_objects (hash TEXT PRIMARY KEY NOT NULL, payload BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS libreta_sync_scope (doc TEXT PRIMARY KEY NOT NULL);
        CREATE TABLE IF NOT EXISTS libreta_sync_exits (doc TEXT PRIMARY KEY NOT NULL);
        CREATE TABLE IF NOT EXISTS libreta_sync_detached (doc TEXT PRIMARY KEY NOT NULL)
        """

    /// Creates the adapter tables and turns change capture on (idempotent).
    public func enable() throws {
        try store.syncCreateAdapterTables()
        for statement in Self.schema.split(separator: ";") { try sql.execute(String(statement), []) }
        try sql.execute(LibretaSyncExporter.pendingSchema, [])
        if try !store.isSyncTrackingEnabled { try store.enableSyncTracking() }
        try reviews.enable()
        try collectObjects()
    }

    public var app: String { LibretaSyncExporter.app }
    public var adapterVersion: Int { 1 }

    public static var supportedTypes: [String] {
        (SyncStructure.allCases.map(\.syncTypeID) + ElementKind.allCases.map(\.syncTypeID)).sorted(by: SyncWire.precedes)
    }

    /// The types this build sends in HELLO. Narrowed only to model an older build (tests, `libreta sync … --without-type`):
    /// a document with a record of a missing type is refused with UNSUPPORTED_TYPE and arrives after the upgrade.
    public var supportedTypes: [String] = LibretaSyncAdapter.supportedTypes

    // MARK: Selection

    public func roots() throws -> [SyncRoot] { try exporter.roots() }
    public func documents(in roots: [SyncMessage.SubscribeRoot]) throws -> [WireUUID] { try exporter.documents(in: roots) }

    /// Live folders first, parents before children, then live notebooks; deleted notebooks next and deleted folders
    /// last, deepest first. A receiver applies plans in this order, so a notebook never waits for a folder of the same
    /// round (which the commit-time scope check would refuse) and a deleted folder's children arrive as their own
    /// deletes before the folder's (RFC «Deletion and restore»).
    public func planOrder(_ docs: [WireUUID]) throws -> [WireUUID] {
        let (folders, notebooks) = try store.syncAllDocuments()
        let folderByID = Dictionary(folders.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let trashedNotebooks = Set(notebooks.filter { $0.deletedAt != nil }.map(\.id))
        func depth(_ id: String) -> Int {
            var d = 0, current: String? = id
            while let c = current, d < 64 { d += 1; current = folderByID[c]?.parentId }
            return d
        }
        var keyed: [(group: Int, depth: Int, index: Int, doc: WireUUID)] = []
        for (i, doc) in docs.enumerated() {
            switch try exporter.native(doc: doc) {
            case (.folder, let local)?:
                if folderByID[local]?.deletedAt == nil { keyed.append((0, depth(local), i, doc)) } else { keyed.append((3, -depth(local), i, doc)) }
            case (.notebook, let local)?:
                keyed.append((trashedNotebooks.contains(local) ? 2 : 1, 0, i, doc))
            case nil:
                keyed.append((2, 0, i, doc))
            }
        }
        return keyed.sorted { ($0.group, $0.depth, $0.index) < ($1.group, $1.depth, $1.index) }.map(\.doc)
    }

    public func title(doc: WireUUID) throws -> String? {
        guard let (kind, local) = try exporter.native(doc: doc) else { return nil }
        switch kind {
        case .folder: return try store.folder(local)?.title
        case .notebook: return try store.notebook(local)?.title
        }
    }

    // MARK: Change feed

    public func generation() throws -> Int64 { try store.syncGeneration() }
    public func changes(since generation: Int64) throws -> SyncChangeFeed {
        capturedScope = nil
        let current = try currentScope()
        try markScopeChange(current)
        capturedScope = current
        return try exporter.changes(since: generation)
    }

    /// The scope export widens visibility with: `scope` when a test overrides it, otherwise `grantScope()`.
    public func currentScope() throws -> Set<WireUUID> { try scope?() ?? grantScope() }

    /// Documents in the scope of any active grant with any peer, plus the library ID when one covers the whole library
    /// (then root placement is visible), read from the `mochila_sync_*` tables on this library's connection; empty
    /// before the engine tables exist. A proposed or locally approved grant discloses nothing yet (PRD «App or scope
    /// unauthorized»); the engine captures again once it activates. Accepted exception (REVIEW.md): one revision serves
    /// every peer, so a parent active with peer C stays visible by ID in a manifest that peer B receives.
    /// Kotlin twin: `grantScope`.
    public func grantScope() throws -> Set<WireUUID> {
        guard try !sql.query("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'mochila_sync_grants'", []).isEmpty
        else { return [] }
        let engine = SQLSyncStore(sql: sql)
        var out = Set<WireUUID>()
        for peer in try engine.peers() {
            for g in try engine.grants(peer: peer.pin) where g.state == .active {
                out.formUnion(try Self.scope(of: g, documents: exporter.documents(in:)))
            }
        }
        return out
    }

    /// What `peer` may name as a placement: the documents of its active grants (plus the library ID when one covers
    /// the library). A sender without an active grant here (a stored review input carries no peer) gets the union of
    /// every active grant.
    public func pairScope(_ peer: SHA256Hex) throws -> Set<WireUUID> {
        guard try !sql.query("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'mochila_sync_grants'", []).isEmpty
        else { return try currentScope() }
        let grants = try SQLSyncStore(sql: sql).grants(peer: peer).filter { $0.state == .active }
        guard !grants.isEmpty else { return try currentScope() }
        var out = Set<WireUUID>()
        for g in grants { out.formUnion(try Self.scope(of: g, documents: exporter.documents(in:))) }
        return out
    }

    /// The documents one grant covers, plus the library ID when it covers the whole library.
    static func scope(of g: SyncGrant, documents: ([SyncMessage.SubscribeRoot]) throws -> [WireUUID]) throws -> Set<WireUUID> {
        let roots = g.outgoing + g.incoming
        var out = Set(try documents(roots))
        if roots.contains(where: { $0.id == LibretaSyncExporter.libraryID }) { out.insert(LibretaSyncExporter.libraryID) }
        return out
    }

    /// When the scope changed since the last capture, marks every document in the old or new scope dirty, so the next
    /// capture exports them again with the new visibility (a notebook captured before its folder was granted gains its
    /// `folderId`). Unchanged exports are skipped by the engine, so this costs only the re-export.
    func markScopeChange(_ current: Set<WireUUID>) throws {
        let stored = Set(try sql.query("SELECT doc FROM libreta_sync_scope", []).compactMap { $0.text("doc").flatMap(WireUUID.init) })
        guard stored != current else { return }
        try sql.transaction {
            for doc in stored.union(current) {
                guard let (kind, local) = try exporter.native(doc: doc) else { continue }
                try sql.execute("""
                    INSERT INTO sync_dirty (doc_kind, native_id, generation) VALUES (?, ?, (SELECT value FROM sync_generation) + 1)
                    ON CONFLICT (doc_kind, native_id) DO UPDATE SET generation = excluded.generation
                    """, [.text(kind.rawValue), .text(local)])
            }
            // Scope exits (RFC «Send a scope exit … when coverage ends»): a document that leaves every grant's scope
            // while it is still live here (a notebook moved out of a shared folder, a deselected root) exports as an
            // `exit` until it is back in scope (`export`); one back in scope exports normally again.
            for doc in stored.subtracting(current) where try isLive(doc) {
                try sql.execute("INSERT OR IGNORE INTO libreta_sync_exits (doc) VALUES (?)", [.text(doc.string)])
            }
            for doc in current {
                try sql.execute("DELETE FROM libreta_sync_exits WHERE doc = ?", [.text(doc.string)])
                try sql.execute("DELETE FROM libreta_sync_detached WHERE doc = ?", [.text(doc.string)])
            }
            try sql.execute("DELETE FROM libreta_sync_scope", [])
            for doc in current { try sql.execute("INSERT INTO libreta_sync_scope (doc) VALUES (?)", [.text(doc.string)]) }
        }
    }

    func isLive(_ doc: WireUUID) throws -> Bool {
        switch try exporter.native(doc: doc) {
        case (.folder, let local)?: return try store.folder(local).map { $0.deletedAt == nil } ?? false
        case (.notebook, let local)?: return try store.notebook(local).map { $0.deletedAt == nil } ?? false
        case nil: return false
        }
    }

    /// True when `doc` is live here and left every grant's scope since it was shared (`markScopeChange`): it exports
    /// as a scope exit, never revealing where it went.
    func exitsScope(_ doc: WireUUID, scope: Set<WireUUID>) throws -> Bool {
        guard !scope.contains(doc), try isLive(doc) else { return false }
        return try !sql.query("SELECT doc FROM libreta_sync_exits WHERE doc = ?", [.text(doc.string)]).isEmpty
    }

    /// True when `doc`, outside the scope since an exit, was edited here after that exit (RFC «Preserve detached local
    /// content and require review of divergent edits on relink»). Its edits then export as content revisions that stay
    /// local (the document is in no pair's scope, and its head is no longer an exit, so no peer compares it), instead of
    /// another exit equal to the head: a peer that later relinks the document can never fast-forward over them. Once
    /// detached edits were recorded the document stays detached until it is back in scope (`markScopeChange`).
    /// Kotlin twin: `detachedEdits`.
    func detachedEdits(_ doc: WireUUID, parents: [WireUUID]) throws -> Bool {
        if try !sql.query("SELECT doc FROM libreta_sync_detached WHERE doc = ?", [.text(doc.string)]).isEmpty { return true }
        guard let head = parents.first,
              try !sql.query("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'mochila_sync_revisions'", []).isEmpty
        else { return false }
        let engine = SQLSyncStore(sql: sql)
        guard var base = try engine.revision(doc: doc, rev: head), base.kind == .exit else { return false }
        // The content the exit left: the nearest ancestor that is not an exit.
        var steps = 0
        while base.kind == .exit, let p = base.parents.first, steps < 64, let r = try engine.revision(doc: doc, rev: p) {
            base = r
            steps += 1
        }
        guard base.kind != .exit, base.kind != .delete, let bytes = try engine.manifest(digest: base.digest),
              let old = try? SyncManifestCodec.decode(bytes, expecting: nil) else { return false }
        let now = try exporter.export(doc: doc, rev: head, parents: [], author: head, visibility: SyncVisibility(documents: []))
        guard try !Self.sameContent(old, now, held: record) else { return false }
        try sql.execute("INSERT OR IGNORE INTO libreta_sync_detached (doc) VALUES (?)", [.text(doc.string)])
        return true
    }

    /// Equal records, the root's placement (`folderId`/`parentId`) aside: a detach moves the document, it is no edit.
    /// A root payload this library no longer holds counts as changed (an extra local revision is safe; a lost edit is not).
    static func sameContent(_ old: SyncManifest, _ now: SyncExportedRevision,
                            held: (SHA256Hex) throws -> Data?) throws -> Bool {
        let m = now.manifest
        guard m.kind != .delete, old.root == m.root, let root = m.root else { return false }
        func rest(_ records: [SyncRecordDescriptor]) -> [SyncRecordDescriptor] { records.filter { $0.id != root } }
        guard rest(old.records) == rest(m.records),
              let a = old.records.first(where: { $0.id == root }), let b = m.records.first(where: { $0.id == root }) else { return false }
        if a.hash == b.hash { return true }
        func unplaced(_ data: Data?) -> Data? {
            guard let data, var o = (try? JSONValue.parse(data))?.objectValue else { return nil }
            o["folderId"] = nil
            o["parentId"] = nil
            return CanonicalJSON.data(.object(o))
        }
        guard let x = unplaced(try held(a.hash)), let y = unplaced(now.records[b.hash]) else { return false }
        return x == y
    }

    /// Records in the stored scope what an apply changed, so the next capture never takes it for a local scope change
    /// (Lienzo twin `absorbScopeChange`): the received document joins the scope as the peer exported it; other
    /// documents the apply moved in or out (children detached from a deleted folder, a waiting notebook adopted)
    /// follow the sender's revisions and never send an `exit` of their own. A received exit leaves its document in the
    /// stored scope, so the next capture records the same exit here, equal to the received head (nothing is sent).
    func absorbScopeChange(from before: Set<WireUUID>, to after: Set<WireUUID>, applied m: SyncManifest) throws {
        var joined = after.subtracting(before), left = before.subtracting(after)
        if m.kind == .exit { joined.remove(m.doc); left.remove(m.doc) } else { joined.insert(m.doc); left.remove(m.doc) }
        for doc in joined {
            try sql.execute("INSERT OR IGNORE INTO libreta_sync_scope (doc) VALUES (?)", [.text(doc.string)])
            try sql.execute("DELETE FROM libreta_sync_exits WHERE doc = ?", [.text(doc.string)])
            try sql.execute("DELETE FROM libreta_sync_detached WHERE doc = ?", [.text(doc.string)])
        }
        for doc in left { try sql.execute("DELETE FROM libreta_sync_scope WHERE doc = ?", [.text(doc.string)]) }
    }

    // MARK: Objects

    func keep(_ payloads: [SHA256Hex: Data]) throws {
        for (hash, data) in payloads {
            try sql.execute("INSERT OR IGNORE INTO libreta_sync_objects (hash, payload) VALUES (?, ?)", [.text(hash.string), .blob(data)])
        }
    }

    /// Deletes record payloads that no current head, plan or open review of the engine references (on enable and after
    /// each purge), so content purged after the retention does not survive here. Review inputs keep their own copy in
    /// `libreta_sync_review_objects`. A payload collected too early is only fetched again. Kotlin twin: `collectObjects`.
    public func collectObjects() throws {
        guard try !sql.query("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'mochila_sync_heads'", []).isEmpty else { return }
        let manifests = try sql.query(Self.referencedManifests, [])
        var keep = Set<String>()
        for row in manifests {
            // A manifest that does not decode keeps everything: never collect on a partial view.
            guard let bytes = row.blob("bytes"), let m = try? SyncManifestCodec.decode(bytes, expecting: nil) else { return }
            keep.formUnion(m.records.map(\.hash.string))
        }
        let all = try sql.query("SELECT hash FROM libreta_sync_objects", []).compactMap { $0.text("hash") }
        let dead = all.filter { !keep.contains($0) }
        guard !dead.isEmpty else { return }
        try sql.transaction {
            for h in dead { try sql.execute("DELETE FROM libreta_sync_objects WHERE hash = ?", [.text(h)]) }
        }
    }

    static let referencedManifests = """
        SELECT bytes FROM mochila_sync_manifests WHERE digest IN (
            SELECT r.digest FROM mochila_sync_heads h JOIN mochila_sync_revisions r ON r.doc = h.doc AND r.rev = h.rev
            UNION SELECT manifest_hash FROM mochila_sync_plans WHERE state = 'queued'
            UNION SELECT r.digest FROM mochila_sync_reviews v JOIN mochila_sync_revisions r
                ON r.doc = v.doc AND r.rev IN (v.local_head, v.remote_head) WHERE v.state <> 'resolved')
        """

    func record(_ hash: SHA256Hex) throws -> Data? {
        try sql.query("SELECT payload FROM libreta_sync_objects WHERE hash = ?", [.text(hash.string)]).first?.blob("payload")
    }

    // MARK: Export

    public func export(doc: WireUUID, rev: WireUUID, parents: [WireUUID], author: WireUUID,
                       visibility: SyncVisibility) throws -> SyncExportedRevision {
        let shared = try capturedScope ?? currentScope()
        if try exitsScope(doc, scope: shared), try !detachedEdits(doc, parents: parents) {
            // A scope exit without destination metadata (root null, no records, affected [doc]); the peer keeps its
            // copy, detached (WIRE.md «Libreta documents»).
            let manifest = SyncManifest(app: app, doc: doc, rev: rev, author: author, parents: parents, kind: .exit, root: nil,
                                        records: [], affected: [doc], group: nil)
            return SyncExportedRevision(manifest: manifest, manifestBytes: try SyncManifestCodec.encode(manifest), records: [:])
        }
        var visible = visibility
        visible.documents.formUnion(shared)
        let r = try exporter.export(doc: doc, rev: rev, parents: parents, author: author, visibility: visible)
        try keep(r.records)
        return r
    }

    public func readObject(_ hash: SHA256Hex, offset: Int, length: Int) throws -> Data {
        let data: Data
        if let r = try record(hash) {
            data = r
        } else if store.syncHasAsset(hash.string) {
            guard let h = try? FileHandle(forReadingFrom: store.assetURL(hash.string)) else { throw SyncAdapterError(.invalidObject, "object") }
            defer { try? h.close() }
            try h.seek(toOffset: UInt64(max(0, offset)))
            return try h.read(upToCount: max(0, length)) ?? Data()
        } else {
            throw SyncAdapterError(.unauthorized, "object")
        }
        guard offset >= 0, length >= 0, offset <= data.count else { throw SyncAdapterError(.protocolViolation, "offset") }
        return data.subdata(in: offset..<min(data.count, offset + length))
    }

    public func holds(_ hash: SHA256Hex) throws -> Bool {
        if try record(hash) != nil { return true }
        return store.syncHasAsset(hash.string) && FileManager.default.fileExists(atPath: store.assetURL(hash.string).path)
    }

    // MARK: Apply

    /// Records decode in memory and assets move by rename from staging on the same volume: only the journal grows,
    /// by about twice the record bytes.
    public func estimateApply(_ manifest: SyncManifest) throws -> SyncApplyCost {
        SyncApplyCost(scratchBytes: 0, finalCopyBytes: 0, journalBytes: 2 * manifest.records.reduce(0) { $0 + $1.bytes })
    }

    /// The staged revision plus records this library already holds (unchanged records are not fetched again).
    func withHeld(_ revision: SyncStagedRevision) -> SyncStagedRevision {
        var r = revision
        r.staging = HeldStaging(inner: revision.staging, adapter: self)
        return r
    }

    public func validate(_ revision: SyncStagedRevision) throws { try applier.validate(withHeld(revision)) }

    public func apply(_ revision: SyncStagedRevision, expectedHead: WireUUID?) throws -> SyncApplyOutcome {
        // The engine checked `expectedHead` against its heads in this transaction; rows carry no revision.
        _ = expectedHead
        let staged = withHeld(revision)
        let before = try currentScope()
        let outcome = try applier.apply(staged)
        if outcome == .applied {
            var payloads: [SHA256Hex: Data] = [:]
            for d in revision.manifest.records { payloads[d.hash] = try staged.staging.data(d.hash) }
            try keep(payloads)
            try absorbScopeChange(from: before, to: try currentScope(), applied: revision.manifest)
        }
        return outcome
    }

    // MARK: Review, trash and duplicate links (LibretaSyncReviews)

    /// Like validate and apply, over staging plus held records: the engine does not fetch records this device holds.
    public func storeReviewInput(_ revision: SyncStagedRevision, review: SyncReviewRecord) throws {
        try reviews.storeInput(withHeld(revision), review: review)
    }

    public func reviewPreview(_ review: SyncReviewRecord) throws -> SyncReviewPreview { try reviews.preview(review) }

    public func resolve(_ review: SyncReviewRecord, choice: SyncReviewChoice, fork: WireUUID?) throws {
        try reviews.resolve(review, choice: choice, fork: fork)
    }

    public func restore(doc: WireUUID) throws { try reviews.restore(doc: doc) }

    /// Deletes a trashed document for good once the engine's retention has passed.
    public func purge(doc: WireUUID) throws {
        try reviews.purge(doc: doc)
        try collectObjects()
    }

    public func relink(doc: WireUUID, to remote: WireUUID) throws { try reviews.relink(doc: doc, to: remote) }
}

/// Staging that falls back to record payloads the library already holds.
final class HeldStaging: SyncStaging {
    let inner: SyncStaging
    let adapter: LibretaSyncAdapter

    init(inner: SyncStaging, adapter: LibretaSyncAdapter) {
        self.inner = inner
        self.adapter = adapter
    }

    func contains(_ hash: SHA256Hex) -> Bool { inner.contains(hash) || ((try? adapter.record(hash)) ?? nil) != nil }

    func data(_ hash: SHA256Hex) throws -> Data {
        if inner.contains(hash) { return try inner.data(hash) }
        guard let d = try adapter.record(hash) else { throw SyncAdapterError(.invalidObject, "object") }
        return d
    }

    func fileURL(_ hash: SHA256Hex) throws -> URL { try inner.fileURL(hash) }
}
