import Foundation

/// Result of `LienzoStore.write`.
public struct WriteResult<Value> {
    /// Value returned by the write body.
    public var value: Value
    /// The batch recorded for this write; nil when nothing changed.
    public var batch: Batch?
    /// Number of change-log rows recorded.
    public var changeCount: Int
    /// Boards touched by the write (union of `boardId` and previous `boardId` of changed entities).
    public var boardIds: Set<String>

    public init(value: Value, batch: Batch?, changeCount: Int, boardIds: Set<String>) {
        self.value = value; self.batch = batch; self.changeCount = changeCount; self.boardIds = boardIds
    }
}

/// Entry point of LienzoCore: one open library (SQLite connection + assets dir).
///
/// Threading: a store wraps a single SQLite connection guarded by a recursive lock, so it can be
/// used from any thread; calls are serialized. Several stores (in this or other processes) can open
/// the same library concurrently: SQLite WAL mode, `busy_timeout=5000` and `BEGIN IMMEDIATE` write
/// transactions coordinate them. Read methods can be called inside a `write` body (same connection,
/// sees uncommitted changes of that write).
public final class LienzoStore: @unchecked Sendable {
    public let location: LibraryLocation
    let db: SQLiteDatabase
    private var activeWriter: Writer?

    /// Post `dev.lienzo.changed` after each committed write (macOS only). Default true.
    public var postsNotifications = true

    /// Opens (creating if needed) the library at `location` and runs migrations.
    public init(location: LibraryLocation = .resolve()) throws {
        self.location = location
        try location.ensureExists()
        db = try SQLiteDatabase(path: location.databaseURL.path)
        try Schema.migrate(db)
    }

    /// Opens the library in directory `home`.
    public convenience init(home: URL) throws {
        try self.init(location: LibraryLocation(root: home))
    }

    // MARK: - Writes

    /// Runs `body` as ONE batch in ONE `BEGIN IMMEDIATE` transaction.
    ///
    /// - `actor`: `user` or `agent:<name>`; recorded on every row and change.
    /// - `intent`: free text describing the batch (shown in the activity panel).
    /// - If `body` throws, everything is rolled back and nothing is recorded.
    /// - Agent writes to `readonly` boards throw `readonly`; agent writes touching `confirm` boards
    ///   produce a batch with status `pending`.
    /// - A batch row is only stored when at least one change was recorded.
    /// - After commit, `dev.lienzo.changed` is posted (macOS) when anything changed.
    /// - Nested calls on the same store join the outer write (same batch/transaction).
    /// - `continuing`: record the changes into that existing batch instead of a new one (its row, intent and
    ///   actor stay; it becomes `pending` if this write needs confirmation). Undoing the batch then undoes both
    ///   writes as one step: this is how a card created at once is completed later (link previews, see
    ///   `fillLinkPreview`). Throws `conflict` when that batch was undone or discarded (or is an undo batch);
    ///   a batch id that does not exist yet starts a batch with that id.
    @discardableResult
    public func write<T>(actor: String, intent: String? = nil, continuing batchId: String? = nil,
                         _ body: (Writer) throws -> T) throws -> WriteResult<T> {
        try write(actor: actor, intent: intent, continuing: batchId, allowingUndoBatch: false, body)
    }

