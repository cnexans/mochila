import Foundation

// The link of a received notebook carried by its `.libreta` export (docs/SPEC.md «Implementation decisions»,
// «Receiving notes from Lecturas, 2026-12-11 (Lecturas core review, round 1)», implemented in Lecturas' review
// round 2): `exportNotebook` of a notebook that is the live target of a `notebook_links` row writes an optional
// top-level `link` object, and `importNotebook` / `openArchive` restore the link and the received keys when no live
// notebook holds that key. So a received notebook moved to a new device by export and import keeps growing instead
// of a sender's next delivery creating a second one. Additive like `append`: readers without this ignore `link`.

/// The top-level `link` object of a `.libreta`: the sender's notebook key, its display name and the items already
/// received into the exported pages (page ids are the file's own).
public struct ArchiveLink: Hashable, Sendable {
    public struct Item: Hashable, Sendable {
        public var key: String
        public var pageId: String

        public init(key: String, pageId: String) { self.key = key; self.pageId = pageId }

        public var json: JSONValue { .object(["key": .string(key), "pageId": .string(pageId)]) }
    }

    public var key: String
    public var source: String
    public var receivedItems: [Item]

    public init(key: String, source: String, receivedItems: [Item]) {
        self.key = key; self.source = source; self.receivedItems = receivedItems
    }

    public var json: JSONValue {
        .object(["key": .string(key), "source": .string(source), "receivedItems": .array(receivedItems.map(\.json))])
    }

    /// Reads and validates a `link` object against the file's page ids (unknown keys ignored). Errors: `invalid`
    /// «El archivo .libreta no es válido: link…».
    public init(json: JSONValue, pageIds: Set<String>) throws {
        guard let o = json.objectValue else { throw Self.invalid("link no es un objeto") }
        guard let key = o["key"]?.stringValue, ArchiveAppend.isValidKey(key, max: ArchiveAppend.maxNotebookKey) else {
            throw Self.invalid("link.key no es válido")
        }
        guard let source = o["source"]?.stringValue, (1...ArchiveAppend.maxSource).contains(source.unicodeScalars.count) else {
            throw Self.invalid("link.source no es válido")
        }
        guard let items = o["receivedItems"]?.arrayValue else { throw Self.invalid("link.receivedItems no es válido") }
        var parsed: [Item] = []
        var seen = Set<String>()
        for (i, item) in items.enumerated() {
            guard let k = item["key"]?.stringValue, ArchiveAppend.isValidKey(k, max: ArchiveAppend.maxItemKey) else {
                throw Self.invalid("link.receivedItems[\(i)].key no es válida")
            }
            guard let pageId = item["pageId"]?.stringValue, pageIds.contains(pageId) else {
                throw Self.invalid("link.receivedItems[\(i)].pageId no es una página del archivo")
            }
            guard seen.insert(k).inserted else { throw Self.invalid("link.receivedItems tiene claves repetidas") }
            parsed.append(Item(key: k, pageId: pageId))
        }
        self.init(key: key, source: source, receivedItems: parsed)
    }

    static func invalid(_ what: String) -> LibretaError {
        LibretaError(.invalid, "El archivo .libreta no es válido: \(what)")
    }
}

extension LibretaStore {
    /// The `link` to write for an export of `notebook` with `pages` (notebook order): nil unless the notebook is live
    /// and some `notebook_links` row points at it (the most recently updated one, then by key). Items: the received
    /// items whose page is exported, in page order (then key).
    func exportLink(_ notebook: Notebook, pages: [Page]) throws -> ArchiveLink? {
        guard notebook.deletedAt == nil, let row = try db.queryOne(
            "SELECT key, source FROM notebook_links WHERE notebook_id = ? ORDER BY updated_at DESC, key LIMIT 1", [notebook.id]
        ), let key = row.string("key"), let source = row.string("source") else { return nil }
        var order: [String: Int] = [:]
        for (i, p) in pages.enumerated() { order[p.id] = i }
        let items = try db.query("SELECT item_key, page_id FROM received_items WHERE notebook_id = ? AND page_id IS NOT NULL",
                                 [notebook.id])
            .compactMap { r -> (Int, ArchiveLink.Item)? in
                guard let k = r.string("item_key"), let p = r.string("page_id"), let i = order[p] else { return nil }
                return (i, ArchiveLink.Item(key: k, pageId: p))
            }
            .sorted { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1.key.utf16.lexicographicallyPrecedes($1.1.key.utf16) }
            .map(\.1)
        return ArchiveLink(key: key, source: source, receivedItems: items)
    }

    /// Inside an import's transaction: restores `link` onto `notebookId` when no live notebook holds its key (a
    /// trashed or vanished target is replaced), with its received items mapped through `idMap`. Returns whether it
    /// was restored.
    @discardableResult
    func restoreLink(_ link: ArchiveLink, notebookId: String, idMap: [String: String]) throws -> Bool {
        guard try linkedLiveNotebook(link.key) == nil else { return false }
        let t = now()
        try db.run("""
            INSERT INTO notebook_links (key, notebook_id, source, created_at, updated_at) VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(key) DO UPDATE SET notebook_id = excluded.notebook_id, source = excluded.source,
                updated_at = excluded.updated_at
            """, [link.key, notebookId, link.source, t, t])
        for item in link.receivedItems {
            guard let pageId = idMap[item.pageId] else { continue }
            try db.run("INSERT OR IGNORE INTO received_items (notebook_id, item_key, page_id, received_at) VALUES (?, ?, ?, ?)",
                       [notebookId, item.key, pageId, t])
        }
        return true
    }
}
