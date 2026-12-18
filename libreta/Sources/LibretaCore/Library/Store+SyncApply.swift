import Foundation

/// A received notebook in native IDs (the adapter translated logical UUIDs), validated and written by
/// `syncApplyNotebook`. `notebook.favorite`, `openedAt`, `lastPageId` and `deletedAt` are ignored: they stay local.
@_spi(Sync) public struct SyncNotebookImage: Sendable {
    public var notebook: Notebook
    /// Every live page of the notebook, in any order.
    public var pages: [Page]
    /// Every element of those pages.
    public var elements: [Element]

    public init(notebook: Notebook, pages: [Page], elements: [Element]) {
        self.notebook = notebook
        self.pages = pages
        self.elements = elements
    }
}

/// An asset a revision needs that may not be in the library yet: a verified private file (sync staging).
@_spi(Sync) public struct SyncIncomingAsset: Sendable {
    public var id: String
    public var mime: String
    public var file: URL

    public init(id: String, mime: String, file: URL) {
        self.id = id
        self.mime = mime
        self.file = file
    }
}

/// Validated apply of received sync revisions (docs/2026/12-15-sincronizacion-local M12). Every call joins the
/// caller's write (so data, engine mappings, history and receipt commit together) and writes nothing on failure.
/// Errors are `invalid` with a Spanish message, mapped to INVALID_OBJECT by the adapter.
extension LibretaStore {
    /// Private staging directory for incoming sync objects: same volume as the assets (rename, not copy), outside the
    /// one-day `tmp/` sweep.
    @_spi(Sync) public var syncStagingURL: URL { location.root.appendingPathComponent("sync-staging", isDirectory: true) }

