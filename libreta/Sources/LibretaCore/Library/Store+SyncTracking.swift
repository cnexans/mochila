import Foundation

/// Kind of a synced Libreta document (schema v3 `sync_dirty.doc_kind`).
@_spi(Sync) public enum SyncDocumentKind: String, Sendable, Hashable, CaseIterable {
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
