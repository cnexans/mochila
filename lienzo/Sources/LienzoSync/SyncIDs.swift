import Foundation
import LienzoCore
import MochilaSyncCore

/// `SyncSQL` over the library connection, so engine rows (`mochila_sync_*`) commit in the same transaction as the board
/// rows the adapter writes (RFC «Incremental transfer and recovery»).
public final class LienzoSyncSQL: SyncSQL {
    public let store: LienzoStore

    /// Every engine path (CLI, service, app controller) goes through this bridge. Lienzo opens its connection with
    /// WAL and synchronous=NORMAL; a sync commit is acknowledged to the peer (COMMITTED/STORED) and must survive power
    /// loss, so the connection switches to synchronous=FULL here (RFC «No acknowledgment before durability»).
    public init(store: LienzoStore) {
        self.store = store
        _ = try? store.syncExecute("PRAGMA synchronous=FULL")
    }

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
        // Declared parent (local IDs) of each received board: a child that arrives before its parent stays detached
        // until the parent's ownership card adopts it, and still belongs to the parent's recursive scope meanwhile.
        """
        CREATE TABLE IF NOT EXISTS lienzo_sync_parents (
            board TEXT PRIMARY KEY,
            parent TEXT NOT NULL
        )
        """,
        detachedTable,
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

    // MARK: Boards a peer's apply detached

    /// Boards (local IDs) an apply from `peer` left detached at the root: a child released by a removed ownership card,
    /// a parent's deletion or a scope exit, or a received board whose parent has not arrived. That peer's board card
    /// may adopt them (`SyncedBoard.reachable`) even when they are outside its scope meanwhile (an interrupted move).
    static let detachedTable = """
        CREATE TABLE IF NOT EXISTS lienzo_sync_detached (
            board TEXT NOT NULL,
            peer TEXT NOT NULL,
            PRIMARY KEY (board, peer)
        )
        """

    func markDetached(_ boards: [String], by peer: SHA256Hex) throws {
        try store.syncExecute(Self.detachedTable)
        for b in boards {
            try store.syncExecute("INSERT OR IGNORE INTO lienzo_sync_detached (board, peer) VALUES (?, ?)", [.text(b), .text(peer.string)])
        }
    }

    func detached(by peer: SHA256Hex) throws -> Set<String> {
        try store.syncExecute(Self.detachedTable)
        return Set(try store.syncQuery("SELECT board FROM lienzo_sync_detached WHERE peer = ?", [.text(peer.string)])
            .compactMap { if case .text(let s)? = $0.values.first { return s } else { return nil } })
    }

    /// Boards placed under a parent since (adopted, moved) or gone no longer wait for adoption.
    func forgetPlacedDetached() throws {
        try store.syncExecute(Self.detachedTable)
        try store.syncExecute(
            "DELETE FROM lienzo_sync_detached WHERE board NOT IN (SELECT id FROM boards WHERE parent_id IS NULL AND deleted = 0)")
    }

    // MARK: Declared parents of received boards

    func setDeclaredParent(board: String, parent: String?) throws {
        if let parent {
            try store.syncExecute("INSERT OR REPLACE INTO lienzo_sync_parents (board, parent) VALUES (?, ?)", [.text(board), .text(parent)])
        } else {
            try store.syncExecute("DELETE FROM lienzo_sync_parents WHERE board = ?", [.text(board)])
        }
    }

    /// Forgets the declared parent `board` of every received board that is detached here and not in `keeping`.
    func releaseDeclaredChildren(of board: String, keeping: Set<String>) throws {
        let rows = try store.syncQuery("""
            SELECT p.board FROM lienzo_sync_parents p JOIN boards x ON x.id = p.board
            WHERE p.parent = ? AND x.parent_id IS NULL
            """, [.text(board)])
        for row in rows {
            guard case .text(let child)? = row.values.first, !keeping.contains(child) else { continue }
            try store.syncExecute("DELETE FROM lienzo_sync_parents WHERE board = ?", [.text(child)])
        }
    }

    func declaredParent(of board: String) throws -> String? {
        try store.syncQuery("SELECT parent FROM lienzo_sync_parents WHERE board = ?", [.text(board)])
            .first.flatMap { if case .text(let s)? = $0.values.first { return s } else { return nil } }
    }

    /// Boards under `board` in a recursive selection: live descendants, trashed descendants that already have a
    /// logical ID (synced before; their deletion must still reach the peer, which keeps advertising them), detached
    /// boards that declared it (or one of those) as their parent and wait for adoption, and children its board cards
    /// own that have not arrived yet (mapped, no row), with their own descendants.
    public func scopeDescendants(of board: String) throws -> [String] {
        var out: [String] = []
        var seen: Set<String> = [board]
        var queue = [board]
        while !queue.isEmpty {
            let b = queue.removeFirst()
            var next = try store.descendantIds(of: b)
            next += try trashedMappedChildren(of: b)
            next += try store.syncQuery("""
                SELECT p.board FROM lienzo_sync_parents p JOIN boards x ON x.id = p.board
                WHERE p.parent = ? AND x.parent_id IS NULL ORDER BY p.board
                """, [.text(b)]).compactMap { if case .text(let s)? = $0.values.first { return s } else { return nil } }
            next += try store.syncQuery("""
                SELECT DISTINCT json_extract(i.content, '$.linkedBoardId') FROM items i JOIN lienzo_sync_ids m
                  ON m.kind = 'board' AND m.local = json_extract(i.content, '$.linkedBoardId')
                WHERE i.board_id = ? AND i.kind = 'board' AND i.deleted = 0
                  AND NOT EXISTS (SELECT 1 FROM boards x WHERE x.id = m.local)
                ORDER BY 1
                """, [.text(b)]).compactMap { if case .text(let s)? = $0.values.first { return s } else { return nil } }
            for c in next where !seen.contains(c) {
                seen.insert(c)
                out.append(c)
                queue.append(c)
            }
        }
        return out
    }

    /// Trashed boards with a logical ID whose parent is `board` (nil: every trashed board with a logical ID), by id.
    func trashedMappedChildren(of board: String?) throws -> [String] {
        let rows = try store.syncQuery("""
            SELECT b.id FROM boards b JOIN lienzo_sync_ids m ON m.kind = 'board' AND m.local = b.id
            WHERE b.deleted = 1 AND (? IS NULL OR b.parent_id = ?) ORDER BY b.id
            """, [board.map { .text($0) } ?? .null, board.map { .text($0) } ?? .null])
        return rows.compactMap { if case .text(let s)? = $0.values.first { return s } else { return nil } }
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
