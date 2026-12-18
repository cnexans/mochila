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
        if enabled { try db.requireFullSync() }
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
    /// The connection moves to `synchronous=FULL` first (WAL with NORMAL survives an app crash but not power loss), so
    /// the engine replies COMMITTED/STORED only after a durable commit (RFC/WIRE «only after durability»).
    public func syncTransaction<T>(_ body: () throws -> T) throws -> T {
        try db.requireFullSync()
        return try db.writeTransaction(body)
    }
}

/// A board's approved state for sync export: what it would be without any `pending` agent batch.
public struct SyncBoardState: Equatable, Sendable {
    /// The board row (deleted rows included); nil when it only exists through a pending batch.
    public var board: Board?
    /// Live cards of the board, ascending by id.
    public var items: [Item]
    /// Live connections of the board whose endpoints are live cards of it, ascending by id.
    public var connections: [Connection]
    /// True when a pending batch touches this board (the change feed defers it).
    public var hasPending: Bool
}

extension LienzoStore {
    /// The approved state of `boardId` (RFC «Adapter obligations», Lienzo: exclude unapproved agent batches). Every
    /// entity touched by a pending batch is taken as the `before` of its FIRST pending change (absent when that change
    /// created it), so pending work never leaves the device until the user accepts it.
    public func syncApprovedState(boardId: String) throws -> SyncBoardState {
        try read {
            var first: [String: String?] = [:]  // "<entity>:<id>" -> before JSON of the first pending change
            var pendingItemIds: Set<String> = []
            var pendingConnectionIds: Set<String> = []
            var hasPending = false
            let rows = try db.query("""
                SELECT c.entity AS entity, c.entity_id AS id, c.board_id AS board, c."before" AS before
                FROM changes c JOIN batches b ON b.id = c.batch_id WHERE b.status = 'pending' ORDER BY c.seq
                """)
            for row in rows {
                let entity = row.string("entity") ?? "", id = row.string("id") ?? ""
                let key = entity + ":" + id
                if first[key] == nil { first[key] = .some(row.string("before")) }
                let beforeBoard = row.string("before").flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }?["boardId"] as? String
                let touches = row.string("board") == boardId || beforeBoard == boardId || (entity == "board" && id == boardId)
                if touches { hasPending = true }
                if entity == "item", touches { pendingItemIds.insert(id) }
                if entity == "connection", touches { pendingConnectionIds.insert(id) }
            }
            func approved<T: Decodable>(_ entity: String, _ id: String, current: () throws -> T?) throws -> T? {
                guard let before = first[entity + ":" + id] else { return try current() }
                guard let json = before else { return nil }
                return try LienzoJSON.decoder.decode(T.self, from: Data(json.utf8))
            }
            let board: Board? = try approved("board", boardId) { try self.board(boardId, includeDeleted: true) }
            var itemIds = Set(try db.query("SELECT id FROM items WHERE board_id = ?", [boardId]).compactMap { $0.string("id") })
            itemIds.formUnion(pendingItemIds)
            var items: [Item] = []
            for id in itemIds.sorted() {
                if let i: Item = try approved("item", id, current: { try self.item(id, includeDeleted: true) }), i.boardId == boardId, !i.deleted {
                    items.append(i)
                }
            }
            let live = Set(items.map(\.id))
            var connectionIds = Set(try db.query("SELECT id FROM connections WHERE board_id = ?", [boardId]).compactMap { $0.string("id") })
            connectionIds.formUnion(pendingConnectionIds)
            var connections: [Connection] = []
            for id in connectionIds.sorted() {
                let current = { try self.db.queryOne("SELECT \(connectionColumns) FROM connections WHERE id = ?", [id]).map(Connection.init(row:)) }
                if let c: Connection = try approved("connection", id, current: current), c.boardId == boardId, !c.deleted,
                   live.contains(c.fromId), live.contains(c.toId) {
                    connections.append(c)
                }
            }
            return SyncBoardState(board: board, items: items, connections: connections, hasPending: hasPending)
        }
    }

    /// Boards a pending agent batch touches (deferred by the sync change feed until accepted or discarded).
    public func syncPendingBoards() throws -> Set<String> {
        var out: Set<String> = []
        for row in try db.query("""
            SELECT c.board_id AS b, json_extract(c."before", '$.boardId') AS pb, c.entity AS e, c.entity_id AS id
            FROM changes c JOIN batches b ON b.id = c.batch_id WHERE b.status = 'pending'
            """) {
            if let b = row.string("b") { out.insert(b) }
            if let b = row.string("pb") { out.insert(b) }
            if row.string("e") == "board", let id = row.string("id") { out.insert(id) }
        }
        return out
    }
}
