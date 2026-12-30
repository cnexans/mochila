import Foundation

/// A recoverable deletion (schema v2 `trash`): a board with its whole subtree, one card with its connections, or a
/// folder with the folders and boards inside it, as one delete removed them. Rows stay soft-deleted; the entry
/// remembers where the root was so it can go back.
public struct TrashEntry: Codable, Hashable, Sendable {
    public enum Entity: String, Codable, Sendable { case board, item, folder }

    public var id: String
    public var entity: Entity
    /// The deleted board, card or folder.
    public var entityId: String
    /// The board itself (entity board), the card's board, or the folder itself (entity folder).
    public var boardId: String
    /// Parent board of a deleted board, column of a deleted card, or parent folder of a deleted folder, at deletion time.
    public var parentId: String?
    /// The `board` card that showed the deleted board in its parent.
    public var cardId: String?
    public var title: String
    public var batchId: String
    public var actor: String
    public var deletedAt: Date
    public var restoredAt: Date?
    public var purgedAt: Date?
}

extension Writer {
    /// Groups this write's deletions into trash entries: one per deleted board whose parent was not deleted with it
    /// (members: its subtree's boards, cards and connections, plus its `board` card), and one per other deleted card
    /// (members: the card and the connections deleted with it). Connections deleted alone are not trashed.
    func recordTrash() throws {
        guard !deletedInWrite.isEmpty else { return }
        defer { deletedInWrite.removeAll() }
        var boards: [Board] = [], items: [Item] = [], connections: [Connection] = [], folders: [Folder] = []
        for (entity, id) in deletedInWrite {
            switch entity {
            case .folder: if let f = try store.folder(id, includeDeleted: true), f.deleted { folders.append(f) }
            case .board: if let b = try store.board(id, includeDeleted: true), b.deleted { boards.append(b) }
            case .item: if let i = try store.item(id, includeDeleted: true), i.deleted { items.append(i) }
            case .connection:
                if let c = try db.queryOne("SELECT \(connectionColumns) FROM connections WHERE id = ?", [id]).map(Connection.init(row:)), c.deleted {
                    connections.append(c)
                }
            }
        }
        let deletedBoards = Set(boards.map(\.id))
        func topBoard(_ id: String) -> String? {
            guard deletedBoards.contains(id) else { return nil }
            var current = id
            var seen: Set<String> = [id]
            while let p = boards.first(where: { $0.id == current })?.parentId, deletedBoards.contains(p), seen.insert(p).inserted { current = p }
            return current
        }
        let deletedFolders = Set(folders.map(\.id))
        func topFolder(_ id: String) -> String? {
            guard deletedFolders.contains(id) else { return nil }
            var current = id
            var seen: Set<String> = [id]
            while let p = folders.first(where: { $0.id == current })?.parentId, deletedFolders.contains(p), seen.insert(p).inserted { current = p }
            return current
        }
        var members: [String: [(EntityType, String)]] = [:]
        var entries: [(id: String, entity: TrashEntry.Entity, entityId: String, boardId: String, parentId: String?, cardId: String?, title: String)] = []
        var entryOfRoot: [String: String] = [:]
        // A folder deleted with its parent folder belongs to the parent's entry; so does a top-level board in it.
        var entryOfFolder: [String: String] = [:]
        for f in folders where topFolder(f.id) == f.id {
            let tid = IDGenerator.make()
            entries.append((tid, .folder, f.id, f.id, f.parentId, nil, f.title))
            entryOfFolder[f.id] = tid
        }
        for f in folders { if let top = topFolder(f.id), let tid = entryOfFolder[top] { members[tid, default: []].append((.folder, f.id)) } }
        for b in boards where topBoard(b.id) == b.id {
            if b.parentId == nil, let f = b.folderId, let top = topFolder(f), let tid = entryOfFolder[top] {
                entryOfRoot[b.id] = tid
                continue
            }
            let tid = IDGenerator.make()
            let card = items.first { $0.kind == .board && $0.content.linkedBoardId == b.id && $0.boardId == b.parentId }
            entries.append((tid, .board, b.id, b.id, b.parentId, card?.id, b.title))
            entryOfRoot[b.id] = tid
        }
        var entryOfItem: [String: String] = [:]
        for i in items {
            if let top = topBoard(i.boardId), let tid = entryOfRoot[top] {
                members[tid, default: []].append((.item, i.id)); entryOfItem[i.id] = tid; continue
            }
            if i.kind == .board, let t = i.content.linkedBoardId, let tid = entryOfRoot[t] {
                members[tid, default: []].append((.item, i.id)); entryOfItem[i.id] = tid; continue
            }
            let tid = IDGenerator.make()
            entries.append((tid, .item, i.id, i.boardId, i.parentItemId, nil, Self.trashTitle(i)))
            members[tid, default: []].append((.item, i.id))
            entryOfItem[i.id] = tid
        }
        for b in boards { if let top = topBoard(b.id), let tid = entryOfRoot[top] { members[tid, default: []].append((.board, b.id)) } }
        for c in connections {
            if let top = topBoard(c.boardId), let tid = entryOfRoot[top] { members[tid, default: []].append((.connection, c.id)); continue }
            if let tid = entryOfItem[c.fromId] ?? entryOfItem[c.toId] { members[tid, default: []].append((.connection, c.id)) }
        }
        let now = Date()
        for e in entries {
            try db.run("""
                INSERT INTO trash (id, entity, entity_id, board_id, parent_id, card_id, title, batch_id, actor, deleted_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, [e.id, e.entity.rawValue, e.entityId, e.boardId, e.parentId, e.cardId, e.title, batchId, actor, now])
            for (entity, id) in members[e.id] ?? [] {
                try db.run("INSERT OR IGNORE INTO trash_members (trash_id, entity, entity_id) VALUES (?, ?, ?)", [e.id, entity.rawValue, id])
            }
        }
    }

    static func trashTitle(_ i: Item) -> String {
        if let t = i.content.title, !t.isEmpty { return t }
        if let text = i.content.text {
            let line = text.split(whereSeparator: \.isNewline).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            if !line.isEmpty { return String(line.prefix(80)) }
        }
        return i.content.url ?? i.kind.rawValue
    }

    /// Restores a trash entry: its members come back live. A board returns under its old parent with its `board` card
    /// (re-created when missing) when that parent is live, else at the root. A card needs its board live (`not_found`
    /// otherwise); it leaves a column that is gone, and connections come back only between live cards.
    /// Throws `not_found` for an unknown, restored or purged entry.
    @discardableResult
    public func restoreTrash(_ trashId: String) throws -> TrashEntry {
        guard let entry = try store.trashEntry(trashId), entry.restoredAt == nil, entry.purgedAt == nil else {
            throw LienzoError(.notFound, "trash entry \(trashId) not found or no longer restorable")
        }
        let rows = try db.query("SELECT entity, entity_id FROM trash_members WHERE trash_id = ?", [trashId])
        let memberIds = rows.compactMap { r -> (EntityType, String)? in
            guard let e = r.string("entity").flatMap(EntityType.init(rawValue:)), let id = r.string("entity_id") else { return nil }
            return (e, id)
        }
        try maintenance {
            switch entry.entity {
            case .folder:
                let parentLive = try entry.parentId.flatMap { try store.folder($0) } != nil
                let all = try memberIds.filter { $0.0 == .folder }.compactMap { try store.folder($0.1, includeDeleted: true) }
                for f in all.filter({ $0.id == entry.entityId }) + all.filter({ $0.id != entry.entityId }) where f.deleted {
                    var n = f; n.deleted = false
                    if f.id == entry.entityId { n.parentId = parentLive ? entry.parentId : nil }
                    try commit(folder: n, before: f)
                }
                let boardRows = try memberIds.filter { $0.0 == .board }.compactMap { try store.board($0.1, includeDeleted: true) }
                // Top-level boards first, then the boards inside them.
                let boards = boardRows.filter { $0.parentId == nil } + boardRows.filter { $0.parentId != nil }
                for b in boards where b.deleted {
                    var n = b; n.deleted = false
                    if let p = n.parentId, try store.board(p) == nil { n.parentId = nil }
                    if n.parentId == nil, let f = n.folderId, try store.folder(f) == nil { n.folderId = nil }
                    try commit(board: n, before: b)
                }
                try restoreItems(memberIds, skipping: [])
                for b in boards { try reindexChildLink(boardId: b.id) }
            case .board:
                let parentLive = try entry.parentId.flatMap { try store.board($0) } != nil
                // Boards, shallowest first (a parent before its children).
                let all = try memberIds.filter { $0.0 == .board }.compactMap { try store.board($0.1, includeDeleted: true) }
                let boards = all.filter { $0.id == entry.entityId } + all.filter { $0.id != entry.entityId }
                for b in boards where b.deleted {
                    var n = b; n.deleted = false
                    if b.id == entry.entityId {
                        n.parentId = parentLive ? entry.parentId : nil
                        // Back in its folder when that folder is live, else at the root.
                        if n.parentId == nil, let f = n.folderId, try store.folder(f) == nil { n.folderId = nil }
                    }
                    try commit(board: n, before: b)
                }
                try restoreItems(memberIds, skipping: parentLive ? [] : Set([entry.cardId].compactMap { $0 }))
                if parentLive, let parent = entry.parentId,
                   try cardsLinking(boardId: entry.entityId).first(where: { $0.kind == .board && $0.boardId == parent }) == nil {
                    _ = try addBoardCard(for: entry.entityId, in: parent, placement: .auto, color: nil)
                }
                for b in boards { try reindexChildLink(boardId: b.id) }
            case .item:
                guard try store.board(entry.boardId) != nil else {
                    throw LienzoError(.notFound, "the board of trash entry \(trashId) is deleted; restore it first")
                }
                try restoreItems(memberIds, skipping: [])
            }
        }
        try db.run("UPDATE trash SET restored_at = ? WHERE id = ?", [Date(), trashId])
        return try store.trashEntry(trashId)!
    }

    private func restoreItems(_ memberIds: [(EntityType, String)], skipping: Set<String>) throws {
        var items = try memberIds.filter { $0.0 == .item && !skipping.contains($0.1) }.compactMap { try store.item($0.1, includeDeleted: true) }
        items.sort { ($0.kind == .column ? 0 : 1) < ($1.kind == .column ? 0 : 1) }
        var columns: Set<String> = []
        for i in items where i.deleted {
            guard try store.board(i.boardId) != nil else { continue }
            var n = i; n.deleted = false
            if let p = i.parentItemId {
                if try store.item(p).map({ $0.kind == .column && $0.boardId == i.boardId }) == true { columns.insert(p) } else { n.parentItemId = nil }
            }
            // A ref or board card whose target is gone stays a dangling (unavailable) target.
            try commit(item: n, before: i)
            if i.kind == .column { columns.insert(i.id) }
        }
        for (entity, id) in memberIds where entity == .connection {
            guard let c = try db.queryOne("SELECT \(connectionColumns) FROM connections WHERE id = ?", [id]).map(Connection.init(row:)), c.deleted,
                  let from = try store.item(c.fromId), let to = try store.item(c.toId), from.boardId == c.boardId, to.boardId == c.boardId else { continue }
            var n = c; n.deleted = false
            try commit(connection: n, before: c)
        }
        for column in columns.sorted() { try layoutColumn(column) }
    }

    /// Ends a trash entry's restorability (retention): rows stay soft-deleted as markers.
    public func purgeTrash(_ trashId: String) throws {
        try db.run("UPDATE trash SET purged_at = ? WHERE id = ? AND purged_at IS NULL", [Date(), trashId])
        modifiedOtherRows = true
    }
}

extension LienzoStore {
    /// Restorable entries, newest first: not restored, not purged, and whose root is still deleted (an undo or a sync
    /// restore that brought it back retires the entry).
    public func trashList() throws -> [TrashEntry] {
        try db.query("""
            SELECT \(Self.trashColumns) FROM trash t
            WHERE restored_at IS NULL AND purged_at IS NULL
              AND ((entity = 'board' AND EXISTS (SELECT 1 FROM boards b WHERE b.id = t.entity_id AND b.deleted = 1))
                OR (entity = 'item' AND EXISTS (SELECT 1 FROM items i WHERE i.id = t.entity_id AND i.deleted = 1))
                OR (entity = 'folder' AND EXISTS (SELECT 1 FROM folders f WHERE f.id = t.entity_id AND f.deleted = 1)))
            ORDER BY deleted_at DESC, rowid DESC
            """).map(Self.trashEntry(row:))
    }

    public func trashEntry(_ id: String) throws -> TrashEntry? {
        try db.queryOne("SELECT \(Self.trashColumns) FROM trash WHERE id = ?", [id]).map(Self.trashEntry(row:))
    }

    /// Latest restorable entry for a deleted board or card.
    public func trashEntry(forEntity entityId: String) throws -> TrashEntry? {
        try trashList().first { $0.entityId == entityId }
    }

    static let trashColumns = "id, entity, entity_id, board_id, parent_id, card_id, title, batch_id, actor, deleted_at, restored_at, purged_at"

    static func trashEntry(row r: SQLRow) -> TrashEntry {
        TrashEntry(id: r.string("id") ?? "", entity: TrashEntry.Entity(rawValue: r.string("entity") ?? "") ?? .item,
                   entityId: r.string("entity_id") ?? "", boardId: r.string("board_id") ?? "", parentId: r.string("parent_id"),
                   cardId: r.string("card_id"), title: r.string("title") ?? "", batchId: r.string("batch_id") ?? "",
                   actor: r.string("actor") ?? "", deletedAt: r.date("deleted_at"),
                   restoredAt: r.double("restored_at").map { Date(timeIntervalSince1970: $0) },
                   purgedAt: r.double("purged_at").map { Date(timeIntervalSince1970: $0) })
    }
}
