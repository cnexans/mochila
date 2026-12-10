import Foundation

/// One search result (docs/SPEC.md "Library": search over titles, typed text and PDF text; results open at the page).
public struct SearchHit: Hashable, Sendable {
    public enum Kind: String, Sendable {
        /// The notebook title matched.
        case notebook
        /// Text of a text element matched.
        case text
        /// Text of a PDF page background matched.
        case pdf
    }

    public var kind: Kind
    public var notebookId: String
    public var notebookTitle: String
    public var pageId: String?
    /// 1-based live page number ("Página n").
    public var pageNumber: Int?
    public var elementId: String?
    /// Context of the match as shown («…» where the text was cut), without any marker: the user's own guillemets
    /// are just text.
    public var text: String
    /// The matched terms in `text`: UTF-16 offsets, start inclusive, end exclusive, in order and disjoint.
    public var matches: [Range<Int>]

    public init(kind: Kind, notebookId: String, notebookTitle: String, pageId: String?, pageNumber: Int?, elementId: String?,
                text: String, matches: [Range<Int>]) {
        self.kind = kind; self.notebookId = notebookId; self.notebookTitle = notebookTitle; self.pageId = pageId
        self.pageNumber = pageNumber; self.elementId = elementId; self.text = text; self.matches = matches
    }

    /// Legacy form: `text` with the matches between `markOpen` and `markClose`. Ambiguous when the text has
    /// guillemets of its own (Spanish quotes): draw `text` and `matches` instead.
    public var snippet: String {
        var out = ""
        var cursor = 0
        let units = Array(text.utf16)
        for m in matches where m.lowerBound >= cursor && m.upperBound <= units.count {
            out += String(decoding: units[cursor..<m.lowerBound], as: UTF16.self) + Self.markOpen
            out += String(decoding: units[m], as: UTF16.self) + Self.markClose
            cursor = m.upperBound
        }
        return out + String(decoding: units[min(cursor, units.count)...], as: UTF16.self)
    }

    public static let markOpen = "«"
    public static let markClose = "»"

    /// Markers FTS5 puts around matches (control characters, removed from every indexed text, so they can only be
    /// markers).
    static let ftsOpen: Unicode.Scalar = "\u{1}"
    static let ftsClose: Unicode.Scalar = "\u{2}"

    /// `text` and `matches` of an FTS5 snippet marked with `ftsOpen` / `ftsClose`. Line breaks (U+000A–U+000D,
    /// U+0085, U+2028, U+2029) become one space per run, none after a space or at the start (review round 6): a snippet is one line of context, and a result row that
    /// shows its first line used to hide a match on a later one (PDF text is one line per text line).
    static func parse(ftsSnippet raw: String) -> (text: String, matches: [Range<Int>]) {
        var text = String.UnicodeScalarView()
        var matches: [Range<Int>] = []
        var pos = 0
        var open: Int?
        for var s in raw.unicodeScalars {
            if s == ftsOpen { open = pos; continue }
            if s == ftsClose {
                if let o = open, pos > o { matches.append(o..<pos) }
                open = nil
                continue
            }
            if isLineBreak(s.value) {
                // A run of breaks (or a break after a space) is one space; none at the start.
                guard let last = text.last, last != " " else { continue }
                s = " "
            }
            text.append(s)
            pos += s.utf16.count
        }
        return (String(text), matches)
    }

    static func isLineBreak(_ v: UInt32) -> Bool { (0x0A...0x0D).contains(v) || v == 0x85 || v == 0x2028 || v == 0x2029 }

    public var json: JSONValue {
        .object(["kind": .string(kind.rawValue), "notebookId": .string(notebookId), "notebookTitle": .string(notebookTitle),
                 "pageId": pageId.map(JSONValue.string) ?? .null, "pageNumber": pageNumber.map(JSONValue.int) ?? .null,
                 "elementId": elementId.map(JSONValue.string) ?? .null, "text": .string(text),
                 "matches": .array(matches.map { .array([.int($0.lowerBound), .int($0.upperBound)]) }),
                 "snippet": .string(snippet)])
    }
}

// Search index: `search_docs` rows (kind notebook / text / pdf) are maintained by the writer; triggers keep the FTS5
// table `search_fts` (external content) in sync, and foreign keys delete docs with their notebook/page/element.
extension LibretaStore {
    /// FTS5 query for user input: every whitespace-separated term (quotes removed) becomes a quoted prefix query,
    /// all terms must match. nil when nothing is left.
    public static func ftsQuery(_ input: String) -> String? {
        let terms = input.split(whereSeparator: { $0.isWhitespace })
            // By scalar: `"` followed by a combining mark is one Character, which `replacingOccurrences` (Character
            // comparison) would leave inside the quoted term (an FTS5 syntax error).
            .map { String(String.UnicodeScalarView($0.unicodeScalars.filter { $0 != "\"" })) }
            .filter { !$0.isEmpty }
        guard !terms.isEmpty else { return nil }
        return terms.map { "\"\($0)\"*" }.joined(separator: " ")
    }

