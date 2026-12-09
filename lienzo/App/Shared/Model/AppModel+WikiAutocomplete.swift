import Foundation
import LienzoCore

/// Lets the model edit the live note text view (undoable insertion), when one exists.
@MainActor
protocol NoteEditorBridge: AnyObject {
    /// Replaces `range` (UTF-16) of the editor text with `string` and puts the caret after it.
    func replaceCharacters(in range: NSRange, with string: String)
}

/// `[[` typed in the note editor: the query after it and where it is.
struct WikiQuery: Equatable {
    var query: String
    /// UTF-16 range of `[[query`.
    var range: NSRange
    /// Caret rectangle in the editor's coordinates.
    var caretRect: CGRect
}

/// Keys forwarded by the note editor while suggestions are visible.
enum WikiEditorCommand {
    case up, down, accept, cancel
}

/// One row of the `[[` popover.
enum WikiSuggestion: Equatable, Identifiable {
    case board(BoardListEntry)
    /// "Crear sub-tablero «title»" under the current board.
    case create(String)

    var id: String {
        switch self {
        case .board(let entry): return "board.\(entry.board.id)"
        case .create(let title): return "create.\(title)"
        }
    }
}

/// Pure helpers of the `[[` autocomplete (tested without UI).
enum WikiAutocomplete {
    /// Longest query that still shows suggestions.
    static let maxQueryLength = 80
    static let maxSuggestions = 8

    /// The `[[query` being typed before `caret` (UTF-16 offset), or nil when the caret is not inside
    /// an unfinished wiki link.
    static func query(in text: String, caret: Int) -> (query: String, range: NSRange)? {
        let ns = text as NSString
        guard caret >= 2, caret <= ns.length else { return nil }
        let open = ns.range(of: "[[", options: .backwards, range: NSRange(location: 0, length: caret))
        guard open.location != NSNotFound else { return nil }
        let start = open.location + 2
        let query = ns.substring(with: NSRange(location: start, length: caret - start))
        guard query.count <= maxQueryLength,
              !query.contains(where: { "[]\n|#".contains($0) }) else { return nil }
        return (query, NSRange(location: open.location, length: caret - open.location))
    }

    /// Boards matching `query` (case- and accent-insensitive): exact title, then title prefix,
    /// word prefix, substring of the title, substring of the path; ties by path. Empty query =
    /// boards in tree order.
    static func boards(matching query: String, in list: [BoardListEntry], limit: Int = maxSuggestions) -> [BoardListEntry] {
        let q = fold(query.trimmingCharacters(in: .whitespaces))
        guard !q.isEmpty else { return Array(list.prefix(limit)) }
        var scored: [(rank: Int, entry: BoardListEntry)] = []
        for entry in list {
            let title = fold(entry.board.title)
            let rank: Int
            if title == q { rank = 0 }
            else if title.hasPrefix(q) { rank = 1 }
            else if title.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "_" }).contains(where: { $0.hasPrefix(q) }) { rank = 2 }
            else if title.contains(q) { rank = 3 }
            else if fold(entry.path).contains(q) { rank = 4 }
            else { continue }
            scored.append((rank, entry))
        }
        scored.sort { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            if a.entry.path.count != b.entry.path.count { return a.entry.path.count < b.entry.path.count }
            return a.entry.path < b.entry.path
        }
        return scored.prefix(limit).map(\.entry)
    }

    /// Suggestions for `query`: matching boards, plus "Crear sub-tablero" when no board has exactly
    /// that title (and the title is valid).
    static func suggestions(for query: String, in list: [BoardListEntry]) -> [WikiSuggestion] {
        var result = boards(matching: query, in: list).map(WikiSuggestion.board)
        let title = query.trimmingCharacters(in: .whitespaces)
        if !title.isEmpty, !title.contains("/"),
           !list.contains(where: { fold($0.board.title) == fold(title) }) {
            result.append(.create(title))
        }
        return result
    }

    /// Text placed between `[[` and `]]` for a board: its title when unique, else its path.
    static func linkTarget(for board: Board, path: String, in list: [BoardListEntry]) -> String {
        let sameTitle = list.filter { fold($0.board.title) == fold(board.title) }
        return sameTitle.count <= 1 ? board.title : path
    }

    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "es"))
    }
}

