import Foundation

/// One row change recorded while a write runs (pages and elements only): the unit of the operation log.
/// `before == nil` = the row was inserted; `after == nil` = deleted. Snapshots are `Page.json` / `Element.json`.
public struct RowChange: Hashable, Sendable {
    public enum Table: String, Sendable { case pages, elements }

    public var table: Table
    public var id: String
    public var before: JSONValue?
    public var after: JSONValue?

    public init(table: Table, id: String, before: JSONValue?, after: JSONValue?) {
        self.table = table; self.id = id; self.before = before; self.after = after
    }

    /// The change that undoes this one.
    public var inverse: RowChange { RowChange(table: table, id: id, before: after, after: before) }

    public var json: JSONValue {
        .object(["table": .string(table.rawValue), "id": .string(id), "before": before ?? .null, "after": after ?? .null])
    }

    init(json: JSONValue) throws {
        let r = try JSONReader(json, "cambio")
        guard let t = Table(rawValue: try r.string("table")) else { throw r.fail("table", "no válida") }
        table = t
        id = try r.string("id")
        before = r.has("before") ? r.value("before") : nil
        after = r.has("after") ? r.value("after") : nil
    }
}

/// Entry point of LibretaCore: one open library (SQLite connection + assets directory).
///
/// Threading: one SQLite connection guarded by a recursive lock; usable from any thread, calls are serialized.
/// Several stores (this or other processes: app + CLI) may open the same library: WAL, `busy_timeout` 5 s and
/// `BEGIN IMMEDIATE` writes coordinate them. Every public mutating method is one transaction (atomic, durable on
/// return: `synchronous=FULL`); `write { }` groups several into one.
public final class LibretaStore: @unchecked Sendable {
    public let location: LibraryLocation
    let db: SQLiteDatabase
    /// Clock for timestamps (ms UTC). Tests inject `LibretaClock.stepping`.
    public let clock: LibretaClock

    private var writeDepth = 0
    private var pendingTouches: Set<String> = []
    /// Row changes captured for the operation log while `capturing` writes run.
    private var captured: [RowChange]?

    /// Opens (creating if needed) the library at `location` and runs migrations.
    public init(location: LibraryLocation = .resolve(), clock: LibretaClock = .system) throws {
        self.location = location
        self.clock = clock
        try location.ensureExists()
        db = try SQLiteDatabase(path: location.databaseURL.path)
        try Schema.migrate(db)
    }

    /// Opens the library in directory `home`.
    public convenience init(home: URL, clock: LibretaClock = .system) throws {
        try self.init(location: LibraryLocation(root: home), clock: clock)
    }

    func now() -> Int64 { clock.now() }

    // MARK: Transactions

    /// Runs `body` as one write transaction (nested calls join the outer one through savepoints). Notebooks touched
    /// by page/element changes get `updated_at` bumped once before commit. Errors roll everything back.
    @discardableResult
    public func write<T>(_ body: () throws -> T) throws -> T {
        db.lock.lock(); defer { db.lock.unlock() }
        let outer = writeDepth == 0
        writeDepth += 1
        defer {
            writeDepth -= 1
            if outer { pendingTouches = [] }
        }
        do {
            return try db.writeTransaction {
                let v = try body()
                if outer {
                    try flushTouches()
                    try flushSyncGeneration()
                }
                return v
            }
        } catch {
            throw LibretaError.wrap(error)
        }
    }

    /// Runs `body` in a read transaction (consistent snapshot across several reads).
    public func read<T>(_ body: () throws -> T) throws -> T {
        do { return try db.readTransaction(body) } catch { throw LibretaError.wrap(error) }
    }

    /// Runs `body` in a write transaction and returns the page/element row changes it made (operation log).
    func capturing<T>(_ body: () throws -> T) throws -> (T, [RowChange]) {
        try write {
            let saved = captured
            captured = []
            do {
                let v = try body()
                let mine = captured ?? []
                captured = saved.map { $0 + mine }
                return (v, mine)
            } catch {
                captured = saved
                throw error
            }
        }
    }

    private func record(_ change: RowChange) {
        guard captured != nil else { return }
        captured!.append(change)
    }

    func touch(notebook id: String) { pendingTouches.insert(id) }

    /// Keeps a notebook's `updated_at` as written by this write (imports that preserve timestamps).
    func untouch(notebook id: String) { pendingTouches.remove(id) }

