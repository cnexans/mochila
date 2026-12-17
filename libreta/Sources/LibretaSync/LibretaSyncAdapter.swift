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

    public init(store: LibretaStore, sql: SyncSQL, ids: LibretaSyncIDMap, allocator: LibretaSyncIDAllocator = .random,
                probe: LibretaDirtyEditorProbe? = nil) {
        self.store = store
        self.sql = sql
        exporter = LibretaSyncExporter(store: store, ids: ids, allocator: allocator)
        applier = LibretaSyncApplier(exporter: exporter, probe: probe)
    }

    /// Adapter tables on enable (never at migration: Lecturas stores never get them).
    public static let schema = """
        CREATE TABLE IF NOT EXISTS libreta_sync_objects (hash TEXT PRIMARY KEY NOT NULL, payload BLOB NOT NULL)
        """

    /// Creates the adapter tables and turns change capture on (idempotent).
    public func enable() throws {
        try store.syncCreateAdapterTables()
        try sql.execute(Self.schema, [])
        if try !store.isSyncTrackingEnabled { try store.enableSyncTracking() }
    }

    public var app: String { LibretaSyncExporter.app }
    public var adapterVersion: Int { 1 }

    public static var supportedTypes: [String] {
        (SyncStructure.allCases.map(\.syncTypeID) + ElementKind.allCases.map(\.syncTypeID)).sorted(by: SyncWire.precedes)
    }

    public var supportedTypes: [String] { Self.supportedTypes }

    // MARK: Selection

    public func roots() throws -> [SyncRoot] { try exporter.roots() }
    public func documents(in roots: [SyncMessage.SubscribeRoot]) throws -> [WireUUID] { try exporter.documents(in: roots) }

    public func title(doc: WireUUID) throws -> String? {
        guard let (kind, local) = try exporter.native(doc: doc) else { return nil }
        switch kind {
        case .folder: return try store.folder(local)?.title
        case .notebook: return try store.notebook(local)?.title
        }
    }

    // MARK: Change feed

    public func generation() throws -> Int64 { try store.syncGeneration() }
    public func changes(since generation: Int64) throws -> SyncChangeFeed { try exporter.changes(since: generation) }

    // MARK: Objects

    func keep(_ payloads: [SHA256Hex: Data]) throws {
        for (hash, data) in payloads {
            try sql.execute("INSERT OR IGNORE INTO libreta_sync_objects (hash, payload) VALUES (?, ?)", [.text(hash.string), .blob(data)])
        }
    }

    func record(_ hash: SHA256Hex) throws -> Data? {
        try sql.query("SELECT payload FROM libreta_sync_objects WHERE hash = ?", [.text(hash.string)]).first?.blob("payload")
    }

    // MARK: Export

    public func export(doc: WireUUID, rev: WireUUID, parents: [WireUUID], author: WireUUID,
                       visibility: SyncVisibility) throws -> SyncExportedRevision {
        let r = try exporter.export(doc: doc, rev: rev, parents: parents, author: author, visibility: visibility)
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
        let outcome = try applier.apply(staged)
        if outcome == .applied {
            var payloads: [SHA256Hex: Data] = [:]
            for d in revision.manifest.records { payloads[d.hash] = try staged.staging.data(d.hash) }
            try keep(payloads)
        }
        return outcome
    }

    // MARK: Review and trash (the engine reports divergence as CONFLICT for now; review storage is later work)

    public func storeReviewInput(_ revision: SyncStagedRevision, review: SyncReviewRecord) throws {
        throw SyncNotImplemented("libreta review input")
    }

    public func reviewPreview(_ review: SyncReviewRecord) throws -> SyncReviewPreview {
        SyncReviewPreview(title: try title(doc: review.doc) ?? "", localSummary: "", remoteSummary: "")
    }

    public func resolve(_ review: SyncReviewRecord, choice: SyncReviewChoice, fork: WireUUID?) throws {
        throw SyncNotImplemented("libreta review resolve")
    }

    public func restore(doc: WireUUID) throws {
        guard let (kind, local) = try exporter.native(doc: doc) else { throw SyncAdapterError(.invalidObject, "doc") }
        switch kind {
        case .folder: try store.restoreFolder(local)
        case .notebook: try store.restoreNotebook(local)
        }
    }

    /// Trashed content stays in Libreta's own trash, which empties on its own schedule.
    public func purge(doc: WireUUID) throws {}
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
