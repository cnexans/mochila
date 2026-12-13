import Foundation

// Receiving notes from another app (docs/SPEC.md «Receiving notes from Lecturas»): a `.libreta` with a top-level
// `append` object lands in ONE notebook per `append.notebookKey`, created the first time and growing at the end;
// items already received are skipped. Plain `.libreta` files keep importing as new notebooks (`openArchive`).

/// Outcome of `receiveArchive`.
public struct ArchiveReceiveResult: Hashable, Sendable {
    /// The notebook the pages went to (created or found through `notebook_links`).
    public var notebook: Notebook
    /// The notebook was created by this receive (no link, or the linked one is in the Papelera or gone).
    public var created: Bool
    /// Ids of the pages added, in file order (empty when every item had already arrived).
    public var appendedPageIds: [String]
    /// Items of the file already received into that notebook (not added again).
    public var skippedCount: Int
    /// `append.source`: the sending app's display name.
    public var source: String

    public init(notebook: Notebook, created: Bool, appendedPageIds: [String], skippedCount: Int, source: String) {
        self.notebook = notebook; self.created = created; self.appendedPageIds = appendedPageIds
        self.skippedCount = skippedCount; self.source = source
    }

    /// The confirmation the apps and the CLI show (Spanish; identical in both cores):
    /// «Se creó «Notas — X» con 2 páginas de Lecturas», «Se agregaron 2 páginas de Lecturas a «Notas — X»»,
    /// «Ya estaban en «Notas — X»: 3 páginas de Lecturas» (singular «1 página», «Se agregó 1 página…»).
    public var message: String {
        let from = Titles.sanitize(source) ?? "otra app"
        func pages(_ n: Int) -> String { n == 1 ? "1 página" : "\(n) páginas" }
        if created { return "Se creó «\(notebook.title)» con \(pages(appendedPageIds.count)) de \(from)" }
        if !appendedPageIds.isEmpty {
            let verb = appendedPageIds.count == 1 ? "Se agregó" : "Se agregaron"
            return "\(verb) \(pages(appendedPageIds.count)) de \(from) a «\(notebook.title)»"
        }
        return "Ya estaban en «\(notebook.title)»: \(pages(skippedCount)) de \(from)"
    }

    /// The page to show after receiving: the first appended page, or nil (then: the notebook's last live page).
    public var firstAppendedPageId: String? { appendedPageIds.first }

    public var json: JSONValue {
        .object(["notebook": notebook.json, "created": .bool(created), "appendedPageIds": .array(appendedPageIds.map(JSONValue.string)),
                 "skippedCount": .int(skippedCount), "source": .string(source), "message": .string(message)])
    }
}

/// What `openArchive` did with a `.libreta`.
public enum ArchiveOpenResult: Hashable, Sendable {
    /// No `append` object: imported as a new notebook (`importNotebook`).
    case imported(ArchiveImportResult)
    /// With `append`: received (`receiveArchive`).
    case received(ArchiveReceiveResult)

    public var notebook: Notebook {
        switch self {
        case .imported(let r): return r.notebook
        case .received(let r): return r.notebook
        }
    }

    public var receive: ArchiveReceiveResult? {
        if case .received(let r) = self { return r }
        return nil
    }
}

/// A row of `notebook_links`: the notebook a sender's key points at.
public struct NotebookLink: Hashable, Sendable {
    public var key: String
    public var notebookId: String
    public var source: String
    public var createdAt: Int64
    public var updatedAt: Int64

    public var json: JSONValue {
        .object(["key": .string(key), "notebookId": .string(notebookId), "source": .string(source),
                 "createdAt": .int64(createdAt), "updatedAt": .int64(updatedAt)])
    }
}

/// A row of `received_items`: one item (page revision) already received into a notebook. `pageId` is nil once the
/// page was deleted for good (the record stays: a re-send does not bring it back).
public struct ReceivedItem: Hashable, Sendable {
    public var notebookId: String
    public var key: String
    public var pageId: String?
    public var receivedAt: Int64

    public var json: JSONValue {
        .object(["notebookId": .string(notebookId), "key": .string(key), "pageId": pageId.map(JSONValue.string) ?? .null,
                 "receivedAt": .int64(receivedAt)])
    }
}

extension LibretaStore {
    // MARK: Receive

    /// Receives a `.libreta` carrying an `append` object (docs/SPEC.md «Receiving notes from Lecturas»): validates
    /// the whole file exactly as `importNotebook` does plus the `append` rules before writing anything, then in one
    /// transaction finds the notebook linked to `append.notebookKey` (or creates it in `folderId`, titled
    /// `append.title`, when there is no link or the linked notebook is in the Papelera or gone), skips the items it
    /// already received and appends the others after its last live page. Not an operation of the undo log.
    /// A file without `append` is `invalid` (use `openArchive` to accept both).
    public func receiveArchive(fileURL: URL, folderId: String? = nil) throws -> ArchiveReceiveResult {
        try receive(stream: try archiveStream(fileURL), folderId: folderId, dispatch: false).receive!
    }

