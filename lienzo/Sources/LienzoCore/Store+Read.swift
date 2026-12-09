import Foundation

/// One row of `LienzoStore.boardList()` (tree-ordered).
public struct BoardListEntry: Codable, Hashable, Sendable {
    public var board: Board
    public var path: String
    /// 0 for roots.
    public var depth: Int
    /// Live items on the board.
    public var itemCount: Int
    /// Live child boards.
    public var childCount: Int
}

extension LienzoStore {
    // MARK: Boards

    /// Board by exact id (nil if missing; deleted boards only when `includeDeleted`).
    public func board(_ id: String, includeDeleted: Bool = false) throws -> Board? {
        try db.queryOne("SELECT \(boardColumns) FROM boards WHERE id = ?" + (includeDeleted ? "" : " AND deleted = 0"), [id])
            .map(Board.init(row:))
    }

    /// Board by id or throws `not_found`.
    public func requireBoard(_ id: String) throws -> Board {
        guard let b = try board(id) else { throw LienzoError.notFound("board", id) }
        return b
    }

    /// All live boards ordered by title.
    public func boards(includeDeleted: Bool = false) throws -> [Board] {
        try db.query("SELECT \(boardColumns) FROM boards" + (includeDeleted ? "" : " WHERE deleted = 0") + " ORDER BY title COLLATE NOCASE, created_at")
            .map(Board.init(row:))
    }

    /// Live root boards (no parent) ordered by title.
    public func rootBoards() throws -> [Board] {
        try db.query("SELECT \(boardColumns) FROM boards WHERE deleted = 0 AND parent_id IS NULL ORDER BY title COLLATE NOCASE, created_at")
            .map(Board.init(row:))
    }

    /// Live child boards of `boardId` ordered by title.
    public func children(of boardId: String) throws -> [Board] {
        try db.query("SELECT \(boardColumns) FROM boards WHERE deleted = 0 AND parent_id = ? ORDER BY title COLLATE NOCASE, created_at", [boardId])
            .map(Board.init(row:))
    }

    /// Ancestors from the root down to the board's parent.
    public func ancestors(of boardId: String) throws -> [Board] {
        var chain: [Board] = []
        var seen: Set<String> = [boardId]
        var current = try board(boardId, includeDeleted: true)?.parentId
        while let id = current, !seen.contains(id), let b = try board(id, includeDeleted: true) {
            chain.insert(b, at: 0)
            seen.insert(id)
            current = b.parentId
        }
        return chain
    }

    /// Ids of all live descendants (children, grandchildren, ...).
    public func descendantIds(of boardId: String) throws -> [String] {
        var result: [String] = []
        var queue = [boardId]
        var seen: Set<String> = [boardId]
        while !queue.isEmpty {
            let id = queue.removeFirst()
            for row in try db.query("SELECT id FROM boards WHERE parent_id = ? AND deleted = 0", [id]) {
                guard let c = row.string("id"), !seen.contains(c) else { continue }
                seen.insert(c); result.append(c); queue.append(c)
            }
        }
        return result
    }

    /// Board path like `/Investigación/Lanzamiento Q1`.
    public func path(of boardId: String) throws -> String {
        guard let b = try board(boardId, includeDeleted: true) else { return "/" }
        let titles = try ancestors(of: boardId).map(\.title) + [b.title]
        return "/" + titles.joined(separator: "/")
    }

    /// Number of live items on a board (including items inside columns).
    public func itemCount(in boardId: String) throws -> Int {
        try db.scalarInt("SELECT COUNT(*) FROM items WHERE board_id = ? AND deleted = 0", [boardId])
    }

