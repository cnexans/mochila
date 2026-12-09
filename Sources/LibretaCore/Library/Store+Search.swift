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
    /// Context with the matched terms between `SearchHit.markOpen` and `SearchHit.markClose`.
    public var snippet: String

    public static let markOpen = "«"
    public static let markClose = "»"

    public var json: JSONValue {
        .object(["kind": .string(kind.rawValue), "notebookId": .string(notebookId), "notebookTitle": .string(notebookTitle),
                 "pageId": pageId.map(JSONValue.string) ?? .null, "pageNumber": pageNumber.map(JSONValue.int) ?? .null,
                 "elementId": elementId.map(JSONValue.string) ?? .null, "snippet": .string(snippet)])
    }
}

// Search index: `search_docs` rows (kind notebook / text / pdf) are maintained by the writer; triggers keep the FTS5
// table `search_fts` (external content) in sync, and foreign keys delete docs with their notebook/page/element.
extension LibretaStore {
    /// FTS5 query for user input: every whitespace-separated term (quotes removed) becomes a quoted prefix query,
    /// all terms must match. nil when nothing is left.
    public static func ftsQuery(_ input: String) -> String? {
        let terms = input.split(whereSeparator: { $0.isWhitespace })
            .map { $0.replacingOccurrences(of: "\"", with: "") }
            .filter { !$0.isEmpty }
        guard !terms.isEmpty else { return nil }
        return terms.map { "\"\($0)\"*" }.joined(separator: " ")
    }

    /// Searches notebook titles, typed text and PDF text of live notebooks and pages, best matches first (FTS5
    /// bm25), at most `limit` hits.
    public func search(_ query: String, limit: Int = 50) throws -> [SearchHit] {
        guard let fts = Self.ftsQuery(query) else { return [] }
        return try read {
            let rows = try db.query("""
                SELECT d.kind AS kind, d.notebook_id AS notebook_id, d.page_id AS page_id, d.element_id AS element_id,
                       n.title AS title, snippet(search_fts, 0, '«', '»', '…', 12) AS snip
                FROM search_fts JOIN search_docs d ON d.id = search_fts.rowid
                JOIN notebooks n ON n.id = d.notebook_id
                LEFT JOIN pages p ON p.id = d.page_id
                WHERE search_fts MATCH ? AND n.deleted_at IS NULL AND (d.page_id IS NULL OR p.deleted_at IS NULL)
                ORDER BY bm25(search_fts), d.id
                LIMIT ?
                """, [fts, max(0, limit)])
            return try rows.map { r in
                let pageId = r.string("page_id")
                return SearchHit(kind: SearchHit.Kind(rawValue: r.string("kind") ?? "") ?? .text,
                                 notebookId: r.string("notebook_id") ?? "", notebookTitle: r.string("title") ?? "",
                                 pageId: pageId, pageNumber: try pageId.flatMap { try pageNumber($0) },
                                 elementId: r.string("element_id"), snippet: r.string("snip") ?? "")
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
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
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