    /// `receiveArchive` from bytes.
    public func receiveArchive(_ data: Data, folderId: String? = nil) throws -> ArchiveReceiveResult {
        try receive(stream: try archiveStream(data), folderId: folderId, dispatch: false).receive!
    }

    /// The way every `.libreta` from outside (apps, CLI) is opened: receives when the file has an `append` object,
    /// imports it as a new notebook otherwise. One read of the file.
    public func openArchive(fileURL: URL, folderId: String? = nil) throws -> ArchiveOpenResult {
        try receive(stream: try archiveStream(fileURL), folderId: folderId, dispatch: true)
    }

    /// `openArchive` from bytes.
    public func openArchive(_ data: Data, folderId: String? = nil) throws -> ArchiveOpenResult {
        try receive(stream: try archiveStream(data), folderId: folderId, dispatch: true)
    }

    /// Every `notebook_links` row, by key.
    public func notebookLinks() throws -> [NotebookLink] {
        try db.query("SELECT key, notebook_id, source, created_at, updated_at FROM notebook_links ORDER BY key").map { r in
            NotebookLink(key: r.string("key") ?? "", notebookId: r.string("notebook_id") ?? "", source: r.string("source") ?? "",
                         createdAt: r.int64("created_at") ?? 0, updatedAt: r.int64("updated_at") ?? 0)
        }
    }

    /// `received_items` rows (of one notebook, or all), in the order they were received (then by key).
    public func receivedItems(notebookId: String? = nil) throws -> [ReceivedItem] {
        let sql = "SELECT notebook_id, item_key, page_id, received_at FROM received_items"
            + (notebookId == nil ? "" : " WHERE notebook_id = ?") + " ORDER BY received_at, item_key"
        return try db.query(sql, notebookId.map { [$0] } ?? []).map { r in
            ReceivedItem(notebookId: r.string("notebook_id") ?? "", key: r.string("item_key") ?? "", pageId: r.string("page_id"),
                         receivedAt: r.int64("received_at") ?? 0)
        }
    }

    // MARK: Internals

    private func archiveStream(_ data: Data) throws -> InputStream {
        guard data.count <= LibretaArchive.maxArchiveBytes else {
            throw LibretaError(.invalid, "El archivo .libreta es demasiado grande (máximo 1 GB)")
        }
        return InputStream(data: data)
    }

    private func archiveStream(_ fileURL: URL) throws -> InputStream {
        let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int) ?? nil
        if let size, size > LibretaArchive.maxArchiveBytes {
            throw LibretaError(.invalid, "El archivo .libreta es demasiado grande (máximo 1 GB)")
        }
        guard size != nil, let stream = InputStream(url: fileURL) else {
            throw LibretaError(.io, "No se puede leer \(fileURL.lastPathComponent)")
        }
        return stream
    }

    private func receive(stream: InputStream, folderId: String?, dispatch: Bool) throws -> ArchiveOpenResult {
        let hooks = ArchiveImportHooks(store: self, dispatch: dispatch)
        let imported: ArchiveImportResult
        do {
            imported = try importNotebook(stream: stream, folderId: folderId, idPolicy: .fresh, hooks: hooks)
        } catch {
            // Every item had already arrived: nothing was written (the transaction, if any, rolled back).
            guard let id = hooks.nothingNewIn, let append = hooks.append else { throw error }
            if hooks.droppedStagedPages { _ = try? collectGarbage() }
            return .received(ArchiveReceiveResult(notebook: try requireNotebook(id), created: false, appendedPageIds: [],
                                                  skippedCount: append.items.count, source: append.source))
        }
        // Assets of pages that had already arrived (stored before the transaction) are collected at once.
        if hooks.droppedStagedPages { _ = try? collectGarbage() }
        guard let append = hooks.append else { return .imported(imported) }
        return .received(ArchiveReceiveResult(notebook: imported.notebook, created: hooks.created, appendedPageIds: hooks.appended,
                                              skippedCount: hooks.skipped, source: append.source))
    }

    /// The live notebook `key` points at (nil without a link, or when it is in the Papelera).
    func linkedLiveNotebook(_ key: String) throws -> Notebook? {
        guard let id = try db.queryOne("SELECT notebook_id FROM notebook_links WHERE key = ?", [key])?.string("notebook_id"),
              let n = try notebook(id), n.deletedAt == nil else { return nil }
        return n
    }

    func receivedKeys(_ notebookId: String) throws -> Set<String> {
        Set(try db.query("SELECT item_key FROM received_items WHERE notebook_id = ?", [notebookId]).compactMap { $0.string("item_key") })
    }
}

