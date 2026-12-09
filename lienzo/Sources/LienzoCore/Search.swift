import Foundation

/// A full-text search result.
public struct SearchHit: Codable, Hashable, Sendable {
    /// `board` (title match) or `item`.
    public var entity: EntityType
    public var id: String
    public var boardId: String
    public var boardPath: String
    public var kind: ItemKind?
    public var title: String
    /// Text around the match with `SearchHit.matchStart` / `SearchHit.matchEnd` (`⟦` `⟧`) around matched
    /// terms. These markers cannot be confused with `[[wiki]]` links or markdown brackets in the text.
    public var snippet: String?
    /// bm25 rank (lower is better).
    public var rank: Double

    /// Opening marker of a matched term in `snippet` (U+27E6 MATHEMATICAL LEFT WHITE SQUARE BRACKET).
    public static let matchStart = "\u{27E6}"
    /// Closing marker of a matched term in `snippet` (U+27E7 MATHEMATICAL RIGHT WHITE SQUARE BRACKET).
    public static let matchEnd = "\u{27E7}"
}

extension LienzoStore {
    /// Builds an FTS5 query: every whitespace/punctuation-separated term must match as a prefix
    /// (accent- and case-insensitive).
    static func ftsQuery(_ text: String) -> String? {
        let terms = text.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        guard !terms.isEmpty else { return nil }
        return terms.map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"*" }.joined(separator: " ")
    }

    /// Full-text search over card text (note text, titles, URLs, summaries, site names, image names)
    /// and board titles. Filters: `boardId` (cards on that board and its direct child boards), `kind`
    /// (card kind; `board` also matches board titles). Results sorted by relevance.
    public func search(_ text: String, boardId: String? = nil, kind: ItemKind? = nil, limit: Int = 50) throws -> [SearchHit] {
        guard let q = Self.ftsQuery(text) else { return [] }
        return try read {
            var hits: [SearchHit] = []
            var paths: [String: String] = [:]
            func pathFor(_ id: String) throws -> String {
                if let p = paths[id] { return p }
                let p = try path(of: id); paths[id] = p; return p
            }
            var sql = """
                SELECT f.item_id AS item_id, f.board_id AS board_id, f.kind AS kind, f.title AS title,
                       snippet(items_fts, 4, ?, ?, '…', 12) AS snip, bm25(items_fts, 0, 0, 0, 5.0, 1.0) AS rank
                FROM items_fts f JOIN boards b ON b.id = f.board_id AND b.deleted = 0
                WHERE items_fts MATCH ?
                """
            var args: [SQLBindable] = [SearchHit.matchStart, SearchHit.matchEnd, q]
            if let boardId { sql += " AND f.board_id = ?"; args.append(boardId) }
            if let kind { sql += " AND f.kind = ?"; args.append(kind.rawValue) }
            sql += " ORDER BY rank LIMIT ?"
            args.append(max(1, limit))
            for row in try db.query(sql, args) {
                guard let id = row.string("item_id"), let b = row.string("board_id") else { continue }
                var snip = row.string("snip")
                if snip?.isEmpty == true { snip = nil }
                hits.append(SearchHit(entity: .item, id: id, boardId: b, boardPath: try pathFor(b),
                                      kind: row.string("kind").flatMap(ItemKind.init(rawValue:)),
                                      title: row.string("title") ?? "", snippet: snip, rank: row.double("rank") ?? 0))
            }
            if kind == nil || kind == .board {
                var bsql = """
                    SELECT f.board_id AS board_id, f.title AS title, bm25(boards_fts) AS rank
                    FROM boards_fts f JOIN boards b ON b.id = f.board_id AND b.deleted = 0
                    WHERE boards_fts MATCH ?
                    """
                var bargs: [SQLBindable] = [q]
                if let boardId { bsql += " AND b.parent_id = ?"; bargs.append(boardId) }
                bsql += " ORDER BY rank LIMIT ?"
                bargs.append(max(1, limit))
                for row in try db.query(bsql, bargs) {
                    guard let id = row.string("board_id") else { continue }
                    // Board title matches rank slightly ahead of equal card matches.
                    hits.append(SearchHit(entity: .board, id: id, boardId: id, boardPath: try pathFor(id), kind: nil,
                                          title: row.string("title") ?? "", snippet: nil, rank: (row.double("rank") ?? 0) - 0.5))
                }
            }
            hits.sort { $0.rank < $1.rank }
            return Array(hits.prefix(max(1, limit)))
        }
    }
}