    /// Removes staged files that no pending transfer keeps (called on start).
    @_spi(Sync) public func syncCleanStaging(keeping: Set<String>) throws {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: syncStagingURL.path) else { return }
        for n in names where !keeping.contains(n) { try? fm.removeItem(at: syncStagingURL.appendingPathComponent(n)) }
    }

    // MARK: Pins (GC)

    /// Creates the adapter's pin table (on enable, never at migration: Lecturas stores never get it).
    @_spi(Sync) public func syncCreateAdapterTables() throws {
        try write {
            try db.exec("""
                CREATE TABLE IF NOT EXISTS libreta_sync_pins (
                    asset_id TEXT NOT NULL,
                    reason TEXT NOT NULL,
                    PRIMARY KEY (asset_id, reason)
                )
                """)
        }
    }

    var hasSyncPins: Bool {
        (try? db.queryOne("SELECT 1 AS x FROM sqlite_master WHERE type = 'table' AND name = 'libreta_sync_pins'")) != nil
    }

    /// Keeps assets from `collectGarbage` while a staged transfer, review input or retained deletion needs them.
    @_spi(Sync) public func syncPinAssets(_ ids: [String], reason: String) throws {
        try syncCreateAdapterTables()
        try write {
            for id in ids { try db.run("INSERT OR IGNORE INTO libreta_sync_pins (asset_id, reason) VALUES (?, ?)", [id, reason]) }
        }
    }

    @_spi(Sync) public func syncUnpinAssets(reason: String) throws {
        guard hasSyncPins else { return }
        try write { _ = try db.run("DELETE FROM libreta_sync_pins WHERE reason = ?", [reason]) }
    }

    func syncPinnedAssetIds() throws -> Set<String> {
        guard hasSyncPins else { return [] }
        return Set(try db.query("SELECT asset_id FROM libreta_sync_pins").compactMap { $0.string("asset_id") })
    }

    // MARK: Assets

    /// Stores incoming assets (hash and carried-image rules checked like `importNotebook`), inside the caller's
    /// write. The staged file stays where it is: a hard link to it (a copy where linking fails) moves into the
    /// library, so a later refusal in the same write (or the engine's commit failing) rolls back the rows and leaves
    /// the staged file for a retry in the same session; the engine removes it after the commit. A rollback leaves an
    /// asset file without a row, which `collectGarbage` removes later (or a retry adopts).
    @_spi(Sync) public func syncStoreIncomingAssets(_ assets: [SyncIncomingAsset]) throws {
        try write {
            for a in assets where try asset(a.id) == nil {
                guard IDGenerator.isAssetID(a.id) else { throw LibretaError(.invalid, "Recurso con un id no válido") }
                guard let data = try? Data(contentsOf: a.file, options: .alwaysMapped), AssetInspector.sha256(data) == a.id else {
                    throw LibretaError(.invalid, "Un recurso recibido no coincide con su sha256")
                }
                var width: Int?, height: Int?, pageCount: Int?
                if a.mime == "application/pdf" {
                    guard let n = AssetInspector.pdfPageCount(ofFile: a.file) else { throw LibretaError(.invalid, "Un PDF recibido no se puede abrir") }
                    pageCount = n
                } else if a.mime.hasPrefix("image/") {
                    let size = try LibretaArchive.checkCarriedImage(file: a.file, mime: a.mime)
                    width = size.width
                    height = size.height
                } else {
                    throw LibretaError(.invalid, "Un recurso recibido no es una imagen ni un PDF")
                }
                let fm = FileManager.default
                let link = a.file.deletingLastPathComponent().appendingPathComponent(".apply-\(UUID().uuidString)")
                defer { try? fm.removeItem(at: link) } // gone once moved; only a failed move leaves it
                do {
                    do { try fm.linkItem(at: a.file, to: link) } catch { try fm.copyItem(at: a.file, to: link) }
                } catch {
                    throw LibretaError(.io, "No se puede guardar el recurso: \(error.localizedDescription)")
                }
                _ = try storeAsset(movingFile: link, id: a.id, mime: a.mime, width: width, height: height, pageCount: pageCount)
            }
        }
    }

    // MARK: Notebooks

    /// Writes `image` over the local notebook of the same id (or creates it): rows through the page and element row
    /// writers (search, operation-log conflicts), live pages missing from the image are trashed, the remote
    /// `updatedAt` is kept. Returns the ids of new pages with a PDF background (their search text is reindexed).
    @_spi(Sync) public func syncApplyNotebook(_ image: SyncNotebookImage) throws {
        try write {
            try syncValidate(image)
            let n = image.notebook
            if let local = try notebook(n.id) {
                try db.run("""
                    UPDATE notebooks SET folder_id = ?, title = ?, cover_json = ?, default_paper_json = ?, sort_key = ?,
                        created_at = ?, updated_at = ?, deleted_at = NULL WHERE id = ?
                    """, [n.folderId, n.title, CanonicalJSON.string(n.cover.json), CanonicalJSON.string(n.defaultPaper.json),
                          n.sortKey, n.createdAt, n.updatedAt, local.id])
            } else {
                try db.run("""
                    INSERT INTO notebooks (id, folder_id, title, cover_json, default_paper_json, favorite, sort_key, created_at,
                        updated_at, opened_at, deleted_at, last_page_id) VALUES (?, ?, ?, ?, ?, 0, ?, ?, ?, NULL, NULL, NULL)
                    """, [n.id, n.folderId, n.title, CanonicalJSON.string(n.cover.json), CanonicalJSON.string(n.defaultPaper.json),
                          n.sortKey, n.createdAt, n.updatedAt])
            }
            try reindex(notebook: try requireNotebook(n.id))
            var newPDFPages = false
            let wanted = Set(image.pages.map(\.id))
            for var p in image.pages {
                p.notebookId = n.id
                p.deletedAt = nil
                if let before = try page(p.id) {
                    if case .pdf = p.background, p.background != before.background { newPDFPages = true }
                    try updatePageRow(p, before: before)
                } else {
                    if case .pdf = p.background { newPDFPages = true }
                    try insertPageRow(p)
                }
            }
            // A remote page removal trashes the local page (recoverable).
            let t = now()
            for p in try pages(notebookId: n.id) where !wanted.contains(p.id) {
                var trashed = p
                trashed.deletedAt = t
                try updatePageRow(trashed, before: p)
            }
            let keep = Set(image.elements.map(\.id))
            for e in image.elements {
                if let before = try element(e.id) {
                    try updateElementRow(e, before: before)
                } else {
                    try insertElementRow(e)
                }
            }
            for pid in wanted {
                for e in try elements(pageId: pid) where !keep.contains(e.id) { try deleteElementRow(e) }
            }
            if newPDFPages { try reindexPDFText(notebookId: n.id) }
            untouch(notebook: n.id)
        }
    }

    private func syncValidate(_ image: SyncNotebookImage) throws {
        let n = image.notebook
        guard IDGenerator.isID(n.id) else { throw LibretaError(.invalid, "Libreta recibida con un id no válido") }
        guard !image.pages.isEmpty else { throw LibretaError(.invalid, "Una libreta necesita al menos una página") }
        guard SortKey.isValid(n.sortKey) else { throw LibretaError(.invalid, "Clave de orden no válida: \(n.sortKey)") }
        if let f = n.folderId, try folder(f).map({ $0.deletedAt == nil }) != true {
            throw LibretaError(.invalid, "La carpeta de la libreta recibida no existe o está en la Papelera")
        }
        if let a = n.cover.imageAssetId, try asset(a) == nil { throw LibretaError(.invalid, "La portada recibida no está en la biblioteca") }
        var pageIds = Set<String>()
        for p in image.pages {
            guard IDGenerator.isID(p.id), pageIds.insert(p.id).inserted else { throw LibretaError(.invalid, "Página recibida con un id no válido") }
            guard SortKey.isValid(p.sortKey) else { throw LibretaError(.invalid, "Clave de orden no válida: \(p.sortKey)") }
            if let other = try page(p.id), other.notebookId != n.id {
                throw LibretaError(.invalid, "Una página recibida pertenece a otra libreta")
            }
            try validateBackground(p.background)
        }
        var elementIds = Set<String>()
        for e in image.elements {
            guard IDGenerator.isID(e.id), elementIds.insert(e.id).inserted else { throw LibretaError(.invalid, "Elemento recibido con un id no válido") }
            guard pageIds.contains(e.pageId) else { throw LibretaError(.invalid, "Un elemento recibido no tiene su página") }
            guard SortKey.isValid(e.zKey) else { throw LibretaError(.invalid, "Clave de orden no válida: \(e.zKey)") }
            if let a = e.content.assetId {
                guard let asset = try asset(a), asset.mime.hasPrefix("image/") else {
                    throw LibretaError(.invalid, "Una imagen recibida no está en la biblioteca")
                }
            }
            if let other = try element(e.id), try notebookId(ofPage: other.pageId) != n.id {
                throw LibretaError(.invalid, "Un elemento recibido pertenece a otra libreta")
            }
        }
    }

    // MARK: Folders

    /// Creates or updates a folder from a received root (title, parent). New folders go last among their siblings;
    /// a parent that would make a cycle, or that does not exist, is refused.
    @_spi(Sync) public func syncApplyFolder(id: String, title: String, parentId: String?) throws {
        try write {
            guard IDGenerator.isID(id) else { throw LibretaError(.invalid, "Carpeta recibida con un id no válido") }
            if let parentId {
                guard let p = try folder(parentId), p.deletedAt == nil else {
                    throw LibretaError(.invalid, "La carpeta padre recibida no existe o está en la Papelera")
                }
                if try parentId == id || folderSubtree(id).contains(parentId) {
                    throw LibretaError(.invalid, "Mover la carpeta recibida haría un ciclo")
                }
            }
            let t = now()
            let title = Titles.forCreation(title, fallback: Titles.untitledFolder)
            if let local = try folder(id) {
                guard local.title != title || local.parentId != parentId || local.deletedAt != nil else { return }
                var sortKey = local.sortKey
                if local.parentId != parentId {
                    let last = try db.queryOne("SELECT MAX(sort_key) AS k FROM folders WHERE parent_id IS ?", [parentId])?.string("k")
                    sortKey = try SortKey.between(last, nil)
                }
                try db.run("UPDATE folders SET title = ?, parent_id = ?, sort_key = ?, updated_at = ?, deleted_at = NULL WHERE id = ?",
                           [title, parentId, sortKey, t, id])
            } else {
                let last = try db.queryOne("SELECT MAX(sort_key) AS k FROM folders WHERE parent_id IS ?", [parentId])?.string("k")
                try db.run("""
                    INSERT INTO folders (id, parent_id, title, sort_key, created_at, updated_at, deleted_at)
                    VALUES (?, ?, ?, ?, ?, ?, NULL)
                    """, [id, parentId, title, try SortKey.between(last, nil), t, t])
            }
        }
    }
}