    /// Searches notebook titles, typed text and PDF text of live notebooks and pages, best matches first (FTS5
    /// bm25), at most `limit` hits. Each hit carries a snippet (`text`, up to 12 tokens around the match) and the
    /// UTF-16 ranges of the matched terms in it (`matches`).
    public func search(_ query: String, limit: Int = 50) throws -> [SearchHit] {
        guard let fts = Self.ftsQuery(query) else { return [] }
        return try read {
            let rows = try db.query("""
                SELECT d.kind AS kind, d.notebook_id AS notebook_id, d.page_id AS page_id, d.element_id AS element_id,
                       n.title AS title, snippet(search_fts, 0, char(1), char(2), '…', 12) AS snip
                FROM search_fts JOIN search_docs d ON d.id = search_fts.rowid
                JOIN notebooks n ON n.id = d.notebook_id
                LEFT JOIN pages p ON p.id = d.page_id
                WHERE search_fts MATCH ? AND n.deleted_at IS NULL AND (d.page_id IS NULL OR p.deleted_at IS NULL)
                ORDER BY bm25(search_fts), d.id
                LIMIT ?
                """, [fts, max(0, limit)])
            return try rows.map { r in
                let pageId = r.string("page_id")
                let snippet = SearchHit.parse(ftsSnippet: r.string("snip") ?? "")
                return SearchHit(kind: SearchHit.Kind(rawValue: r.string("kind") ?? "") ?? .text,
                                 notebookId: r.string("notebook_id") ?? "", notebookTitle: r.string("title") ?? "",
                                 pageId: pageId, pageNumber: try pageId.flatMap { try pageNumber($0) },
                                 elementId: r.string("element_id"), text: snippet.text, matches: snippet.matches)
            }
        }
    }

    /// Stores the extracted text of a page's PDF background for search (called by the PDF importer; empty text
    /// removes it).
    public func setPageText(_ pageId: String, text: String) throws {
        try write {
            guard let nb = try notebookId(ofPage: pageId) else { throw LibretaError.notFound("la página", pageId) }
            try upsertDoc(kind: "pdf", notebookId: nb, pageId: pageId, elementId: nil, body: text)
        }
    }

    /// Indexed PDF text of a page, if any.
    public func pageText(_ pageId: String) throws -> String? {
        try db.queryOne("SELECT body FROM search_docs WHERE kind = 'pdf' AND page_id = ?", [pageId])?.string("body")
    }

    /// Drops and rebuilds the notebook and text documents from the tables (repair). PDF page text is kept.
    public func rebuildSearchIndex() throws {
        try write {
            try db.run("DELETE FROM search_docs WHERE kind <> 'pdf'")
            try db.run("INSERT INTO search_fts(search_fts) VALUES ('rebuild')")
            for row in try db.query("SELECT \(notebookColumns) FROM notebooks") { try reindex(notebook: Notebook(row: row)) }
            for row in try db.query("SELECT \(elementColumns) FROM elements WHERE kind = 'text'") {
                try reindex(element: Element(row: row))
            }
        }
    }

    // MARK: Writer hooks

    func reindex(notebook n: Notebook) throws {
        try upsertDoc(kind: "notebook", notebookId: n.id, pageId: nil, elementId: nil, body: n.title)
    }

    func reindex(element e: Element) throws {
        guard case .text(let t) = e.content else { return }
        guard let nb = try notebookId(ofPage: e.pageId) else { return }
        // A text element moved to another page: drop its old document first.
        try db.run("DELETE FROM search_docs WHERE element_id = ? AND (page_id IS NOT ? OR notebook_id <> ?)", [e.id, e.pageId, nb])
        try upsertDoc(kind: "text", notebookId: nb, pageId: e.pageId, elementId: e.id, body: t.searchText)
    }

    private func upsertDoc(kind: String, notebookId: String, pageId: String?, elementId: String?, body: String) throws {
        // U+0001 / U+0002 are the snippets' match markers: never part of indexed text.
        var scalars = String.UnicodeScalarView()
        for s in body.unicodeScalars where s != SearchHit.ftsOpen && s != SearchHit.ftsClose { scalars.append(s) }
        let trimmed = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = try db.queryOne("""
            SELECT id, body FROM search_docs WHERE kind = ? AND notebook_id = ? AND page_id IS ? AND element_id IS ?
            """, [kind, notebookId, pageId, elementId])
        if trimmed.isEmpty {
            if let id = existing?.int64("id") { try db.run("DELETE FROM search_docs WHERE id = ?", [id]) }
            return
        }
        if let existing, let id = existing.int64("id") {
            if existing.string("body") != trimmed {
                try db.run("UPDATE search_docs SET body = ? WHERE id = ?", [trimmed, id])
            }
        } else {
            try db.run("INSERT INTO search_docs (kind, notebook_id, page_id, element_id, body) VALUES (?, ?, ?, ?, ?)",
                       [kind, notebookId, pageId, elementId, trimmed])
        }
    }
}
