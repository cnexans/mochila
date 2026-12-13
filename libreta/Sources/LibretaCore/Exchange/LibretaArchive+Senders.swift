import Foundation

// Archive APIs for sending apps and mergers (docs/SPEC.md «Core additions for Lecturas», A11) and permanent
// deletion without the Papelera (A12). Libreta's own app and CLI never call them: `exportNotebook` output is
// unchanged and never carries `append`.

/// How `importNotebook` / `appendPages` assign ids (A11).
public enum ArchiveIdPolicy: String, Hashable, Sendable {
    /// New ids for the notebook, pages and elements (an ordinary import).
    case fresh
    /// The file's ids, which must be free (restores, conformance): `preservingIds: true`.
    case preserve
    /// The file's ids when this library does not have them, new ones otherwise (`idMap` tells which).
    case keepWhenFree
}

/// The top-level `append` object of a `.libreta` written for Libreta's receive side (docs/SPEC.md «Receiving notes
/// from Lecturas»): which notebook the pages go to (`notebookKey`), its title when it has to be created, the
/// sending app, and one idempotency key per page.
public struct ArchiveAppend: Hashable, Sendable {
    public struct Item: Hashable, Sendable {
        public var pageId: String
        public var key: String

        public init(pageId: String, key: String) { self.pageId = pageId; self.key = key }

        public var json: JSONValue { .object(["pageId": .string(pageId), "key": .string(key)]) }
    }

    public var notebookKey: String
    public var title: String
    public var source: String
    public var items: [Item]

    public init(notebookKey: String, title: String, source: String, items: [Item]) {
        self.notebookKey = notebookKey; self.title = title; self.source = source; self.items = items
    }

    public static let maxNotebookKey = 200
    public static let maxItemKey = 300
    public static let maxSource = 64

    public var json: JSONValue {
        .object(["notebookKey": .string(notebookKey), "title": .string(title), "source": .string(source),
                 "items": .array(items.map(\.json))])
    }

    /// Reads an `append` object (unknown keys ignored). Shape errors use the receive side's wording.
    public init(json: JSONValue) throws {
        guard let o = json.objectValue else { throw Self.invalid("append no es un objeto") }
        guard let key = o["notebookKey"]?.stringValue else { throw Self.invalid("append.notebookKey no es válido") }
        guard let title = o["title"]?.stringValue else { throw Self.invalid("append.title no es válido") }
        guard let source = o["source"]?.stringValue else { throw Self.invalid("append.source no es válido") }
        guard let items = o["items"]?.arrayValue else { throw Self.invalid("append.items no coincide con las páginas del archivo") }
        var parsed: [Item] = []
        for (i, item) in items.enumerated() {
            guard let pageId = item["pageId"]?.stringValue else {
                throw Self.invalid("append.items no coincide con las páginas del archivo")
            }
            guard let k = item["key"]?.stringValue else { throw Self.invalid("append.items[\(i)].key no es válida") }
            parsed.append(Item(pageId: pageId, key: k))
        }
        self.init(notebookKey: key, title: title, source: source, items: parsed)
    }

    /// `A–Z a–z 0–9 . _ : @ -`, 1…`max` characters.
    public static func isValidKey(_ s: String, max: Int) -> Bool {
        let scalars = s.unicodeScalars
        guard !scalars.isEmpty, scalars.count <= max else { return false }
        return scalars.allSatisfy { c in
            switch c.value {
            case 0x41...0x5A, 0x61...0x7A, 0x30...0x39: return true
            case 0x2E, 0x5F, 0x3A, 0x40, 0x2D: return true
            default: return false
            }
        }
    }