extension SyncNotebookImage {
    /// Decodes received payloads whose IDs the adapter already translated to native ones, with the same readers as
    /// `importNotebook` (`Page(json:)`, `Element(json:)`, cover and paper validation). Unexpected or missing fields are
    /// `invalid`.
    @_spi(Sync) public static func decode(notebook: JSONValue, pages: [JSONValue], elements: [JSONValue]) throws -> SyncNotebookImage {
        try exactKeys(notebook, ["id", "title", "cover", "defaultPaper", "createdAt", "updatedAt", "sortKey", "folderId"], "libreta")
        let r = try JSONReader(notebook, "libreta")
        let n = Notebook(id: try r.string("id"), folderId: try r.optionalString("folderId"), title: try r.string("title"),
                         cover: try CoverSpec(json: r.value("cover")), defaultPaper: try PaperSpec(json: r.value("defaultPaper")),
                         favorite: false, sortKey: try r.string("sortKey"), createdAt: try r.int64("createdAt"),
                         updatedAt: try r.int64("updatedAt"), openedAt: nil, deletedAt: nil, lastPageId: nil)
        let ps = try pages.map { j -> Page in
            try exactKeys(j, ["id", "notebookId", "sortKey", "paper", "background", "bookmarked", "createdAt", "updatedAt"], "página")
            return try Page(json: j)
        }
        let es = try elements.map { j -> Element in
            let keys: Set<String> = ["id", "pageId", "kind", "zKey", "data", "createdAt", "updatedAt", "stroke"]
            guard let o = j.objectValue, Set(o.keys).isSubset(of: keys) else { throw LibretaError(.invalid, "elemento: campos no válidos") }
            return try Element(json: j)
        }
        return SyncNotebookImage(notebook: n, pages: ps, elements: es)
    }

    static func exactKeys(_ j: JSONValue, _ keys: Set<String>, _ what: String) throws {
        guard let o = j.objectValue, Set(o.keys) == keys else { throw LibretaError(.invalid, "\(what): campos no válidos") }
    }
}

extension LibretaStore {
    /// Whether the asset row exists (the file is verified when it was stored).
    @_spi(Sync) public func syncHasAsset(_ id: String) -> Bool { ((try? asset(id)) ?? nil) != nil }
}

extension LibretaStore {
    /// The library connection, for the engine's `SyncSQL` bridge (LibretaSync `LibretaSyncSQL`): engine rows commit in
    /// the same transaction as the library's rows.
    @_spi(Sync) public var syncDatabase: SQLiteDatabase { db }
}