    /// All live boards in tree order (parents before children, siblings by title) with counts.
    public func boardList() throws -> [BoardListEntry] {
        let all = try boards()
        var counts: [String: Int] = [:]
        for row in try db.query("SELECT board_id, COUNT(*) AS n FROM items WHERE deleted = 0 GROUP BY board_id") {
            if let b = row.string("board_id") { counts[b] = row.int("n") ?? 0 }
        }
        let ids = Set(all.map(\.id))
        var byParent: [String?: [Board]] = [:]
        for b in all {
            // Boards whose parent is missing/deleted are shown as roots.
            let key: String? = b.parentId.flatMap { ids.contains($0) ? $0 : nil }
            byParent[key, default: []].append(b)
        }
        var result: [BoardListEntry] = []
        var visited: Set<String> = []
        func visit(_ parent: String?, depth: Int, prefix: String) {
            for b in byParent[parent] ?? [] where !visited.contains(b.id) {
                visited.insert(b.id)
                let path = prefix + "/" + b.title
                result.append(BoardListEntry(board: b, path: path, depth: depth, itemCount: counts[b.id] ?? 0,
                                             childCount: byParent[b.id]?.count ?? 0))
                visit(b.id, depth: depth + 1, prefix: path)
            }
        }
        visit(nil, depth: 0, prefix: "")
        return result
    }

    // MARK: Items

    /// Item by exact id.
    public func item(_ id: String, includeDeleted: Bool = false) throws -> Item? {
        try db.queryOne("SELECT \(itemColumns) FROM items WHERE id = ?" + (includeDeleted ? "" : " AND deleted = 0"), [id])
            .map(Item.init(row:))
    }

    /// Item by id or throws `not_found`.
    public func requireItem(_ id: String) throws -> Item {
        guard let i = try item(id) else { throw LienzoError.notFound("item", id) }
        return i
    }

    /// Live items of a board ordered by z, then creation time.
    public func items(in boardId: String) throws -> [Item] {
        try db.query("SELECT \(itemColumns) FROM items WHERE board_id = ? AND deleted = 0 ORDER BY z, created_at, id", [boardId])
            .map(Item.init(row:))
    }

    /// The first `limit` live top-level cards of a board in reading order (y, then x): board-card
    /// previews without loading the whole board.
    public func previewItems(in boardId: String, limit: Int) throws -> [Item] {
        try db.query("""
            SELECT \(itemColumns) FROM items WHERE board_id = ? AND deleted = 0 AND parent_item_id IS NULL
            ORDER BY y, x, id LIMIT ?
            """, [boardId, max(0, limit)]).map(Item.init(row:))
    }

    /// Live items inside a column ordered by `sortIndex`.
    public func columnChildren(_ columnId: String) throws -> [Item] {
        try db.query("SELECT \(itemColumns) FROM items WHERE parent_item_id = ? AND deleted = 0 ORDER BY sort_index, created_at, id", [columnId])
            .map(Item.init(row:))
    }

    func allItems() throws -> [Item] {
        try db.query("SELECT \(itemColumns) FROM items WHERE deleted = 0").map(Item.init(row:))
    }

    // MARK: Connections

    public func connection(_ id: String, includeDeleted: Bool = false) throws -> Connection? {
        try db.queryOne("SELECT \(connectionColumns) FROM connections WHERE id = ?" + (includeDeleted ? "" : " AND deleted = 0"), [id])
            .map(Connection.init(row:))
    }

    /// Live connections of a board.
    public func connections(in boardId: String) throws -> [Connection] {
        try db.query("SELECT \(connectionColumns) FROM connections WHERE board_id = ? AND deleted = 0 ORDER BY created_at, id", [boardId])
            .map(Connection.init(row:))
    }

    /// Live connections touching an item (either end).
    public func connections(of itemId: String) throws -> [Connection] {
        try db.query("SELECT \(connectionColumns) FROM connections WHERE (from_id = ? OR to_id = ?) AND deleted = 0 ORDER BY created_at, id", [itemId, itemId])
            .map(Connection.init(row:))
    }

    // MARK: Snapshot

