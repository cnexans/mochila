import Foundation

/// Why a `[[wiki link]]` of a note does not resolve (reported by `cat` / `show`).
public enum WikiLinkProblem: String, Codable, Hashable, Sendable {
    /// No live board (or card on the target board) matches.
    case unresolved
    /// Several boards (or cards) match and none is nearer to the note than the others.
    case ambiguous
}

/// A `[[wiki link]]` of a note that is not indexed because it does not resolve to exactly one target.
public struct WikiLinkIssue: Codable, Hashable, Sendable {
    /// Source text of the link, e.g. `[[Roadmap#Riesgos]]`.
    public var text: String
    /// Board part of the link.
    public var board: String
    /// Card part of the link (after `#`).
    public var card: String?
    public var problem: WikiLinkProblem
    /// Matching boards/cards when ambiguous (with paths), so the link can be rewritten with a path or id.
    public var candidates: [Candidate]?

    public init(text: String, board: String, card: String?, problem: WikiLinkProblem, candidates: [Candidate]? = nil) {
        self.text = text; self.board = board; self.card = card; self.problem = problem; self.candidates = candidates
    }
}

/// Outcome of resolving one wiki link.
public enum WikiLinkResolution: Hashable, Sendable {
    case resolved(boardId: String, itemId: String?)
    case unresolved
    case ambiguous([Candidate])
}

extension LienzoStore {
    /// Resolves the board part of a `[[wiki link]]` written in a note on `fromBoardId`.
    ///
    /// Any board reference form works (title, path, id, deep link). When several boards match (same
    /// title, e.g. after importing a `.lienzo`), the one nearest to the note's board wins:
    /// the board itself, then a child, then a sibling (root boards are siblings of each other), then the
    /// nearest ancestor. A tie (or no near candidate) is broken by `preferredBoardIds` (the board the
    /// note already links to, so an existing link keeps resolving when another board with the same title
    /// appears far away); otherwise the link is ambiguous.
    public func resolveWikiBoard(_ ref: String, fromBoardId: String?,
                                 preferredBoardIds: Set<String> = []) throws -> (board: Board?, candidates: [Candidate]?) {
        do {
            switch try resolve(ref) {
            case .board(let b): return (b, nil)
            default: return (nil, nil)
            }
        } catch let e as LienzoError where e.code == .notFound || e.code == .invalid {
            return (nil, nil)
        } catch let e as LienzoError where e.code == .ambiguous {
            let candidates = e.candidates ?? []
            var boards: [Board] = []
            for c in candidates where c.entity == "board" {
                if let b = try board(c.id) { boards.append(b) }
            }
            if let best = try nearestBoard(boards, to: fromBoardId, preferred: preferredBoardIds) { return (best, nil) }
            return (nil, candidates)
        }
    }

    /// Resolves a whole wiki link (`board` + optional `card`) from a note on `fromBoardId`.
    public func resolveWikiLink(board boardRef: String, card: String?, fromBoardId: String?,
                                preferredBoardIds: Set<String> = []) throws -> WikiLinkResolution {
        let (board, candidates) = try resolveWikiBoard(boardRef, fromBoardId: fromBoardId, preferredBoardIds: preferredBoardIds)
        guard let board else { return candidates.map { .ambiguous($0) } ?? .unresolved }
        guard let card else { return .resolved(boardId: board.id, itemId: nil) }
        do {
            return .resolved(boardId: board.id, itemId: try findCard(card, in: board.id).id)
        } catch let e as LienzoError where e.code == .notFound {
            return .unresolved
        } catch let e as LienzoError where e.code == .ambiguous {
            return .ambiguous(e.candidates ?? [])
        }
    }

