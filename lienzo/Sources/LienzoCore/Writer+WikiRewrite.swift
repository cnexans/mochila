import Foundation

/// Keeps `[[wiki links]]` working when the board or card they point at is renamed or moved.
///
/// `[[Roadmap]]`, `[[/Producto/Roadmap#Hitos]]` and `[[Roadmap|alias]]` name their target by title or
/// path, so renaming the board (or retitling the card) would leave them unresolved while ref cards, which
/// store ids, keep working. Renames therefore rewrite the board / card part of every link that resolved to
/// the renamed target before the rename and no longer does after it, in the same write (so the rewrite is
/// part of the rename's batch and one undo restores both). The alias is kept. Moves work the same way:
/// reparenting a board (`moveBoard`) changes the paths of the board and its descendants, and moving a card
/// to another board (`moveItems(.board)`) changes the board part of `[[Board#Card]]`.
///
/// The new text is the first form that resolves back to the same target from the note's board: the original
/// text, then the new title (or the new path when the link used a path), then the id (with the new title as
/// alias when the link had none, so the note still reads well). Links whose parts
/// still resolve (ids, prefixes, untouched titles) are left alone.
extension Writer {
    /// A wiki link of a note that resolved to one of the targets of a rename.
    struct HeldWikiLink {
        var link: WikiLink
        var boardId: String
        var itemId: String?
    }

    /// The notes (with the boards they currently link to) whose wiki links resolve to one of the targets.
    struct HeldWikiNote {
        var note: Item
        var preferredBoardIds: Set<String>
        var links: [HeldWikiLink]
    }

    /// Runs `body` (a rename / retitle) and then rewrites the `[[…]]` links that resolved to `boardIds` or
    /// `itemIds` before it and no longer resolve to the same target after it.
    func keepingWikiLinks<T>(toBoards boardIds: Set<String>, items itemIds: Set<String>, _ body: () throws -> T) throws -> T {
        let held = try wikiLinksResolving(toBoards: boardIds, items: itemIds)
        let result = try body()
        for entry in held { try rewriteWikiLinks(entry) }
        return result
    }

    /// Live notes with wiki links resolving to one of the boards or cards (links index + re-resolution).
    func wikiLinksResolving(toBoards boardIds: Set<String>, items itemIds: Set<String>) throws -> [HeldWikiNote] {
        guard !boardIds.isEmpty || !itemIds.isEmpty else { return [] }
        let boardList = boardIds.sorted(), itemList = itemIds.sorted()
        let boardMarks = Array(repeating: "?", count: boardList.count).joined(separator: ", ")
        let itemMarks = Array(repeating: "?", count: itemList.count).joined(separator: ", ")
        var conditions: [String] = []
        if !boardList.isEmpty { conditions.append("target_board_id IN (\(boardMarks))") }
        if !itemList.isEmpty { conditions.append("target_item_id IN (\(itemMarks))") }
        let rows = try db.query("""
            SELECT DISTINCT source_item_id FROM links WHERE kind = 'wiki' AND source_item_id IS NOT NULL
              AND (\(conditions.joined(separator: " OR "))) ORDER BY source_item_id
            """, (boardList + itemList).map { $0 as SQLBindable })
        var result: [HeldWikiNote] = []
        for noteId in rows.compactMap({ $0.string("source_item_id") }) {
            guard let note = try store.item(noteId), note.kind == .note, let text = note.content.text else { continue }
            let preferred = try store.currentWikiTargetBoards(of: note.id)
            var links: [HeldWikiLink] = []
            for w in MarkdownText.wikiLinks(in: text) {
                guard case .resolved(let b, let i) = try store.resolveWikiLink(board: w.board, card: w.card, fromBoardId: note.boardId,
                                                                              preferredBoardIds: preferred) else { continue }
                if boardIds.contains(b) || (i.map(itemIds.contains) ?? false) {
                    links.append(HeldWikiLink(link: w, boardId: b, itemId: i))
                }
            }
            if !links.isEmpty { result.append(HeldWikiNote(note: note, preferredBoardIds: preferred, links: links)) }
        }
        return result
    }

