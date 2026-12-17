import Foundation

/// A SQLite value exchanged with the sync bridge (`LienzoSync` adapts it to `SyncSQLValue`).
public enum LienzoSQLValue: Equatable, Sendable {
    case null
    case int(Int64)
    case double(Double)
    case text(String)
    case blob(Data)

    var sql: SQLValue {
        switch self {
        case .null: return .null
        case .int(let v): return .int(v)
        case .double(let v): return .double(v)
        case .text(let v): return .text(v)
        case .blob(let v): return .blob(v)
        }
    }

    init(_ v: SQLValue) {
        switch v {
        case .null: self = .null
        case .int(let i): self = .int(i)
        case .double(let d): self = .double(d)
        case .text(let s): self = .text(s)
        case .blob(let b): self = .blob(b)
        }
    }
}

/// One row read through `LienzoStore.syncQuery`, columns in query order.
public struct LienzoSQLRow: Equatable, Sendable {
    public let columns: [String]
    public let values: [LienzoSQLValue]
}

/// Sync change capture (schema v2) and the raw SQL bridge used only by `LienzoSync`.
///
/// `Writer.finish` records the boards each outer write changed in `sync_dirty` under one new `sync_generation`, but only
/// while `sync_tracking.enabled` is set (turned on when the user enables sync). Accepting or discarding a pending agent
/// batch (`Writer.setStatus`) marks that batch's boards too. Derived state (links, FTS, column-child x/y) never does.
extension LienzoStore {
    /// Whether `Writer.finish` records dirty boards.
    public func syncTrackingEnabled() throws -> Bool {
        try db.scalarInt("SELECT enabled FROM sync_tracking WHERE id = 1") != 0
    }

    /// Turns change capture on or off (idempotent).
    public func setSyncTracking(_ enabled: Bool) throws {
        db.lock.lock(); defer { db.lock.unlock() }
        try db.writeTransaction {
            try db.run("UPDATE sync_tracking SET enabled = ? WHERE id = 1", [enabled])
        }
    }

    /// The current sync generation (0 before the first tracked write).
    public func syncGeneration() throws -> Int64 {
        Int64(try db.scalarInt("SELECT generation FROM sync_generation WHERE id = 1"))
    }

    /// Boards marked dirty after `generation`, ascending by id.
    public func syncDirtyBoards(since generation: Int64) throws -> [String] {
        try db.query("SELECT board_id FROM sync_dirty WHERE generation > ? ORDER BY board_id", [generation])
            .compactMap { $0.string("board_id") }
    }

    // MARK: Raw bridge (LienzoSync's SyncSQL)

    /// Runs one statement on the library connection; joins an open write. Returns the changed row count.
    @discardableResult
    public func syncExecute(_ sql: String, _ args: [LienzoSQLValue] = []) throws -> Int {
        try db.run(sql, args.map(\.sql))
    }

    public func syncQuery(_ sql: String, _ args: [LienzoSQLValue] = []) throws -> [LienzoSQLRow] {
        try db.query(sql, args.map(\.sql)).map { row in
            let names = row.columns.sorted { $0.value < $1.value }.map(\.key)
            return LienzoSQLRow(columns: names, values: row.values.map(LienzoSQLValue.init))
        }
    }

    /// Runs `body` atomically on the library connection: a savepoint inside an open transaction, else BEGIN IMMEDIATE.
    public func syncTransaction<T>(_ body: () throws -> T) throws -> T {
        try db.writeTransaction(body)
    }
}
