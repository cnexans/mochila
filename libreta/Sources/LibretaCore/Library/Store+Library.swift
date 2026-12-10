import Foundation

// Library operations on folders and notebooks (docs/SPEC.md "UI · Library"). Each public method is one transaction.
// Library operations are not part of the editor's undo (OperationLog covers pages and elements).

extension LibretaStore {
    // MARK: - Folders: reading

    public func folder(_ id: String) throws -> Folder? {
        try db.queryOne("SELECT \(folderColumns) FROM folders WHERE id = ?", [id]).map(Folder.init(row:))
    }

    public func requireFolder(_ id: String) throws -> Folder {
        guard let f = try folder(id) else { throw LibretaError.notFound("la carpeta", id) }
        return f
    }

    /// Live (not trashed) folders directly under `parentId` (nil = root), by manual order.
    public func folders(parentId: String?) throws -> [Folder] {
        try db.query("""
            SELECT \(folderColumns) FROM folders WHERE parent_id IS ? AND deleted_at IS NULL ORDER BY sort_key, id
            """, [parentId]).map(Folder.init(row:))
    }

    /// Every live folder (tree building), by parent then manual order.
    public func allFolders() throws -> [Folder] {
        try db.query("SELECT \(folderColumns) FROM folders WHERE deleted_at IS NULL ORDER BY parent_id, sort_key, id")
            .map(Folder.init(row:))
    }

    /// Ids of `id` and every folder below it (any state).
    func folderSubtree(_ id: String) throws -> [String] {
        try db.query("""
            WITH RECURSIVE sub(id) AS (SELECT ? UNION ALL SELECT f.id FROM folders f JOIN sub ON f.parent_id = sub.id)
            SELECT id FROM sub
            """, [id]).compactMap { $0.string("id") }
    }

    private func liveFolder(_ id: String?) throws -> Folder? {
        guard let id else { return nil }
        let f = try requireFolder(id)
        guard f.deletedAt == nil else { throw LibretaError(.invalid, "La carpeta «\(f.title)» está en la Papelera") }
        return f
    }

    private func lastSortKey(_ sql: String, _ args: [SQLBindable]) throws -> String? {
        try db.queryOne(sql, args)?.string("k")
    }

    // MARK: - Folders: writing

    /// Creates a folder under `parentId` (nil = root), last in manual order. Empty titles become "Carpeta sin título".
    @discardableResult
    public func createFolder(title: String, parentId: String? = nil) throws -> Folder {
        try write {
            _ = try liveFolder(parentId)
            let last = try lastSortKey("SELECT MAX(sort_key) AS k FROM folders WHERE parent_id IS ?", [parentId])
            let t = now()
            let f = Folder(id: IDGenerator.make(), parentId: parentId, title: Titles.forCreation(title, fallback: Titles.untitledFolder),
                           sortKey: try SortKey.between(last, nil), createdAt: t, updatedAt: t)
            try db.run("INSERT INTO folders (\(folderColumns)) VALUES (?, ?, ?, ?, ?, ?, ?)",
                       [f.id, f.parentId, f.title, f.sortKey, f.createdAt, f.updatedAt, f.deletedAt])
            return f
        }
    }

    @discardableResult
    public func renameFolder(_ id: String, title: String) throws -> Folder {
        try write {
            var f = try requireFolder(id)
            f.title = try Titles.forRename(title)
            f.updatedAt = now()
            try db.run("UPDATE folders SET title = ?, updated_at = ? WHERE id = ?", [f.title, f.updatedAt, id])
            return f
        }
    }

    /// Moves a folder under `parentId` (nil = root), last in manual order. Moving into itself or a descendant is
    /// `invalid`.
    @discardableResult
    public func moveFolder(_ id: String, to parentId: String?) throws -> Folder {
        try write {
            var f = try requireFolder(id)
            if let parentId {
                _ = try liveFolder(parentId)
                if try folderSubtree(id).contains(parentId) {
                    throw LibretaError(.invalid, "No se puede mover una carpeta dentro de sí misma")
                }
            }
            if f.parentId == parentId { return f }
            let last = try lastSortKey("SELECT MAX(sort_key) AS k FROM folders WHERE parent_id IS ?", [parentId])
            f.parentId = parentId
            f.sortKey = try SortKey.between(last, nil)
            f.updatedAt = now()
            try db.run("UPDATE folders SET parent_id = ?, sort_key = ?, updated_at = ? WHERE id = ?",
                       [f.parentId, f.sortKey, f.updatedAt, id])
            return f
        }
    }

    // MARK: - Notebooks: reading

    public func notebook(_ id: String) throws -> Notebook? {
        try db.queryOne("SELECT \(notebookColumns) FROM notebooks WHERE id = ?", [id]).map(Notebook.init(row:))
    }

    public func requireNotebook(_ id: String) throws -> Notebook {
        guard let n = try notebook(id) else { throw LibretaError.notFound("la libreta", id) }
        return n
    }