    /// The rules of «The `append` object» against the archive's pages (in file order).
    public func validate(pageIds: [String]) throws {
        guard Self.isValidKey(notebookKey, max: Self.maxNotebookKey) else { throw Self.invalid("append.notebookKey no es válido") }
        let sourceCount = source.unicodeScalars.count
        guard sourceCount >= 1, sourceCount <= Self.maxSource else { throw Self.invalid("append.source no es válido") }
        guard items.count == pageIds.count, zip(items, pageIds).allSatisfy({ $0.pageId == $1 }) else {
            throw Self.invalid("append.items no coincide con las páginas del archivo")
        }
        var seen = Set<String>()
        for (i, item) in items.enumerated() {
            guard Self.isValidKey(item.key, max: Self.maxItemKey) else { throw Self.invalid("append.items[\(i)].key no es válida") }
            guard seen.insert(item.key).inserted else { throw Self.invalid("append.items tiene claves repetidas") }
        }
    }

    static func invalid(_ what: String) -> LibretaError {
        LibretaError(.invalid, "El archivo .libreta no es válido: \(what)")
    }
}

extension LibretaStore {
    // MARK: A11 — export of chosen pages

    /// A `.libreta` holding only `pageIds` (live pages of the notebook, written in notebook order; any other id is
    /// `not_found`) and, when given, the top-level `append` object (validated first: its items must name exactly
    /// those pages in that order). Canonical and deterministic like `exportNotebook`.
    public func exportPages(notebookId: String, pageIds: [String], append: ArchiveAppend? = nil) throws -> Data {
        let out = DataArchiveOutput()
        try exportArchive(notebookId, pageIds: pageIds, append: append, into: out)
        return out.data
    }

