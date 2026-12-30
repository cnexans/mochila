import Foundation

/// Result of `Writer.createBoard`.
public struct BoardCreation: Codable, Hashable, Sendable {
    public var board: Board
    /// The `board` card created in the parent (nil for root boards).
    public var card: Item?
}

extension Writer {
    static func validateTitle(_ raw: String) throws -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { throw LienzoError(.invalid, "board title cannot be empty") }
        guard !t.contains("/") else {
            throw LienzoError(.invalid, "board titles cannot contain '/' (it separates path components)")
        }
        guard !MarkdownText.containsLineBreak(t) else { throw LienzoError(.invalid, "board titles must be a single line") }
        return t
    }

    /// Makes an arbitrary string usable as a board title (imports).
    static func sanitizeTitle(_ raw: String) -> String {
        let t = MarkdownText.normalizeLineEndings(raw).replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? "Sin título" : t
    }

    /// Creates a board. With a parent, also creates its `board` card in the parent at `placement`. With `folderId`
    /// (only without a parent: `invalid` otherwise) the new top-level board goes in that live folder.
    @discardableResult
    public func createBoard(title: String, parentId: String? = nil, folderId: String? = nil, placement: Placement = .auto,
                            permission: BoardPermission = .free, cardColor: ItemColor? = nil) throws -> BoardCreation {
        let t = try Self.validateTitle(title)
        var card: Item?
        if let parentId { _ = try store.requireBoard(parentId); try checkWritable(parentId) }
        if let folderId {
            guard parentId == nil else {
                throw LienzoError(.invalid, "a board inside another board cannot be in a folder", hint: "give a parent board or a folder, not both")
            }
            _ = try store.requireFolder(folderId)
        }
        let board = try commit(board: Board(title: t, parentId: parentId, permission: permission, folderId: folderId,
                                            updatedBy: actor), before: nil)
        if let parentId {
            card = try addBoardCard(for: board.id, in: parentId, placement: placement, color: cardColor)
        }
        return BoardCreation(board: board, card: card)
    }

    func addBoardCard(for boardId: String, in parentId: String, placement: Placement, color: ItemColor?) throws -> Item {
        var item = Item(boardId: parentId, kind: .board, z: try nextZ(in: parentId), color: color,
                        content: ItemContent(linkedBoardId: boardId), updatedBy: actor)
        let pos = try position(w: item.w, h: item.estimatedHeight, in: parentId, placement: placement, excluding: [])
        item.x = pos.x; item.y = pos.y
        return try commit(item: item, before: nil)
    }

    /// Renames a board. `[[wiki links]]` that named it (or a descendant, by path, or its board / ref
    /// cards, by title) are rewritten in the same batch so they keep resolving (see `keepingWikiLinks`).
    @discardableResult
    public func renameBoard(_ id: String, title: String) throws -> Board {
        let before = try store.requireBoard(id)
        var b = before
        b.title = try Self.validateTitle(title)
        guard b.title != before.title else { return try commit(board: b, before: before) }
        let boards = Set([id] + (try store.descendantIds(of: id)))
        let cards = Set(try cardsLinking(boardId: id).map(\.id))
        return try keepingWikiLinks(toBoards: boards, items: cards) { try commit(board: b, before: before) }
    }

    /// Changes a board permission. Agents may only make a board stricter (free → confirm → readonly):
    /// relaxing it (e.g. `confirm` → `free`, which would let later agent batches skip the user's
    /// confirmation) throws `readonly` (`checkPermissionChange`, which every board write runs, so undo
    /// and discard cannot relax it either). Users can set any permission.
    @discardableResult
    public func setPermission(_ id: String, _ permission: BoardPermission) throws -> Board {
        let before = try store.requireBoard(id)
        var b = before
        b.permission = permission
        try checkPermissionChange(from: before, to: b)
        return try commit(board: b, before: before)
    }

    /// Soft-deletes a board, all its descendants, all their items and connections, and the board
    /// cards pointing at the deleted boards from their parents. `ref` cards elsewhere are kept.
    @discardableResult
    public func deleteBoard(_ id: String) throws -> DeleteResult {
        let root = try store.requireBoard(id)
        var result = DeleteResult()
        let ids = [root.id] + (try store.descendantIds(of: root.id))
        // Deepest first so children are gone before their parents.
        for boardId in ids.reversed() {
            guard let board = try store.board(boardId) else { continue }
            for c in try store.connections(in: boardId) {
                try deleteConnection(c)
                result.connections.append(c.id)
            }
            for item in try store.items(in: boardId) {
                var n = item; n.deleted = true
                try commit(item: n, before: item)
                result.items.append(item.id)
            }
            var b = board; b.deleted = true
            try commit(board: b, before: board)
            result.boards.append(board.id)
        }
        if let parent = root.parentId {
            for card in try cardsLinking(boardId: root.id) where card.kind == .board && card.boardId == parent {
                result.merge(try deleteItem(card, withBoard: false))
            }
        }
        return result
    }

    /// Reparents a board (nil = top level: a board that already is keeps its folder; use `moveBoard(_:to:)` to choose
    /// the folder or the root). Throws `cycle` when `parentId` is the board or one of its
    /// descendants. The board card moves from the old parent to the new one (created if missing,
    /// deleted when moving to root). `[[wiki links]]` that stop resolving to the board, a descendant
    /// (paths change) or its board card (`[[Parent#Board]]`) are rewritten in the same batch
    /// (see `keepingWikiLinks`).
    @discardableResult
    public func moveBoard(_ id: String, toParent parentId: String?, placement: Placement = .auto) throws -> Board {
        let held = try wikiTargets(ofBoardMove: id)
        return try keepingWikiLinks(toBoards: held.boards, items: held.items) {
            try reparentBoard(id, toParent: parentId, placement: placement)
        }
    }

    /// What a move of `boardId` can break: links to the board or its descendants and to its board cards.
    func wikiTargets(ofBoardMove boardId: String) throws -> (boards: Set<String>, items: Set<String>) {
        guard try store.board(boardId) != nil else { return ([], []) }
        let boards = Set([boardId] + (try store.descendantIds(of: boardId)))
        let items = Set(try cardsLinking(boardId: boardId).filter { $0.kind == .board }.map(\.id))
        return (boards, items)
    }

    /// `moveBoard` without the wiki link rewrite (the caller holds the links). Without a parent the board goes to the
    /// top level: in `folderId` when given (`.some(nil)` = the root, outside any folder); when omitted, a board that is
    /// already top-level keeps its folder and one leaving a board goes to the root.
    @discardableResult
    func reparentBoard(_ id: String, toParent parentId: String?, folderId: String?? = .none, placement: Placement = .auto) throws -> Board {
        let before = try store.requireBoard(id)
        if let parentId {
            _ = try store.requireBoard(parentId)
            let descendants = try store.descendantIds(of: id)
            if parentId == id || descendants.contains(parentId) {
                let path = try store.path(of: parentId)
                throw LienzoError(.cycle, "cannot move '\(before.title)' into \(path): it would become its own ancestor",
                                  hint: "choose a parent outside the board's subtree")
            }
        }
        let folder: String? = parentId != nil ? nil : (folderId ?? (before.parentId == nil ? before.folderId : nil))
        if before.parentId == parentId {
            guard parentId == nil, before.folderId != folder else { return before }
            var b = before
            b.folderId = folder
            return try commit(board: b, before: before)
        }
        var b = before
        b.parentId = parentId
        b.folderId = folder
        let moved = try commit(board: b, before: before)
        let oldCards = try cardsLinking(boardId: id).filter { $0.kind == .board }
        if let parentId {
            if let card = oldCards.first {
                var n = card
                n.boardId = parentId
                n.parentItemId = nil
                n.z = try nextZ(in: parentId)
                for c in try store.connections(of: card.id) { try deleteConnection(c) }
                let pos = try position(w: n.w, h: n.estimatedHeight, in: parentId, placement: placement, excluding: [card.id])
                n.x = pos.x; n.y = pos.y
                try commit(item: n, before: card)
                try untrashed { for extra in oldCards.dropFirst() { _ = try deleteItem(extra, withBoard: false) } }
            } else {
                _ = try addBoardCard(for: id, in: parentId, placement: placement, color: nil)
            }
        } else {
            // The board card leaves with the move: not a deletion to restore from the trash.
            try untrashed { for card in oldCards { _ = try deleteItem(card, withBoard: false) } }
        }
        try reindexChildLink(boardId: id)
        return moved
    }
}

extension Writer {
    /// Runs deletions that are bookkeeping of another change (see `untrashedDepth`).
    func untrashed<T>(_ body: () throws -> T) rethrows -> T {
        untrashedDepth += 1
        defer { untrashedDepth -= 1 }
        return try body()
    }
}