    /// `write(actor:intent:continuing:)` that may also continue an applied undo batch (a redo: the link preview
    /// of a card brought back by undoing its undo lands in that batch, `fillLinkPreview`).
    func write<T>(actor: String, intent: String?, continuing batchId: String?, allowingUndoBatch: Bool,
                  _ body: (Writer) throws -> T) throws -> WriteResult<T> {
        db.lock.lock()
        defer { db.lock.unlock() }
        if let outer = activeWriter {
            let value = try body(outer)
            return WriteResult(value: value, batch: nil, changeCount: 0, boardIds: [])
        }
        let writer = Writer(store: self, actor: actor, intent: intent, continuing: batchId)
        activeWriter = writer
        defer { activeWriter = nil }
        let value: T
        do {
            value = try db.writeTransaction {
                if let id = batchId, let existing = try batch(id) {
                    guard existing.status == .applied || existing.status == .pending, existing.undoOf == nil || allowingUndoBatch else {
                        throw LienzoError(.conflict, "batch \(id) is \(existing.status.rawValue); nothing added to it",
                                          hint: "the user undid it while the change was being prepared")
                    }
                    writer.continuedBatch = existing
                }
                let v = try body(writer)
                try writer.finish()
                return v
            }
        } catch {
            throw LienzoError.wrap(error)
        }
        let result = WriteResult(value: value, batch: writer.storedBatch, changeCount: writer.changeCount,
                                 boardIds: writer.touchedBoards)
        if writer.didModify { ChangeNotifier.post(store: self) }
        return result
    }

    /// The writer of the write in progress on this store, if any (for helpers called inside a write).
    public var currentWriter: Writer? {
        db.lock.lock(); defer { db.lock.unlock() }
        return activeWriter
    }

    /// Runs `body` in a read transaction (consistent snapshot across several reads).
    public func read<T>(_ body: () throws -> T) throws -> T {
        do { return try db.readTransaction(body) } catch { throw LienzoError.wrap(error) }
    }

    // MARK: - Maintenance

    /// `PRAGMA integrity_check` result (`ok` when healthy).
    public func integrityCheck() throws -> String { try db.integrityCheck() }

    /// `PRAGMA data_version` (changes when another connection commits).
    public func dataVersion() throws -> Int { try db.dataVersion() }

    /// Highest change sequence number (0 when the log is empty).
    public func latestSeq() throws -> Int {
        try db.scalarInt("SELECT COALESCE(MAX(seq), 0) FROM changes")
    }

    /// Rebuilds the links index and FTS tables from scratch (repair tool).
    public func rebuildIndexes() throws {
        try write(actor: Actor.user, intent: "rebuild indexes") { w in
            try self.db.run("DELETE FROM links")
            try self.db.run("DELETE FROM items_fts")
            try self.db.run("DELETE FROM boards_fts")
            for b in try self.boards() { try w.reindex(board: b) }
            for i in try self.allItems() { try w.reindex(item: i, previousTitle: nil) }
            for row in try self.db.query("SELECT DISTINCT from_id FROM connections WHERE deleted = 0") {
                if let id = row.string("from_id") { try w.reindexConnections(from: id) }
            }
        }
    }
}

// MARK: - Row decoding

let boardColumns = "id, title, parent_id, permission, created_at, updated_at, updated_by, version, deleted, folder_id"
let folderColumns = "id, title, parent_id, created_at, updated_at, updated_by, version, deleted"
let itemColumns = "id, board_id, kind, x, y, w, h, z, color, parent_item_id, sort_index, content, created_at, updated_at, updated_by, version, deleted"
let connectionColumns = "id, board_id, from_id, to_id, label, color, style, shape, points, created_at, updated_at, updated_by, version, deleted"

extension Board {
    init(row: SQLRow) {
        self.init(id: row.string("id") ?? "", title: row.string("title") ?? "",
                  parentId: row.string("parent_id"),
                  permission: BoardPermission(rawValue: row.string("permission") ?? "") ?? .free,
                  folderId: row.string("folder_id"),
                  createdAt: row.date("created_at"), updatedAt: row.date("updated_at"),
                  updatedBy: row.string("updated_by") ?? "", version: row.int("version") ?? 1,
                  deleted: row.bool("deleted"))
    }
}

extension Folder {
    init(row: SQLRow) {
        self.init(id: row.string("id") ?? "", title: row.string("title") ?? "", parentId: row.string("parent_id"),
                  createdAt: row.date("created_at"), updatedAt: row.date("updated_at"),
                  updatedBy: row.string("updated_by") ?? "", version: row.int("version") ?? 1,
                  deleted: row.bool("deleted"))
    }
}