    /// Notebooks of the library sidebar sections, with page counts and first pages (cover previews).
    public func notebooks(_ filter: NotebookFilter = .all, sort: NotebookSort = .modified) throws -> [NotebookSummary] {
        try read {
            var rows: [Notebook]
            switch filter {
            case .all:
                rows = try db.query("SELECT \(notebookColumns) FROM notebooks WHERE deleted_at IS NULL").map(Notebook.init(row:))
            case .folder(let f):
                rows = try db.query("SELECT \(notebookColumns) FROM notebooks WHERE folder_id IS ? AND deleted_at IS NULL", [f])
                    .map(Notebook.init(row:))
            case .favorites:
                rows = try db.query("SELECT \(notebookColumns) FROM notebooks WHERE favorite = 1 AND deleted_at IS NULL")
                    .map(Notebook.init(row:))
            case .recent(let limit):
                rows = try db.query("""
                    SELECT \(notebookColumns) FROM notebooks WHERE opened_at IS NOT NULL AND deleted_at IS NULL
                    ORDER BY opened_at DESC, id LIMIT ?
                    """, [max(0, limit)]).map(Notebook.init(row:))
            case .trash:
                rows = try db.query("SELECT \(notebookColumns) FROM notebooks WHERE deleted_at IS NOT NULL ORDER BY deleted_at DESC, id")
                    .map(Notebook.init(row:))
            }
            switch filter {
            case .recent, .trash: break
            default: rows = Self.sorted(rows, by: sort)
            }
            return try rows.map { n in
                let first = try db.queryOne("""
                    SELECT \(pageColumns) FROM pages WHERE notebook_id = ? AND deleted_at IS NULL ORDER BY sort_key, id LIMIT 1
                    """, [n.id]).map(Page.init(row:))
                let count = try db.scalarInt("SELECT COUNT(*) FROM pages WHERE notebook_id = ? AND deleted_at IS NULL", [n.id])
                return NotebookSummary(notebook: n, pageCount: count, firstPage: first)
            }
        }
    }

    static func sorted(_ rows: [Notebook], by sort: NotebookSort) -> [Notebook] {
        switch sort {
        // Ties are broken deterministically (newest first, then id bytes) so both cores list the same order.
        case .modified:
            return rows.sorted { a, b in
                if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
                if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
                return a.id.utf8.lexicographicallyPrecedes(b.id.utf8)
            }
        case .created:
            return rows.sorted { a, b in
                if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
                return a.id.utf8.lexicographicallyPrecedes(b.id.utf8)
            }
        case .name:
            return rows.sorted { Titles.nameOrder(($0.title, $0.createdAt, $0.id), ($1.title, $1.createdAt, $1.id)) }
        case .manual:
            return rows.sorted { a, b in
                if a.sortKey != b.sortKey { return a.sortKey.utf8.lexicographicallyPrecedes(b.sortKey.utf8) }
                return a.id.utf8.lexicographicallyPrecedes(b.id.utf8)
            }
        }
    }

    // MARK: - Notebooks: writing

    /// Creates a notebook (last in manual order of its folder) with one first page of `paper`.
    @discardableResult
    public func createNotebook(title: String, folderId: String? = nil, cover: CoverSpec = .default,
                               paper: PaperSpec = .default) throws -> Notebook {
        try write {
            _ = try liveFolder(folderId)
            try validate(cover: cover)
            let paper = try PaperSpec(json: paper.json)
            let last = try lastSortKey("SELECT MAX(sort_key) AS k FROM notebooks WHERE folder_id IS ?", [folderId])
            let t = now()
            let n = Notebook(id: IDGenerator.make(), folderId: folderId,
                             title: Titles.forCreation(title, fallback: Titles.untitledNotebook), cover: cover,
                             defaultPaper: paper, favorite: false, sortKey: try SortKey.between(last, nil),
                             createdAt: t, updatedAt: t, openedAt: nil, deletedAt: nil, lastPageId: nil)
            try insertNotebookRow(n)
            let page = Page(id: IDGenerator.make(), notebookId: n.id, sortKey: try SortKey.between(nil, nil), paper: paper,
                            createdAt: t, updatedAt: t)
            try insertPageRow(page)
            return n
        }
    }

