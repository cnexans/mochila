import Foundation
import LienzoCore
import MochilaSyncCore

/// `SyncSQL` over the library connection, so engine rows (`mochila_sync_*`) commit in the same transaction as the board
/// rows the adapter writes (RFC «Incremental transfer and recovery»).
public final class LienzoSyncSQL: SyncSQL {
    public let store: LienzoStore

    public init(store: LienzoStore) { self.store = store }

    @discardableResult
    public func execute(_ sql: String, _ args: [SyncSQLValue]) throws -> Int {
        try store.syncExecute(sql, args.map(Self.lienzo))
    }

    public func query(_ sql: String, _ args: [SyncSQLValue]) throws -> [SyncSQLRow] {
        try store.syncQuery(sql, args.map(Self.lienzo)).map { row in
            SyncSQLRow(columns: row.columns, values: row.values.map(Self.sync))
        }
    }

    public func transaction<T>(_ body: () throws -> T) throws -> T { try store.syncTransaction(body) }

    static func lienzo(_ v: SyncSQLValue) -> LienzoSQLValue {
        switch v {
        case .null: return .null
        case .int(let i): return .int(i)
        case .real(let d): return .double(d)
        case .text(let s): return .text(s)
        case .blob(let b): return .blob(b)
        }
    }

    static func sync(_ v: LienzoSQLValue) -> SyncSQLValue {
        switch v {
        case .null: return .null
        case .int(let i): return .int(i)
        case .double(let d): return .real(d)
        case .text(let s): return .text(s)
        case .blob(let b): return .blob(b)
        }
    }
}

/// Logical UUIDs of boards, cards and connections (RFC: sync preserves mappings; native IDs never travel). Created
/// idempotently by `enable`, never by a migration. One logical ID per local ID and kind, and the reverse.
public final class LienzoSyncIDs {
    public enum Kind: String, CaseIterable, Sendable {
        case board, item, connection
    }

    let store: LienzoStore

    public init(store: LienzoStore) { self.store = store }

    public static let schema = [
        """
        CREATE TABLE IF NOT EXISTS lienzo_sync_ids (
            kind TEXT NOT NULL,
            local TEXT NOT NULL,
            logical TEXT NOT NULL,
            PRIMARY KEY (kind, local)
        )
        """,
        "CREATE UNIQUE INDEX IF NOT EXISTS lienzo_sync_ids_logical ON lienzo_sync_ids(kind, logical)",
        """
        CREATE TABLE IF NOT EXISTS lienzo_sync_objects (
            hash TEXT PRIMARY KEY,
            data BLOB NOT NULL
        )
        """,
    ]

    /// Creates the mapping and payload tables (idempotent).
    public func enable() throws {
        try store.syncTransaction {
            for sql in Self.schema { try store.syncExecute(sql) }
        }
    }

    public func logical(_ kind: Kind, _ local: String) throws -> WireUUID? {
        try store.syncQuery("SELECT logical FROM lienzo_sync_ids WHERE kind = ? AND local = ?", [.text(kind.rawValue), .text(local)])
            .first.flatMap { row in row.values.first.flatMap { if case .text(let s) = $0 { return WireUUID(s) } else { return nil } } }
    }

    /// The logical ID of `local`, allocating a random one on first use.
    public func logicalOrCreate(_ kind: Kind, _ local: String) throws -> WireUUID {
        if let existing = try logical(kind, local) { return existing }
        let id = WireUUID.random()
        try map(kind, local: local, logical: id)
        return id
    }

    public func local(_ kind: Kind, _ logical: WireUUID) throws -> String? {
        try store.syncQuery("SELECT local FROM lienzo_sync_ids WHERE kind = ? AND logical = ?", [.text(kind.rawValue), .text(logical.string)])
            .first.flatMap { row in row.values.first.flatMap { if case .text(let s) = $0 { return s } else { return nil } } }
    }

    public func map(_ kind: Kind, local: String, logical: WireUUID) throws {
        try store.syncTransaction {
            try store.syncExecute("INSERT INTO lienzo_sync_ids (kind, local, logical) VALUES (?, ?, ?)",
                                  [.text(kind.rawValue), .text(local), .text(logical.string)])
        }
    }

    // MARK: Record payloads kept for `readObject` (small; assets live in the library's assets directory)

    func saveObject(_ hash: SHA256Hex, _ data: Data) throws {
        try store.syncExecute("INSERT OR IGNORE INTO lienzo_sync_objects (hash, data) VALUES (?, ?)", [.text(hash.string), .blob(data)])
    }

    func object(_ hash: SHA256Hex) throws -> Data? {
        try store.syncQuery("SELECT data FROM lienzo_sync_objects WHERE hash = ?", [.text(hash.string)])
            .first.flatMap { row in row.values.first.flatMap { if case .blob(let d) = $0 { return d } else { return nil } } }
    }
}
