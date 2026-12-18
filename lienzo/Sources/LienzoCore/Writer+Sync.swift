import Foundation

/// One board document as sync received it, already translated to local IDs by `LienzoSync`: the board row and the
/// complete live set of its cards and connections. Cards inside a column carry no meaningful x/y (the column lays
/// them out again).
public struct SyncedBoard: Equatable, Sendable {
    public var board: Board
    public var items: [Item]
    public var connections: [Connection]
    /// Boards (local IDs) the sending peer may reach through this apply: a board card adopts a detached root board only
    /// when it is in this set, and a card or connection that lives on another board here moves onto this board only
    /// from a board in it. nil: unrestricted. Out-of-scope boards are never pulled into a shared scope (where this
    /// device would then export them to the peer) and their records are never moved or overwritten.
    public var reachable: Set<String>?

    public init(board: Board, items: [Item], connections: [Connection], reachable: Set<String>? = nil) {
        self.board = board
        self.items = items
        self.connections = connections
        self.reachable = reachable
    }

    /// True when a record that lives on `board` here may be moved onto `target` by this apply.
    func reaches(_ board: String, from target: String) -> Bool {
        board == target || reachable?.contains(board) ?? true
    }
}

extension Writer {
    /// Sync apply (internal API for `LienzoSync`): makes `synced.board` hold exactly `synced.items` and
    /// `synced.connections`, preserving every ID and never converting kinds (unlike `importArchive`), in this write's
    /// batch. Permission checks are skipped as for `maintenance`: the content was approved on the device that made it.
    /// Coordinates and sizes go through the import sanitizers. Throws `invalid` on a structural violation (a card or
    /// connection of another board, a column parent that is not a column of the board, nested columns, a connection
    /// endpoint that is not a card of the board, a board card owning its own board); the caller's write then rolls back,
    /// so nothing is published. Afterwards columns are laid out and child links rebuilt.
    public func applySynced(_ synced: SyncedBoard) throws {
        try maintenance { try applySyncedBoard(synced) }
    }