/// `importNotebook`'s receive hooks: the file is parsed, validated and staged as a new notebook by the ordinary
/// import; `inspect` checks `append` once the whole file is valid (before any asset is stored) and `finish` moves the
/// staged pages where `append` says, inside the import's transaction.
final class ArchiveImportHooks {
    let store: LibretaStore
    /// `openArchive`: a file without `append` is a plain import.
    let dispatch: Bool
    private(set) var append: ArchiveAppend?
    private var archivePageIds: [String] = []
    private(set) var created = false
    private(set) var appended: [String] = []
    private(set) var skipped = 0
    /// Set when every item had already arrived in this notebook (the import is then stopped, nothing written).
    private(set) var nothingNewIn: String?
    /// `finish` re-extracted the PDF search text of the received pages itself.
    private(set) var reindexedInTransaction = false
    /// `finish` dropped staged pages that had already arrived: their assets were stored before the transaction and
    /// may now be unreferenced (collected after the receive).
    private(set) var droppedStagedPages = false

    init(store: LibretaStore, dispatch: Bool) {
        self.store = store
        self.dispatch = dispatch
    }

    /// Validates `append` against the file's pages (in file order) and returns the title of the notebook to create
    /// (nil for a plain import). Stops early, before storing assets, when every item already arrived.
    func inspect(_ root: [String: JSONValue], _ pageIds: [String]) throws -> String? {
        guard let raw = root["append"], !raw.isNull else {
            if dispatch { return nil }
            throw ArchiveAppend.invalid("falta append")
        }
        let a = try ArchiveAppend(json: raw)
        try a.validate(pageIds: pageIds)
        append = a
        archivePageIds = pageIds
        if let n = try store.linkedLiveNotebook(a.notebookKey) {
            let recorded = try store.receivedKeys(n.id)
            if a.items.allSatisfy({ recorded.contains($0.key) }) { throw nothingNew(n.id) }
        }
        let fileTitle = Titles.forCreation(root["notebook"]?["title"]?.stringValue, fallback: Titles.untitledNotebook)
        return Titles.forCreation(a.title, fallback: fileTitle)
    }

    /// Inside the import's write transaction, with `staged` (the file as a new notebook) inserted. Returns the
    /// notebook the pages ended in, or nil for a plain import.
    func finish(_ staged: Notebook, _ idMap: [String: String]) throws -> String? {
        guard let a = append else { return nil }
        let db = store.db
        let t = store.now()
        let stagedPages = archivePageIds.map { idMap[$0]! }
        // Looked up again inside the transaction: a concurrent receive of the same key is serialized here.
        let target = try store.linkedLiveNotebook(a.notebookKey)
        let recorded = try target.map { try store.receivedKeys($0.id) } ?? []
        var keep: [(key: String, pageId: String)] = []
        for (item, pageId) in zip(a.items, stagedPages) {
            if recorded.contains(item.key) {
                skipped += 1
                droppedStagedPages = true
                try db.run("DELETE FROM pages WHERE id = ?", [pageId])
            } else {
                keep.append((item.key, pageId))
            }
        }
        if keep.isEmpty, let target { throw nothingNew(target.id) }
        // Search text of PDF-backed pages, while they are still in the staged notebook.
        try store.reindexPDFText(notebookId: staged.id)
        reindexedInTransaction = true
        let notebookId = target?.id ?? staged.id
        // After every page of the target (its Papelera's too, as `addPage(at: .end)`): visibly after the last live page,
        // and a trashed page restored later never shares a sort key with a received one.
        let last = try target.flatMap {
            try db.queryOne("SELECT MAX(sort_key) AS k FROM pages WHERE notebook_id = ?", [$0.id])?.string("k")
        }
        let keys = try SortKey.between(last, nil, count: keep.count)
        for (i, item) in keep.enumerated() {
            let before = try store.requirePage(item.pageId)
            var p = before
            p.notebookId = notebookId
            p.sortKey = keys[i]
            try store.updatePageRow(p, before: before)
        }
        if let target {
            try db.run("UPDATE search_docs SET notebook_id = ? WHERE notebook_id = ? AND page_id IS NOT NULL", [target.id, staged.id])
            try db.run("DELETE FROM notebooks WHERE id = ?", [staged.id])
            try db.run("UPDATE notebook_links SET source = ?, updated_at = ? WHERE key = ?", [a.source, t, a.notebookKey])
            store.touch(notebook: target.id)
        } else {
            created = true
            try db.run("""
                INSERT INTO notebook_links (key, notebook_id, source, created_at, updated_at) VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(key) DO UPDATE SET notebook_id = excluded.notebook_id, source = excluded.source,
                    updated_at = excluded.updated_at
                """, [a.notebookKey, staged.id, a.source, t, t])
        }
        for item in keep {
            try db.run("INSERT INTO received_items (notebook_id, item_key, page_id, received_at) VALUES (?, ?, ?, ?)",
                       [notebookId, item.key, item.pageId, t])
        }
        appended = keep.map(\.pageId)
        return notebookId
    }

    private func nothingNew(_ notebookId: String) -> LibretaError {
        nothingNewIn = notebookId
        skipped = append?.items.count ?? 0
        return LibretaError(.conflict, "Nada nuevo que recibir")
    }
}