    /// Resolves a wiki target string as rendered in the app (`Board` or `Board#Card`, split at the first
    /// `#` like `MarkdownText.wikiLinks`) clicked in a note on `fromBoardId`.
    public func resolveWikiTarget(_ target: String, fromBoardId: String?) throws -> WikiLinkResolution {
        var boardPart = target, cardPart: String?
        if let hash = target.firstIndex(of: "#") {
            boardPart = String(target[..<hash])
            cardPart = String(target[target.index(after: hash)...]).trimmingCharacters(in: .whitespaces)
            if cardPart?.isEmpty == true { cardPart = nil }
        }
        boardPart = boardPart.trimmingCharacters(in: .whitespaces)
        guard !boardPart.isEmpty else { return .unresolved }
        return try resolveWikiLink(board: boardPart, card: cardPart, fromBoardId: fromBoardId)
    }

    /// Wiki links of a note that do not resolve to exactly one target (`cat` / `show` report them).
    /// Uses the same rules as the links index, including the note's current targets as tie-breakers.
    public func wikiLinkIssues(of note: Item) throws -> [WikiLinkIssue] {
        guard note.kind == .note, let text = note.content.text, text.contains("[[") else { return [] }
        let preferred = try currentWikiTargetBoards(of: note.id)
        var issues: [WikiLinkIssue] = []
        for w in MarkdownText.wikiLinks(in: text) {
            let raw = String(text[w.range])
            switch try resolveWikiLink(board: w.board, card: w.card, fromBoardId: note.boardId, preferredBoardIds: preferred) {
            case .resolved: continue
            case .unresolved:
                issues.append(WikiLinkIssue(text: raw, board: w.board, card: w.card, problem: .unresolved))
            case .ambiguous(let c):
                issues.append(WikiLinkIssue(text: raw, board: w.board, card: w.card, problem: .ambiguous, candidates: c))
            }
        }
        return issues
    }

    /// Wiki link issues of every live note on a board, keyed by note id (notes without issues omitted).
    public func wikiLinkIssues(inBoard boardId: String) throws -> [String: [WikiLinkIssue]] {
        try read {
            var result: [String: [WikiLinkIssue]] = [:]
            for item in try items(in: boardId) where item.kind == .note {
                let issues = try wikiLinkIssues(of: item)
                if !issues.isEmpty { result[item.id] = issues }
            }
            return result
        }
    }

    /// Boards the note's indexed wiki links currently point at.
    func currentWikiTargetBoards(of noteId: String) throws -> Set<String> {
        Set(try db.query("SELECT target_board_id FROM links WHERE kind = 'wiki' AND source_item_id = ?", [noteId])
            .compactMap { $0.string("target_board_id") })
    }

    /// The candidate nearest to `fromBoardId` (see `resolveWikiBoard`), or nil when there is no single
    /// nearest one.
    private func nearestBoard(_ boards: [Board], to fromBoardId: String?, preferred: Set<String>) throws -> Board? {
        guard !boards.isEmpty else { return nil }
        var ranked: [(board: Board, rank: Int)] = []
        if let fromBoardId, let from = try board(fromBoardId) {
            let ancestors = try self.ancestors(of: from.id).reversed().map(\.id)   // parent first
            let liveIds = Set(try self.boards().map(\.id))
            func effectiveParent(_ b: Board) -> String? { b.parentId.flatMap { liveIds.contains($0) ? $0 : nil } }
            for b in boards {
                let rank: Int?
                if b.id == from.id { rank = 0 }
                else if effectiveParent(b) == from.id { rank = 1 }
                else if effectiveParent(b) == effectiveParent(from) { rank = 2 }
                else if let k = ancestors.firstIndex(of: b.id) { rank = 3 + k }
                else { rank = nil }
                if let rank { ranked.append((b, rank)) }
            }
        }
        if let best = ranked.map(\.rank).min() {
            let tied = ranked.filter { $0.rank == best }.map(\.board)
            if tied.count == 1 { return tied[0] }
            let preferredTied = tied.filter { preferred.contains($0.id) }
            return preferredTied.count == 1 ? preferredTied[0] : nil
        }
        let preferredAny = boards.filter { preferred.contains($0.id) }
        return preferredAny.count == 1 ? preferredAny[0] : nil
    }
}
