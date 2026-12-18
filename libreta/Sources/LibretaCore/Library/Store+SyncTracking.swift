import Foundation

/// Kind of a synced Libreta document (schema v3 `sync_dirty.doc_kind`).
public enum SyncDocumentKind: String, Sendable, Hashable, CaseIterable {
    case folder
    case notebook
}

/// One document whose synced rows changed at `generation` (deletions included).
@_spi(Sync) public struct SyncDirtyDocument: Hashable, Sendable {
    public var kind: SyncDocumentKind
    public var nativeId: String
    public var generation: Int64

    public init(kind: SyncDocumentKind, nativeId: String, generation: Int64) {
        self.kind = kind
        self.nativeId = nativeId
        self.generation = generation
    }
}

/// Change tracking for personal-device sync (schema v3; RFC «Adapter obligations»). Inert until
/// `enableSyncTracking()`: Lecturas' notes and scratch stores never call it, so their triggers never write.
extension LibretaStore {
    /// Stamps the rows the triggers marked during this outer write with one new generation. Runs inside the write's
    /// transaction after `flushTouches`, so it costs one indexed probe of an empty table when tracking is off.
    func flushSyncGeneration() throws {
        let bumped = try db.run("""
            UPDATE sync_generation SET value = value + 1
            WHERE EXISTS (SELECT 1 FROM sync_dirty WHERE generation > (SELECT value FROM sync_generation))
            """)
        if bumped > 0 { try db.run("UPDATE sync_dirty SET born = 0 WHERE born = 1") }
    }

    @_spi(Sync) public var isSyncTrackingEnabled: Bool {
        get throws { try db.queryOne("SELECT enabled FROM sync_tracking")?.int64("enabled") ?? 0 != 0 }
    }

    /// Turns tracking on and marks every folder and notebook (trashed ones included) dirty as the baseline, in one
    /// write. Idempotent: enabling again re-marks everything, which is harmless.
    @_spi(Sync) public func enableSyncTracking() throws {
        try syncCreateAdapterTables()
        try write {
            try db.run("UPDATE sync_tracking SET enabled = 1")
            for (kind, table) in [("folder", "folders"), ("notebook", "notebooks")] {
                try db.run("""
                    INSERT INTO sync_dirty (doc_kind, native_id, generation)
                    SELECT ?, id, (SELECT value FROM sync_generation) + 1 FROM \(table) WHERE true
                    ON CONFLICT (doc_kind, native_id) DO UPDATE SET generation = excluded.generation
                    """, [kind])
            }
        }
    }

    /// Turns tracking off; existing marks stay (a later enable re-baselines).
    @_spi(Sync) public func disableSyncTracking() throws {
        try write { _ = try db.run("UPDATE sync_tracking SET enabled = 0") }
    }

    /// Runs `body` in one write with the change triggers off, restoring the flag after: for writes a received
    /// revision implies but that are not local edits (a remote folder delete moving its live children to the parent
    /// first). Marks already present stay, so concurrent local work is still captured.
    @_spi(Sync) public func syncUntracked<T>(_ body: () throws -> T) throws -> T {
        try write {
            let was = try db.queryOne("SELECT enabled FROM sync_tracking")?.int64("enabled") ?? 0
            try db.run("UPDATE sync_tracking SET enabled = 0")
            defer { _ = try? db.run("UPDATE sync_tracking SET enabled = \(was == 0 ? 0 : 1)") }
            return try body()
        }
    }

    /// The last committed generation. Rows written by raw SQL outside `write` are stamped at the next write.
    @_spi(Sync) public func syncGeneration() throws -> Int64 {
        try read { try db.queryOne("SELECT value FROM sync_generation")?.int64("value") ?? 0 }
    }

    /// Documents changed after `generation`, with the generation the answer is consistent with. Runs as a write so
    /// that marks left by raw SQL paths (another connection, maintenance) are stamped first.
    @_spi(Sync) public func syncChanges(since generation: Int64) throws -> (generation: Int64, documents: [SyncDirtyDocument]) {
        try write {
            try flushSyncGeneration()
            let current = try db.queryOne("SELECT value FROM sync_generation")?.int64("value") ?? 0
            let rows = try db.query("""
                SELECT doc_kind, native_id, generation FROM sync_dirty WHERE generation > ? AND generation <= ?
                ORDER BY doc_kind, native_id
                """, [generation, current])
            let docs = rows.compactMap { r -> SyncDirtyDocument? in
                guard let kind = SyncDocumentKind(rawValue: r.string("doc_kind") ?? ""), let id = r.string("native_id") else {
                    return nil
                }
                return SyncDirtyDocument(kind: kind, nativeId: id, generation: r.int64("generation") ?? 0)
            }
            return (current, docs)
        }
    }
}

/// Consistent reads for the sync adapter's enumeration and export (LibretaSync).
extension LibretaStore {
    /// Live (not trashed) folders and notebooks, by id.
    @_spi(Sync) public func syncLiveDocuments() throws -> (folders: [Folder], notebooks: [Notebook]) {
        try read {
            let folders = try db.query("SELECT \(folderColumns) FROM folders WHERE deleted_at IS NULL ORDER BY id").map(Folder.init(row:))
            let notebooks = try db.query("SELECT \(notebookColumns) FROM notebooks WHERE deleted_at IS NULL ORDER BY id")
                .map(Notebook.init(row:))
            return (folders, notebooks)
        }
    }

    /// Every folder and notebook, trashed ones included (a grant still covers a document after it went to the trash,
    /// so its delete reaches the peer).
    @_spi(Sync) public func syncAllDocuments() throws -> (folders: [Folder], notebooks: [Notebook]) {
        try read {
            let folders = try db.query("SELECT \(folderColumns) FROM folders ORDER BY id").map(Folder.init(row:))
            let notebooks = try db.query("SELECT \(notebookColumns) FROM notebooks ORDER BY id").map(Notebook.init(row:))
            return (folders, notebooks)
        }
    }

    /// Approximate synced size of a notebook: element rows plus the distinct assets its live content uses.
    @_spi(Sync) public func syncNotebookBytes(_ id: String) throws -> Int {
        try read {
            let rows = try db.queryOne("""
                SELECT IFNULL(SUM(length(e.data_json) + IFNULL(length(e.stroke_blob), 0)), 0) AS n
                FROM elements e JOIN pages p ON p.id = e.page_id WHERE p.notebook_id = ? AND p.deleted_at IS NULL
                """, [id])?.int("n") ?? 0
            // Asset IDs from the JSON columns only: decoding every element (stroke blobs included) made ROOTS and the
            // selection screen read the whole library. Only image elements carry an asset.
            var assets = Set<String>()
            if let n = try notebook(id), let a = n.cover.imageAssetId { assets.insert(a) }
            for r in try db.query("""
                SELECT background_json AS j FROM pages WHERE notebook_id = ? AND deleted_at IS NULL AND background_json IS NOT NULL
                UNION ALL
                SELECT e.data_json AS j FROM elements e JOIN pages p ON p.id = e.page_id
                WHERE p.notebook_id = ? AND p.deleted_at IS NULL AND e.kind = 'image'
                """, [id, id]) {
                if let j = r.string("j"), let a = (try? JSONValue.parse(j))?["assetId"]?.stringValue { assets.insert(a) }
            }
            var bytes = rows
            for a in assets { bytes += try asset(a)?.byteSize ?? 0 }
            return bytes
        }
    }
}