    private func applySyncedBoard(_ synced: SyncedBoard) throws {
        let boardId = synced.board.id
        func invalid(_ what: String) -> LienzoError { LienzoError(.invalid, "synced board: \(what)") }
        var byId: [String: Item] = [:]
        for i in synced.items {
            guard i.boardId == boardId else { throw invalid("card of another board") }
            guard byId.updateValue(i, forKey: i.id) == nil else { throw invalid("repeated card id") }
        }
        for i in synced.items {
            if let p = i.parentItemId {
                guard p != i.id, let column = byId[p], column.kind == .column, i.kind != .column, column.parentItemId == nil else {
                    throw invalid("column parent")
                }
            }
            if i.kind == .board || i.kind == .ref {
                guard let target = i.content.linkedBoardId else { throw invalid("card without target") }
                if i.kind == .board, target == boardId { throw invalid("board card owning its own board") }
            }
        }
        var connectionIds: Set<String> = []
        for c in synced.connections {
            guard c.boardId == boardId, connectionIds.insert(c.id).inserted else { throw invalid("connection") }
            guard c.fromId != c.toId, byId[c.fromId] != nil, byId[c.toId] != nil else { throw invalid("connection endpoint") }
        }

        // Board row: local fields (permission) stay; a parent that is missing here or would make a cycle detaches the
        // board to the root. A null parent is also what a peer that cannot see the parent sends (a child-only grant
        // redacts it), so it keeps the local placement while that parent is live and still holds an ownership card for
        // the board; a removed card releases the child when the parent's own revision arrives.
        let beforeBoard = try store.board(boardId, includeDeleted: true)
        var board = beforeBoard ?? synced.board
        board.title = Self.sanitizeTitle(synced.board.title)
        board.createdAt = synced.board.createdAt
        board.deleted = false
        board.parentId = nil
        let descendants = try store.descendantIds(of: boardId)
        if let p = synced.board.parentId {
            if p != boardId, try store.board(p) != nil, !descendants.contains(p) { board.parentId = p }
        } else if let local = beforeBoard?.parentId, local != boardId, try store.board(local) != nil, !descendants.contains(local),
                  try store.items(in: local).contains(where: { $0.kind == .board && $0.content.linkedBoardId == boardId }) {
            board.parentId = local
        }
        try commit(board: board, before: beforeBoard)

        // Removals first (connections, then cards), so a card moving between columns never sees a stale structure.
        for c in try store.connections(in: boardId) where !connectionIds.contains(c.id) {
            var n = c; n.deleted = true
            try commit(connection: n, before: c)
        }
        var unowned: Set<String> = []
        for i in try store.items(in: boardId) where byId[i.id] == nil {
            if i.kind == .board, let t = i.content.linkedBoardId { unowned.insert(t) }
            for c in try store.connections(of: i.id) { var n = c; n.deleted = true; try commit(connection: n, before: c) }
            var n = i; n.deleted = true
            try commit(item: n, before: i)
        }

        // Cards: columns first so membership targets exist.
        let maxZ = Int(Geometry.maxIntegerField)
        for i in synced.items.sorted(by: { ($0.kind == .column ? 0 : 1, $0.id) < ($1.kind == .column ? 0 : 1, $1.id) }) {
            let before = try store.item(i.id, includeDeleted: true)
            if let before, !before.deleted, !synced.reaches(before.boardId, from: boardId) { throw invalid("card of a board outside the scope") }
            var n = i
            n.x = Self.clampCoordinate(i.x); n.y = Self.clampCoordinate(i.y)
            n.z = min(max(i.z, -maxZ), maxZ)
            n.w = i.w.isFinite && i.w > 0 ? min(i.w, Geometry.maxSize) : i.kind.defaultWidth
            if let h = i.h { n.h = h.isFinite && h > 0 ? min(h, Geometry.maxSize) : nil }
            n.deleted = false
            if let before {
                n.version = before.version; n.updatedAt = before.updatedAt; n.updatedBy = before.updatedBy
                // A card in a column keeps its derived position until the column lays it out.
                if n.parentItemId != nil { n.x = before.x; n.y = before.y }
            }
            try commit(item: n, before: before)
        }

        for c in synced.connections.sorted(by: { $0.id < $1.id }) {
            let before = try db.queryOne("SELECT \(connectionColumns) FROM connections WHERE id = ?", [c.id]).map(Connection.init(row:))
            if let before, !before.deleted, !synced.reaches(before.boardId, from: boardId) {
                throw invalid("connection of a board outside the scope")
            }
            var n = c
            n.deleted = false
            if let before { n.version = before.version; n.updatedAt = before.updatedAt; n.updatedBy = before.updatedBy }
            try commit(connection: n, before: before)
        }

        for column in synced.items where column.kind == .column { try layoutColumn(column.id) }
        // A board card owns its target: an orphaned target (its parent had not arrived) is adopted here, but only a
        // board the peer can reach (`reachable`): a card naming any other root board here stays a card.
        for card in synced.items where card.kind == .board {
            guard let target = card.content.linkedBoardId, let child = try store.board(target) else { continue }
            if child.parentId == nil, synced.reachable?.contains(target) ?? true, !(try store.descendantIds(of: target)).contains(boardId) {
                var n = child; n.parentId = boardId
                try commit(board: n, before: child)
            }
            try reindexChildLink(boardId: target)
        }
        // A removed ownership card releases its child (RFC «Lienzo moves across grants»: a child moved out of the
        // shared subtree is detached to the root, never left with a parent that has no card for it). A child that
        // already moved under another board here, or that this board still owns through another card, stays.
        let owned = Set(synced.items.filter { $0.kind == .board }.compactMap(\.content.linkedBoardId))
        for t in unowned.subtracting(owned).sorted() {
            guard let child = try store.board(t), child.parentId == boardId else { continue }
            var n = child; n.parentId = nil
            try commit(board: n, before: child)
            try reindexChildLink(boardId: t)
        }
        try reindexChildLink(boardId: boardId)
    }
}