    /// Rewrites the held links of one note that stopped resolving to their target.
    private func rewriteWikiLinks(_ entry: HeldWikiNote) throws {
        // The note itself may have been edited or deleted by the same operation: leave it alone then.
        guard let current = try store.item(entry.note.id), let text = current.content.text,
              text == entry.note.content.text else { return }
        var output = ""
        var cursor = text.startIndex
        var changed = false
        for held in entry.links {
            output += text[cursor..<held.link.range.lowerBound]
            cursor = held.link.range.upperBound
            let original = String(text[held.link.range])
            guard let target = try targetAfter(held) else { output += original; continue }
            let still = try store.resolveWikiLink(board: held.link.board, card: held.link.card, fromBoardId: current.boardId,
                                                  preferredBoardIds: entry.preferredBoardIds)
            if still == target {
                output += original
            } else if let replacement = try replacementLink(for: held, target: target, from: current.boardId,
                                                            preferred: entry.preferredBoardIds) {
                output += replacement
                changed = changed || replacement != original
            } else {
                output += original
            }
        }
        output += text[cursor...]
        guard changed else { return }
        var n = current
        n.content.text = output
        // Bookkeeping on behalf of the rename: notes on other boards follow even when they are read-only.
        try maintenance { _ = try commit(item: n, before: current) }
    }

    /// Where a held link must point after the operation: the same board, or the same card on the board it
    /// is on now (a card moved to another board takes its links with it). Nil when the target is gone.
    private func targetAfter(_ held: HeldWikiLink) throws -> WikiLinkResolution? {
        if let itemId = held.itemId {
            guard let card = try store.item(itemId) else { return nil }
            return .resolved(boardId: card.boardId, itemId: card.id)
        }
        guard try store.board(held.boardId) != nil else { return nil }
        return .resolved(boardId: held.boardId, itemId: nil)
    }

    /// `[[board#card|alias]]` text that resolves to `target` from a note on `boardId`, or nil.
    private func replacementLink(for held: HeldWikiLink, target: WikiLinkResolution, from boardId: String,
                                 preferred: Set<String>) throws -> String? {
        guard case .resolved(let targetBoardId, _) = target, let board = try store.board(targetBoardId) else { return nil }
        var boardForms = [held.link.board]
        boardForms.append(held.link.board.hasPrefix("/") ? try store.path(of: board.id) : board.title)
        boardForms.append(board.id)
        var cardForms: [String?] = [held.link.card]
        var cardTitle: String?
        var cardId: String?
        if let itemId = held.itemId {
            guard let card = try store.item(itemId) else { return nil }
            cardTitle = try store.displayTitle(of: card)
            cardId = card.id
            cardForms = [held.link.card, cardTitle, card.id]
        }
        var seen: Set<String> = []
        for b in boardForms {
            for c in cardForms {
                // An id reads badly in the note: without an alias of its own, the link shows the new title(s).
                var aliases: [String?] = [held.link.alias]
                if held.link.alias == nil, b == board.id || (c != nil && c == cardId) {
                    aliases = [board.title + (cardTitle.map { "#" + $0 } ?? ""), nil]
                }
                for alias in aliases {
                    let text = Self.wikiLinkText(board: b, card: c, alias: alias)
                    guard seen.insert(text).inserted else { continue }
                    // The text must parse back into the same parts (titles may contain `#`, `|` or `]]`).
                    let parsed = MarkdownText.wikiLinks(in: text)
                    guard parsed.count == 1, parsed[0].board == b, parsed[0].card == c, parsed[0].alias == alias else { continue }
                    let resolution = try store.resolveWikiLink(board: b, card: c, fromBoardId: boardId, preferredBoardIds: preferred)
                    if resolution == target { return text }
                }
            }
        }
        return nil
    }

    static func wikiLinkText(board: String, card: String?, alias: String?) -> String {
        "[[" + board + (card.map { "#" + $0 } ?? "") + (alias.map { "|" + $0 } ?? "") + "]]"
    }
}