    func insertNotebookRow(_ n: Notebook) throws {
        try db.run("INSERT INTO notebooks (\(notebookColumns)) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                   [n.id, n.folderId, n.title, CanonicalJSON.string(n.cover.json), CanonicalJSON.string(n.defaultPaper.json),
                    n.favorite, n.sortKey, n.createdAt, n.updatedAt, n.openedAt, n.deletedAt, n.lastPageId])
        try reindex(notebook: n)
    }

    func validate(cover: CoverSpec) throws {
        try cover.validate()
        if let a = cover.imageAssetId {
            guard let found = try asset(a) else { throw LibretaError(.invalid, "La imagen de la portada no está en la biblioteca") }
            guard found.mime.hasPrefix("image/") else { throw LibretaError(.invalid, "La portada no es una imagen") }
        }
    }

    private func updateNotebook(_ id: String, _ change: (inout Notebook) throws -> Void) throws -> Notebook {
        try write {
            var n = try requireNotebook(id)
            try change(&n)
            n.updatedAt = now()
            try db.run("""
                UPDATE notebooks SET folder_id = ?, title = ?, cover_json = ?, default_paper_json = ?, favorite = ?,
                    sort_key = ?, updated_at = ? WHERE id = ?
                """, [n.folderId, n.title, CanonicalJSON.string(n.cover.json), CanonicalJSON.string(n.defaultPaper.json),
                      n.favorite, n.sortKey, n.updatedAt, id])
            try reindex(notebook: n)
            return n
        }
    }

    @discardableResult
    public func renameNotebook(_ id: String, title: String) throws -> Notebook {
        let t = try Titles.forRename(title)
        return try updateNotebook(id) { $0.title = t }
    }

    @discardableResult
    public func setCover(_ id: String, cover: CoverSpec) throws -> Notebook {
        try write {
            try validate(cover: cover)
            return try updateNotebook(id) { $0.cover = cover }
        }
    }

    /// Paper of pages added from now on (existing pages keep theirs: see `setPaper`).
    @discardableResult
    public func setDefaultPaper(_ id: String, paper: PaperSpec) throws -> Notebook {
        let p = try PaperSpec(json: paper.json)
        return try updateNotebook(id) { $0.defaultPaper = p }
    }

    @discardableResult
    public func setFavorite(_ id: String, _ favorite: Bool) throws -> Notebook {
        try updateNotebook(id) { $0.favorite = favorite }
    }

    /// Moves a notebook into `folderId` (nil = root), last in manual order.
    @discardableResult
    public func moveNotebook(_ id: String, to folderId: String?) throws -> Notebook {
        try write {
            _ = try liveFolder(folderId)
            let current = try requireNotebook(id)
            if current.folderId == folderId { return current }
            let last = try lastSortKey("SELECT MAX(sort_key) AS k FROM notebooks WHERE folder_id IS ?", [folderId])
            let key = try SortKey.between(last, nil)
            return try updateNotebook(id) { $0.folderId = folderId; $0.sortKey = key }
        }
    }

    /// Records that the editor opened the notebook at `pageId` ("Recientes", reopen position). Does not change
    /// `updatedAt`.
    public func markOpened(_ id: String, pageId: String? = nil) throws {
        try write {
            _ = try requireNotebook(id)
            if let pageId {
                guard try notebookId(ofPage: pageId) == id else { throw LibretaError.notFound("la página", pageId) }
            }
            try db.run("UPDATE notebooks SET opened_at = ?, last_page_id = COALESCE(?, last_page_id) WHERE id = ?",
                       [now(), pageId, id])
        }
    }

    /// Deep copy (live pages and their elements, new ids) titled "<title> (copia)", right after the original in
    /// manual order, not favorite, never opened.
    @discardableResult
    public func duplicateNotebook(_ id: String) throws -> Notebook {
        try write {
            let src = try requireNotebook(id)
            let next = try lastSortKey("SELECT MIN(sort_key) AS k FROM notebooks WHERE folder_id IS ? AND sort_key > ?",
                                       [src.folderId, src.sortKey])
            let t = now()
            var title = src.title + Titles.copySuffix
            if title.unicodeScalars.count > Limits.maxTitleLength { title = Titles.sanitize(title) ?? src.title }
            let copy = Notebook(id: IDGenerator.make(), folderId: src.folderId, title: title, cover: src.cover,
                                defaultPaper: src.defaultPaper, favorite: false, sortKey: try SortKey.between(src.sortKey, next),
                                createdAt: t, updatedAt: t, openedAt: nil, deletedAt: nil, lastPageId: nil)
            try insertNotebookRow(copy)
            for p in try pages(notebookId: id) {
                try copyPage(p, into: copy.id, sortKey: p.sortKey, at: t)
            }
            return copy
        }
    }

    /// Copies a page and its elements (new ids, same z keys) and its PDF text index.
    @discardableResult
    func copyPage(_ p: Page, into notebookId: String, sortKey: String, at t: Int64) throws -> Page {
        let np = Page(id: IDGenerator.make(), notebookId: notebookId, sortKey: sortKey, paper: p.paper, background: p.background,
                      bookmarked: p.bookmarked, createdAt: t, updatedAt: t)
        try insertPageRow(np)
        for e in try elements(pageId: p.id) {
            try insertElementRow(Element(id: IDGenerator.make(), pageId: np.id, zKey: e.zKey, content: e.content.keepingGrain(of: e.id),
                                         bounds: e.bounds, createdAt: t, updatedAt: t))
        }
        if let text = try pageText(p.id) { try setPageText(np.id, text: text) }
        return np
    }
}