    private func flushTouches() throws {
        guard !pendingTouches.isEmpty else { return }
        let t = now()
        for id in pendingTouches.sorted() {
            try db.run("UPDATE notebooks SET updated_at = ? WHERE id = ?", [t, id])
        }
        pendingTouches = []
    }

    // MARK: Maintenance

    /// `PRAGMA integrity_check` (`ok` when healthy).
    public func integrityCheck() throws -> String { try db.integrityCheck() }

    /// `PRAGMA foreign_key_check` violations as `table:rowid:parent` strings (empty when consistent).
    public func foreignKeyCheck() throws -> [String] {
        try db.query("PRAGMA foreign_key_check").map { r in
            "\(r.string("table") ?? "?"):\(r.string("rowid") ?? "?"):\(r.string("parent") ?? "?")"
        }
    }

    /// `PRAGMA data_version` (changes when another connection commits): apps poll it to reload.
    public func dataVersion() throws -> Int { try db.dataVersion() }

    /// Schema version of the open library.
    public var schemaVersion: Int { db.userVersion }

    // MARK: Row writers (every page/element mutation goes through these: capture + search index + touch)

    func insertPageRow(_ p: Page) throws {
        try db.run("""
            INSERT INTO pages (id, notebook_id, sort_key, paper_json, background_json, bookmarked, created_at, updated_at, deleted_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [p.id, p.notebookId, p.sortKey, CanonicalJSON.string(p.paper.json),
                  p.background == .none ? nil : CanonicalJSON.string(p.background.json),
                  p.bookmarked, p.createdAt, p.updatedAt, p.deletedAt])
        record(RowChange(table: .pages, id: p.id, before: nil, after: p.json))
        touch(notebook: p.notebookId)
    }

    func updatePageRow(_ p: Page, before: Page) throws {
        guard p != before else { return }
        try db.run("""
            UPDATE pages SET notebook_id = ?, sort_key = ?, paper_json = ?, background_json = ?, bookmarked = ?,
                created_at = ?, updated_at = ?, deleted_at = ? WHERE id = ?
            """, [p.notebookId, p.sortKey, CanonicalJSON.string(p.paper.json),
                  p.background == .none ? nil : CanonicalJSON.string(p.background.json),
                  p.bookmarked, p.createdAt, p.updatedAt, p.deletedAt, p.id])
        record(RowChange(table: .pages, id: p.id, before: before.json, after: p.json))
        touch(notebook: p.notebookId)
    }

    /// Hard delete (undo of a page creation, purge). Elements go with it (their deletions are recorded first).
    func deletePageRow(_ p: Page) throws {
        for e in try elements(pageId: p.id).reversed() { try deleteElementRow(e) }
        try db.run("DELETE FROM pages WHERE id = ?", [p.id])
        record(RowChange(table: .pages, id: p.id, before: p.json, after: nil))
        touch(notebook: p.notebookId)
    }

    func insertElementRow(_ e: Element) throws {
        let b = e.bounds
        try db.run("""
            INSERT INTO elements (id, page_id, kind, z_key, data_json, stroke_blob, min_x, min_y, max_x, max_y, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [e.id, e.pageId, e.kind.rawValue, e.zKey, CanonicalJSON.string(e.content.dataJSON), e.content.strokeBlob,
                  b.minX, b.minY, b.maxX, b.maxY, e.createdAt, e.updatedAt])
        record(RowChange(table: .elements, id: e.id, before: nil, after: e.json))
        try reindex(element: e)
        if let nb = try notebookId(ofPage: e.pageId) { touch(notebook: nb) }
    }

    func updateElementRow(_ e: Element, before: Element) throws {
        guard e != before else { return }
        let b = e.bounds
        try db.run("""
            UPDATE elements SET page_id = ?, kind = ?, z_key = ?, data_json = ?, stroke_blob = ?, min_x = ?, min_y = ?,
                max_x = ?, max_y = ?, created_at = ?, updated_at = ? WHERE id = ?
            """, [e.pageId, e.kind.rawValue, e.zKey, CanonicalJSON.string(e.content.dataJSON), e.content.strokeBlob,
                  b.minX, b.minY, b.maxX, b.maxY, e.createdAt, e.updatedAt, e.id])
        record(RowChange(table: .elements, id: e.id, before: before.json, after: e.json))
        try reindex(element: e)
        if let nb = try notebookId(ofPage: e.pageId) { touch(notebook: nb) }
        if before.pageId != e.pageId, let nb = try notebookId(ofPage: before.pageId) { touch(notebook: nb) }
    }

    func deleteElementRow(_ e: Element) throws {
        try db.run("DELETE FROM elements WHERE id = ?", [e.id])
        record(RowChange(table: .elements, id: e.id, before: e.json, after: nil))
        if let nb = try notebookId(ofPage: e.pageId) { touch(notebook: nb) }
    }

    /// Applies recorded changes (undo/redo): rows are set to `after` (inserted, updated or deleted).
    func apply(_ changes: [RowChange]) throws {
        for c in changes {
            switch c.table {
            case .pages:
                let current = try page(c.id)
                if let after = c.after {
                    let p = try Page(json: after)
                    guard try notebook(p.notebookId) != nil else {
                        throw LibretaError(.conflict, "La libreta de la página ya no existe")
                    }
                    if let current { try updatePageRow(p, before: current) } else { try insertPageRow(p) }
                } else if let current {
                    try deletePageRow(current)
                }
            case .elements:
                let current = try element(c.id)
                if let after = c.after {
                    let e = try Element(json: after)
                    guard try page(e.pageId) != nil else { throw LibretaError(.conflict, "La página del elemento ya no existe") }
                    if let current { try updateElementRow(e, before: current) } else { try insertElementRow(e) }
                } else if let current {
                    try deleteElementRow(current)
                }
            }
        }
    }

    /// Whether applying `changes` (undo/redo) would leave a notebook they touch without live pages, which the
    /// library never allows (`deletePages` refuses it). Simulated on the page ids, before anything is written.
    func leavesANotebookWithoutPages(_ changes: [RowChange]) throws -> Bool {
        var live: [String: Set<String>] = [:]
        func load(_ notebookId: String?) throws {
            guard let notebookId, live[notebookId] == nil else { return }
            live[notebookId] = Set(try db.query("SELECT id FROM pages WHERE notebook_id = ? AND deleted_at IS NULL",
                                                [notebookId]).compactMap { $0.string("id") })
        }
        for c in changes where c.table == .pages {
            try load(c.before?["notebookId"]?.stringValue)
            try load(c.after?["notebookId"]?.stringValue)
            try load(try notebookId(ofPage: c.id))
            for k in live.keys { live[k]!.remove(c.id) }
            if let after = c.after, let nb = after["notebookId"]?.stringValue, after["deletedAt"]?.isNull ?? true {
                live[nb]!.insert(c.id)
            }
        }
        return live.values.contains { $0.isEmpty }
    }

    /// Whether applying `changes` (an undo's inverse or a redo) would give a row a sort key another row of the same
    /// notebook (pages, live ones) or page (elements) holds by then: another session may have taken the key the op
    /// vacated (it moved a page into the gap). Ties would order pages by their random ids, differently after an
    /// export and import, and misplace later insertions; such an undo or redo is refused as a conflict (review
    /// round 5). Rows the changes themselves rewrite are judged by their final image.
    func reusesATakenKey(_ changes: [RowChange]) throws -> Bool {
        var final: [String: (RowChange.Table, JSONValue?)] = [:]
        var order: [String] = []
        for c in changes {
            let key = c.table.rawValue + ":" + c.id
            if final[key] == nil { order.append(key) }
            final[key] = (c.table, c.after)
        }
        var touchedPages = Set<String>(), touchedElements = Set<String>()
        for c in changes { if c.table == .pages { touchedPages.insert(c.id) } else { touchedElements.insert(c.id) } }
        var claimed = Set<String>()
        for key in order {
            guard let (table, image) = final[key], let image else { continue }
            switch table {
            case .pages:
                guard image["deletedAt"]?.isNull ?? true, let nb = image["notebookId"]?.stringValue,
                      let sortKey = image["sortKey"]?.stringValue else { continue }
                guard claimed.insert("p:\(nb):\(sortKey)").inserted else { return true }
                let holders = try db.query("SELECT id FROM pages WHERE notebook_id = ? AND sort_key = ? AND deleted_at IS NULL",
                                           [nb, sortKey]).compactMap { $0.string("id") }
                if holders.contains(where: { !touchedPages.contains($0) }) { return true }
            case .elements:
                guard let page = image["pageId"]?.stringValue, let zKey = image["zKey"]?.stringValue else { continue }
                guard claimed.insert("e:\(page):\(zKey)").inserted else { return true }
                let holders = try db.query("SELECT id FROM elements WHERE page_id = ? AND z_key = ?", [page, zKey])
                    .compactMap { $0.string("id") }
                if holders.contains(where: { !touchedElements.contains($0) }) { return true }
            }
        }
        return false
    }

    // MARK: Lookups shared by the library operations

    func notebookId(ofPage pageId: String) throws -> String? {
        try db.queryOne("SELECT notebook_id FROM pages WHERE id = ?", [pageId])?.string("notebook_id")
    }
}

// MARK: - Row decoding

let folderColumns = "id, parent_id, title, sort_key, created_at, updated_at, deleted_at"
let notebookColumns = "id, folder_id, title, cover_json, default_paper_json, favorite, sort_key, created_at, updated_at, opened_at, deleted_at, last_page_id"
let pageColumns = "id, notebook_id, sort_key, paper_json, background_json, bookmarked, created_at, updated_at, deleted_at"
let elementColumns = "id, page_id, kind, z_key, data_json, stroke_blob, min_x, min_y, max_x, max_y, created_at, updated_at"
let assetColumns = "id, mime, byte_size, width, height, page_count, created_at"

extension Folder {
    init(row: SQLRow) {
        self.init(id: row.string("id") ?? "", parentId: row.string("parent_id"), title: row.string("title") ?? "",
                  sortKey: row.string("sort_key") ?? "a0", createdAt: row.int64("created_at") ?? 0,
                  updatedAt: row.int64("updated_at") ?? 0, deletedAt: row.int64("deleted_at"))
    }
}

extension Notebook {
    init(row: SQLRow) throws {
        let cover = try CoverSpec(json: JSONValue.parse(row.string("cover_json") ?? "null"))
        let paper = try PaperSpec(json: JSONValue.parse(row.string("default_paper_json") ?? "null"))
        self.init(id: row.string("id") ?? "", folderId: row.string("folder_id"), title: row.string("title") ?? "",
                  cover: cover, defaultPaper: paper, favorite: row.bool("favorite"), sortKey: row.string("sort_key") ?? "a0",
                  createdAt: row.int64("created_at") ?? 0, updatedAt: row.int64("updated_at") ?? 0,
                  openedAt: row.int64("opened_at"), deletedAt: row.int64("deleted_at"), lastPageId: row.string("last_page_id"))
    }
}

extension Page {
    init(row: SQLRow) throws {
        let paper = try PaperSpec(json: JSONValue.parse(row.string("paper_json") ?? "null"))
        let bg = try PageBackground(json: row.string("background_json").map { try JSONValue.parse($0) })
        self.init(id: row.string("id") ?? "", notebookId: row.string("notebook_id") ?? "", sortKey: row.string("sort_key") ?? "a0",
                  paper: paper, background: bg, bookmarked: row.bool("bookmarked"), createdAt: row.int64("created_at") ?? 0,
                  updatedAt: row.int64("updated_at") ?? 0, deletedAt: row.int64("deleted_at"))
    }
}

extension Element {
    init(row: SQLRow) throws {
        guard let kind = ElementKind(rawValue: row.string("kind") ?? "") else {
            throw LibretaError(.database, "Elemento con tipo desconocido")
        }
        let content = try ElementContent(kind: kind, data: JSONValue.parse(row.string("data_json") ?? "null"),
                                         strokeBlob: row.blob("stroke_blob"))
        let bounds = Rect(minX: row.double("min_x") ?? 0, minY: row.double("min_y") ?? 0,
                          maxX: row.double("max_x") ?? 0, maxY: row.double("max_y") ?? 0)
        self.init(id: row.string("id") ?? "", pageId: row.string("page_id") ?? "", zKey: row.string("z_key") ?? "a0",
                  content: content, bounds: bounds, createdAt: row.int64("created_at") ?? 0, updatedAt: row.int64("updated_at") ?? 0)
    }
}

extension Asset {
    init(row: SQLRow) {
        self.init(id: row.string("id") ?? "", mime: row.string("mime") ?? "application/octet-stream",
                  byteSize: row.int("byte_size") ?? 0, width: row.int("width"), height: row.int("height"),
                  pageCount: row.int("page_count"), createdAt: row.int64("created_at") ?? 0)
    }
}