    /// Full read of a board (board, path, live items, live connections) in one read transaction.
    public func snapshot(of boardId: String) throws -> BoardSnapshot {
        try read {
            let b = try requireBoard(boardId)
            return BoardSnapshot(board: b, path: try path(of: boardId), items: try items(in: boardId),
                                 connections: try connections(in: boardId))
        }
    }

    // MARK: Titles

    /// Human title of a card: note first line, link/video title, column title, image title or file
    /// name, board/ref target title (`Board › Card` for item refs). Fallbacks are user-visible, so they
    /// are Spanish like the rest of the UI: "Nota sin título", "Imagen", "Enlace", "Video", "Columna",
    /// "Tablero", "Referencia".
    public func displayTitle(of item: Item) throws -> String {
        switch item.kind {
        case .board:
            if let id = item.content.linkedBoardId, let b = try board(id, includeDeleted: true) { return b.title }
            return item.content.title ?? "Tablero"
        case .ref:
            guard let id = item.content.linkedBoardId, let b = try board(id, includeDeleted: true) else {
                return item.content.title ?? "Referencia"
            }
            if let tid = item.content.linkedItemId, let t = try self.item(tid, includeDeleted: true), t.id != item.id {
                return "\(b.title) › \(try displayTitle(of: t))"
            }
            return b.title
        case .image:
            if let t = item.content.title, !t.isEmpty { return t }
            if let a = item.content.assetId, let asset = try asset(a), let n = asset.originalName { return n }
            return "Imagen"
        case .note:
            return item.intrinsicTitle ?? "Nota sin título"
        case .link, .video:
            return item.intrinsicTitle ?? (item.kind == .video ? "Video" : "Enlace")
        case .column:
            return item.intrinsicTitle ?? "Columna"
        }
    }

    /// True for a `ref` card whose target board (or target card) was deleted or no longer exists.
    public func refTargetDeleted(_ item: Item) throws -> Bool {
        guard item.kind == .ref, let boardId = item.content.linkedBoardId else { return false }
        if try board(boardId) == nil { return true }
        if let tid = item.content.linkedItemId, try self.item(tid) == nil { return true }
        return false
    }

    /// Title of the item a `ref` card or wiki link targets, or the board title.
    func targetTitle(boardId: String, itemId: String?) throws -> String {
        if let itemId, let i = try item(itemId, includeDeleted: true) { return try displayTitle(of: i) }
        return try board(boardId, includeDeleted: true)?.title ?? boardId
    }

    // MARK: Links index

    /// Outgoing rows of the links index from a board's items (and child edges from the board).
    public func outgoingLinks(fromBoard boardId: String) throws -> [Link] {
        try db.query("SELECT * FROM links WHERE source_board_id = ?", [boardId]).map(Link.init(row:))
    }

    /// Rows of the links index pointing at a board (any item in it when `includeItems`) or an item.
    public func incomingLinks(toBoard boardId: String, includeItems: Bool = false) throws -> [Link] {
        let sql = "SELECT * FROM links WHERE target_board_id = ?" + (includeItems ? "" : " AND target_item_id IS NULL")
        return try db.query(sql, [boardId]).map(Link.init(row:))
    }

    public func incomingLinks(toItem itemId: String) throws -> [Link] {
        try db.query("SELECT * FROM links WHERE target_item_id = ?", [itemId]).map(Link.init(row:))
    }

    /// Outgoing links of a single item.
    public func outgoingLinks(fromItem itemId: String) throws -> [Link] {
        try db.query("SELECT * FROM links WHERE source_item_id = ?", [itemId]).map(Link.init(row:))
    }
}

extension Link {
    init(row: SQLRow) {
        self.init(sourceBoardId: row.string("source_board_id") ?? "", sourceItemId: row.string("source_item_id"),
                  targetBoardId: row.string("target_board_id") ?? "", targetItemId: row.string("target_item_id"),
                  kind: LinkKind(rawValue: row.string("kind") ?? "") ?? .ref)
    }
}