extension Item {
    init(row: SQLRow) {
        let contentJSON = row.string("content") ?? "{}"
        let content = (try? LienzoJSON.decoder.decode(ItemContent.self, from: Data(contentJSON.utf8))) ?? ItemContent()
        let kind = ItemKind(rawValue: row.string("kind") ?? "") ?? .note
        self.init(id: row.string("id") ?? "", boardId: row.string("board_id") ?? "", kind: kind,
                  x: row.double("x") ?? 0, y: row.double("y") ?? 0, w: row.double("w") ?? kind.defaultWidth,
                  h: row.double("h"), z: row.int("z") ?? 0,
                  color: row.string("color").flatMap(ItemColor.init(rawValue:)),
                  parentItemId: row.string("parent_item_id"), sortIndex: row.double("sort_index") ?? 0,
                  content: content, createdAt: row.date("created_at"), updatedAt: row.date("updated_at"),
                  updatedBy: row.string("updated_by") ?? "", version: row.int("version") ?? 1,
                  deleted: row.bool("deleted"))
    }
}

extension Connection {
    init(row: SQLRow) {
        self.init(id: row.string("id") ?? "", boardId: row.string("board_id") ?? "",
                  fromId: row.string("from_id") ?? "", toId: row.string("to_id") ?? "",
                  label: row.string("label"), color: row.string("color").flatMap(ItemColor.init(rawValue:)),
                  style: row.string("style").flatMap(ConnectionStyle.init(rawValue:)),
                  shape: row.string("shape").flatMap(ConnectionShape.init(rawValue:)),
                  points: row.string("points").flatMap { try? LienzoJSON.decoder.decode([ConnectionPoint].self, from: Data($0.utf8)) },
                  createdAt: row.date("created_at"), updatedAt: row.date("updated_at"),
                  updatedBy: row.string("updated_by") ?? "", version: row.int("version") ?? 1,
                  deleted: row.bool("deleted"))
    }
}

extension Asset {
    init(row: SQLRow) {
        self.init(id: row.string("id") ?? "", mime: row.string("mime") ?? "application/octet-stream",
                  size: row.int("size") ?? 0, originalName: row.string("original_name"),
                  width: row.int("width"), height: row.int("height"), createdAt: row.date("created_at"))
    }
}

extension Batch {
    init(row: SQLRow) {
        self.init(id: row.string("id") ?? "", actor: row.string("actor") ?? "", intent: row.string("intent"),
                  status: BatchStatus(rawValue: row.string("status") ?? "") ?? .applied,
                  createdAt: row.date("created_at"), undoOf: row.string("undo_of"))
    }
}

extension Change {
    init(row: SQLRow) {
        func json(_ key: String) -> JSONValue? {
            guard let s = row.string(key) else { return nil }
            return try? LienzoJSON.decoder.decode(JSONValue.self, from: Data(s.utf8))
        }
        self.init(seq: row.int("seq") ?? 0, batchId: row.string("batch_id") ?? "", boardId: row.string("board_id"),
                  entity: EntityType(rawValue: row.string("entity") ?? "") ?? .item,
                  entityId: row.string("entity_id") ?? "", op: ChangeOp(rawValue: row.string("op") ?? "") ?? .update,
                  actor: row.string("actor") ?? "", before: json("before"), after: json("after"), at: row.date("at"))
    }

    /// Boards affected by this change: `boardId` plus the previous board of moved items/connections.
    public var affectedBoardIds: Set<String> {
        var s = Set<String>()
        if let b = boardId { s.insert(b) }
        if let prev = before?["boardId"]?.stringValue { s.insert(prev) }
        if entity == .board, let p = after?["parentId"]?.stringValue { s.insert(p) }
        if entity == .board, let p = before?["parentId"]?.stringValue { s.insert(p) }
        return s
    }
}