/// `[[` autocomplete actions.
extension AppModel {
    /// Current suggestions (empty when the popover is hidden).
    var wikiSuggestions: [WikiSuggestion] {
        guard let state = canvas.wikiAutocomplete else { return [] }
        return WikiAutocomplete.suggestions(for: state.query, in: library.boardList)
    }

    /// Called by the note editor whenever the text or the caret changes.
    func updateWikiAutocomplete(_ query: WikiQuery?) {
        guard let editing = canvas.editing, editing.mode == .noteText, let query else {
            suppressedWikiLocation = nil
            if canvas.wikiAutocomplete != nil { canvas.wikiAutocomplete = nil }
            return
        }
        if suppressedWikiLocation == query.range.location { return }
        suppressedWikiLocation = nil
        var state = WikiAutocompleteState(itemId: editing.itemId, query: query.query, range: query.range, caretRect: query.caretRect)
        if let current = canvas.wikiAutocomplete, current.query == query.query, current.itemId == editing.itemId {
            state.selectedIndex = current.selectedIndex
        }
        if state != canvas.wikiAutocomplete { canvas.wikiAutocomplete = state }
    }

    /// Keys from the note editor. Returns true when the key was consumed.
    func handleWikiEditorCommand(_ command: WikiEditorCommand) -> Bool {
        guard canvas.wikiAutocomplete != nil else { return false }
        let count = wikiSuggestions.count
        let current = canvas.wikiAutocomplete?.selectedIndex ?? 0
        switch command {
        case .up:
            guard count > 0 else { return false }
            selectWikiSuggestion(at: (current - 1 + count) % count)
        case .down:
            guard count > 0 else { return false }
            selectWikiSuggestion(at: (current + 1) % count)
        case .accept:
            guard count > 0 else { return false }
            acceptWikiSuggestion(at: current)
        case .cancel:
            dismissWikiAutocomplete()
        }
        return true
    }

    func selectWikiSuggestion(at index: Int) {
        guard canvas.wikiAutocomplete != nil, canvas.wikiAutocomplete?.selectedIndex != index else { return }
        canvas.wikiAutocomplete?.selectedIndex = index
    }

    /// Hides the popover until the user starts another `[[`.
    func dismissWikiAutocomplete() {
        guard let state = canvas.wikiAutocomplete else { return }
        suppressedWikiLocation = state.range.location
        canvas.wikiAutocomplete = nil
    }

    /// Inserts `[[Board]]` for the chosen suggestion. "Crear sub-tablero" first creates the child
    /// board (its card goes next to the note) and links to it.
    func acceptWikiSuggestion(at index: Int) {
        let suggestions = wikiSuggestions
        guard let state = canvas.wikiAutocomplete, suggestions.indices.contains(index),
              let editing = canvas.editing, editing.itemId == state.itemId else { return }
        let target: String
        switch suggestions[index] {
        case .board(let entry):
            target = WikiAutocomplete.linkTarget(for: entry.board, path: entry.path, in: library.boardList)
        case .create(let title):
            guard let boardId = navigation.currentBoardId else { return }
            let anchor = document.item(state.itemId) != nil ? Placement.near(itemId: state.itemId, direction: .right) : .auto
            guard let result = perform("Nuevo sub-tablero", { w in
                try w.createBoard(title: title, parentId: boardId, placement: anchor)
            }) else { return }
            let board = result.value.board
            target = WikiAutocomplete.linkTarget(for: board, path: (try? store.path(of: board.id)) ?? "/\(board.title)",
                                                 in: library.boardList)
        }
        canvas.wikiAutocomplete = nil
        // Swallow a `]]` that is already right after the caret.
        var range = state.range
        let text = (canvas.editing?.text ?? editing.text) as NSString
        let end = range.location + range.length
        if end + 2 <= text.length, text.substring(with: NSRange(location: end, length: 2)) == "]]" { range.length += 2 }
        let replacement = "[[\(target)]]"
        if let bridge = noteEditorBridge {
            bridge.replaceCharacters(in: range, with: replacement)
        } else if range.location + range.length <= text.length {
            updateEditingText(text.replacingCharacters(in: range, with: replacement))
        }
    }
}