    /// `exportPages` streamed to `url` (replaced atomically; nothing is left behind on failure).
    public func exportPages(notebookId: String, pageIds: [String], append: ArchiveAppend? = nil, to url: URL) throws {
        let fm = FileManager.default
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(IDGenerator.make()).tmp")
        guard fm.createFile(atPath: temp.path, contents: nil), let handle = FileHandle(forWritingAtPath: temp.path) else {
            throw LibretaError(.io, "No se puede crear \(url.lastPathComponent)")
        }
        do {
            let out = FileArchiveOutput(handle: handle)
            try exportArchive(notebookId, pageIds: pageIds, append: append, into: out)
            try out.flush()
            try handle.close()
            if fm.fileExists(atPath: url.path) { _ = try fm.replaceItemAt(url, withItemAt: temp) } else { try fm.moveItem(at: temp, to: url) }
        } catch {
            try? handle.close()
            try? fm.removeItem(at: temp)
            if let e = error as? LibretaError { throw e }
            throw LibretaError(.io, "No se puede escribir \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    // MARK: A11 — merging pages into an existing notebook

    /// Adds the pages of a `.libreta` (validated exactly as `importNotebook` does) after the last page of
    /// `notebookId`, in file order, with their elements, assets (stored once per sha256) and search text. Ids follow
    /// `idPolicy`; returns the archive id → stored id map for its pages and elements. Not an operation of the undo
    /// log; one transaction.
    @discardableResult
    public func appendPages(fromArchive data: Data, into notebookId: String, idPolicy: ArchiveIdPolicy = .fresh) throws -> [String: String] {
        guard data.count <= LibretaArchive.maxArchiveBytes else {
            throw LibretaError(.invalid, "El archivo .libreta es demasiado grande (máximo 1 GB)")
        }
        return try write {
            let target = try requireNotebook(notebookId)
            // Imported as a staging notebook in the same transaction, then its pages move to the target.
            let staged = try importNotebook(stream: InputStream(data: data), folderId: nil, idPolicy: idPolicy, restoresLink: false)
            let stagingId = staged.notebook.id
            let moved = try pages(notebookId: stagingId)
            let last = try db.queryOne("SELECT MAX(sort_key) AS k FROM pages WHERE notebook_id = ?", [target.id])?.string("k")
            let keys = try SortKey.between(last, nil, count: moved.count)
            for (i, before) in moved.enumerated() {
                var p = before
                p.notebookId = target.id
                p.sortKey = keys[i]
                try updatePageRow(p, before: before)
            }
            try db.run("UPDATE search_docs SET notebook_id = ? WHERE notebook_id = ? AND page_id IS NOT NULL", [target.id, stagingId])
            try db.run("DELETE FROM notebooks WHERE id = ?", [stagingId])
            touch(notebook: target.id)
            return staged.idMap.filter { $0.value != stagingId }
        }
    }

    // MARK: A11 — notebooks with a caller-chosen id

    /// Creates a notebook with the given `id` (a sender's deterministic id, e.g. Lecturas' per-book notes notebook),
    /// last in manual order of the library's root, with one first page of `paper` whose id is `firstPageId` (or a
    /// new one). `conflict` when a notebook, page or element already has either id; `invalid` for malformed ids.
    @discardableResult
    public func createNotebook(id: String, title: String, cover: CoverSpec = .default, paper: PaperSpec = .default,
                               firstPageId: String? = nil) throws -> (notebook: Notebook, firstPage: Page) {
        guard IDGenerator.isID(id), firstPageId.map(IDGenerator.isID) ?? true, firstPageId != id else {
            throw LibretaError(.invalid, "Id no válido")
        }
        return try write {
            for x in [id] + (firstPageId.map { [$0] } ?? []) where try idIsTaken(x) {
                throw LibretaError(.conflict, "Ya hay algo con el id \(x)")
            }
            try validate(cover: cover)
            let paper = try PaperSpec(json: paper.json)
            let last = try db.queryOne("SELECT MAX(sort_key) AS k FROM notebooks WHERE folder_id IS NULL")?.string("k")
            let t = now()
            let n = Notebook(id: id, folderId: nil, title: Titles.forCreation(title, fallback: Titles.untitledNotebook), cover: cover,
                             defaultPaper: paper, favorite: false, sortKey: try SortKey.between(last, nil),
                             createdAt: t, updatedAt: t, openedAt: nil, deletedAt: nil, lastPageId: nil)
            try insertNotebookRow(n)
            let page = Page(id: firstPageId ?? IDGenerator.make(), notebookId: n.id, sortKey: try SortKey.between(nil, nil), paper: paper,
                            createdAt: t, updatedAt: t)
            try insertPageRow(page)
            return (n, page)
        }
    }

    /// Whether a notebook, page or element of this library has `id`.
    func idIsTaken(_ id: String) throws -> Bool {
        try db.scalarInt("""
            SELECT (SELECT COUNT(*) FROM notebooks WHERE id = ?1) + (SELECT COUNT(*) FROM pages WHERE id = ?1)
                 + (SELECT COUNT(*) FROM elements WHERE id = ?1)
            """, [id]) > 0
    }

    // MARK: A12 — permanent deletion without the Papelera

    /// Deletes pages at once (rows, elements, search rows; unreferenced assets are collected), live or trashed,
    /// with no trash step and no operation-log entry. Refuses to remove every live page of a notebook (a notebook
    /// keeps at least one: use `purgeNotebook`). Unknown ids are `not_found`.
    public func purgePages(_ ids: [String]) throws {
        try write {
            var byNotebook: [String: Set<String>] = [:]
            for id in ids {
                let p = try requirePage(id)
                byNotebook[p.notebookId, default: []].insert(id)
            }
            for (nb, set) in byNotebook {
                let live = try db.query("SELECT id FROM pages WHERE notebook_id = ? AND deleted_at IS NULL", [nb]).compactMap { $0.string("id") }
                if !live.isEmpty && live.allSatisfy({ set.contains($0) }) {
                    throw LibretaError(.invalid, "Una libreta necesita al menos una página", hint: "Para borrarla entera usá purgeNotebook")
                }
            }
            for id in Set(ids).sorted() { try db.run("DELETE FROM pages WHERE id = ?", [id]) }
            for nb in byNotebook.keys.sorted() { touch(notebook: nb) }
        }
        _ = try collectGarbage()
    }

    /// Deletes a notebook at once (live or trashed) with its pages, elements, search rows and operation log; no
    /// trash step. Unreferenced assets are collected.
    public func purgeNotebook(_ id: String) throws {
        try write {
            _ = try requireNotebook(id)
            try db.run("DELETE FROM notebooks WHERE id = ?", [id])
        }
        _ = try collectGarbage()
    }
}
