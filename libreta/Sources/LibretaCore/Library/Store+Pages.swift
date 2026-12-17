import Foundation

/// Where pages go in a notebook.
public enum PagePosition: Hashable, Sendable {
    case start
    case end
    /// Right after this page.
    case after(String)
    /// Right before this page.
    case before(String)
}

/// A paper change for some or all pages: nil fields are kept (docs/SPEC.md: changing paper never moves content).
public struct PaperChange: Hashable, Sendable {
    public var template: PaperTemplate?
    public var color: PaperColor?
    public var size: PaperSize?
    public var orientation: PaperOrientation?
    public var margin: Bool?

    public init(template: PaperTemplate? = nil, color: PaperColor? = nil, size: PaperSize? = nil,
                orientation: PaperOrientation? = nil, margin: Bool? = nil) {
        self.template = template; self.color = color; self.size = size; self.orientation = orientation; self.margin = margin
    }

    /// Every field of `paper` (the page becomes exactly that paper, size included).
    public init(_ paper: PaperSpec) {
        self.init(template: paper.template, color: paper.color, size: paper.size, orientation: paper.orientation, margin: paper.margin)
    }

    /// Applies the change. Pages with a PDF/image background keep their size and orientation (the background
    /// defines them).
    public func applied(to page: Page) -> PaperSpec {
        if page.background != .none {
            return page.paper.with(template: template, color: color, margin: margin)
        }
        if size == .custom { return page.paper.with(template: template, color: color, orientation: orientation, margin: margin) }
        return page.paper.with(template: template, color: color, size: size, orientation: orientation, margin: margin)
    }
}

// Page operations (docs/SPEC.md "Editor": add, duplicate, delete, reorder, bookmark, change paper for page /
// selection / all). Called directly they are plain transactions; through `OperationLog` they become undo steps.
extension LibretaStore {
    // MARK: Reading

    public func page(_ id: String) throws -> Page? {
        try db.queryOne("SELECT \(pageColumns) FROM pages WHERE id = ?", [id]).map(Page.init(row:))
    }

    public func requirePage(_ id: String) throws -> Page {
        guard let p = try page(id) else { throw LibretaError.notFound("la página", id) }
        return p
    }

    /// Pages in order (live ones only unless `includeDeleted`).
    public func pages(notebookId: String, includeDeleted: Bool = false) throws -> [Page] {
        try db.query("""
            SELECT \(pageColumns) FROM pages WHERE notebook_id = ? \(includeDeleted ? "" : "AND deleted_at IS NULL")
            ORDER BY sort_key, id
            """, [notebookId]).map(Page.init(row:))
    }

    /// Live page count.
    public func pageCount(notebookId: String) throws -> Int {
        try db.scalarInt("SELECT COUNT(*) FROM pages WHERE notebook_id = ? AND deleted_at IS NULL", [notebookId])
    }

    /// 1-based position of a live page among the live pages of its notebook ("Página n de N"); nil when trashed.
    public func pageNumber(_ pageId: String) throws -> Int? {
        let p = try requirePage(pageId)
        guard p.deletedAt == nil else { return nil }
        return try db.scalarInt("""
            SELECT COUNT(*) FROM pages WHERE notebook_id = ? AND deleted_at IS NULL AND (sort_key < ? OR (sort_key = ? AND id <= ?))
            """, [p.notebookId, p.sortKey, p.sortKey, p.id])
    }

    /// The live page at 1-based `number`.
    public func page(notebookId: String, number: Int) throws -> Page? {
        guard number >= 1 else { return nil }
        return try db.queryOne("""
            SELECT \(pageColumns) FROM pages WHERE notebook_id = ? AND deleted_at IS NULL ORDER BY sort_key, id LIMIT 1 OFFSET ?
            """, [notebookId, number - 1]).map(Page.init(row:))
    }

    // MARK: Sort keys

    /// `count` sort keys for pages inserted at `position` (keys are unique among all pages, trashed ones included,
    /// so a restored page returns to its place). Pages in `excluding` are ignored (pages being moved).
    func pageKeys(notebookId: String, position: PagePosition, count: Int, excluding: Set<String> = []) throws -> [String] {
        let all = try db.query("SELECT id, sort_key FROM pages WHERE notebook_id = ? ORDER BY sort_key, id", [notebookId])
            .compactMap { r -> (String, String)? in
                guard let id = r.string("id"), let k = r.string("sort_key"), !excluding.contains(id) else { return nil }
                return (id, k)
            }
        // Live pages decide the visible position; neighbors come from all pages.
        func keyIndex(of id: String) throws -> Int {
            guard let i = all.firstIndex(where: { $0.0 == id }) else {
                throw LibretaError.notFound("la página de referencia", id)
            }
            let p = try requirePage(id)
            guard p.notebookId == notebookId else { throw LibretaError(.invalid, "La página de referencia es de otra libreta") }
            return i
        }
        let lower: String?, upper: String?
        switch position {
        case .start:
            lower = nil; upper = all.first?.1
        case .end:
            lower = all.last?.1; upper = nil
        case .after(let id):
            let i = try keyIndex(of: id)
            lower = all[i].1; upper = i + 1 < all.count ? all[i + 1].1 : nil
        case .before(let id):
            let i = try keyIndex(of: id)
            lower = i > 0 ? all[i - 1].1 : nil; upper = all[i].1
        }
        if let lower, let upper, lower == upper {
            // Duplicate keys (crafted import): put the new pages right after `lower` by re-keying nothing and
            // falling back to the end of the run.
            let after = all.first(where: { $0.1 > lower })?.1
            return try SortKey.between(lower, after, count: count)
        }
        return try SortKey.between(lower, upper, count: count)
    }

    // MARK: Writing

    /// Adds a page at `position` with `paper` (nil = the notebook's default paper).
    @discardableResult
    public func addPage(notebookId: String, at position: PagePosition = .end, paper: PaperSpec? = nil) throws -> Page {
        try write {
            let n = try requireNotebook(notebookId)
            return try insertPages(notebookId: notebookId, at: position,
                                   specs: [(paper ?? n.defaultPaper, .none)]).first!
        }
    }

    /// Inserts pages with explicit papers and backgrounds at `position`, in order (PDF import inserts one page per
    /// PDF page). Returns the new pages.
    @discardableResult
    public func insertPages(notebookId: String, at position: PagePosition, specs: [(PaperSpec, PageBackground)]) throws -> [Page] {
        try write {
            _ = try requireNotebook(notebookId)
            guard !specs.isEmpty else { return [] }
            let keys = try pageKeys(notebookId: notebookId, position: position, count: specs.count)
            let t = now()
            var out: [Page] = []
            for (i, spec) in specs.enumerated() {
                let paper = try PaperSpec(json: spec.0.json)
                try validateBackground(spec.1)
                let p = Page(id: IDGenerator.make(), notebookId: notebookId, sortKey: keys[i], paper: paper, background: spec.1,
                             createdAt: t, updatedAt: t)
                try insertPageRow(p)
                out.append(p)
            }
            return out
        }
    }

    /// Duplicates a page (paper, background, bookmark, elements) right after it.
    @discardableResult
    public func duplicatePage(_ id: String) throws -> Page {
        try write {
            let p = try requirePage(id)
            let key = try pageKeys(notebookId: p.notebookId, position: .after(id), count: 1)[0]
            return try copyPage(p, into: p.notebookId, sortKey: key, at: now())
        }
    }

    /// Moves pages to the trash. Refuses to trash every live page of a notebook (a notebook keeps at least one page).
    public func deletePages(_ ids: [String]) throws {
        try write {
            let t = now()
            var byNotebook: [String: Set<String>] = [:]
            for id in ids {
                let p = try requirePage(id)
                guard p.deletedAt == nil else { continue }
                byNotebook[p.notebookId, default: []].insert(id)
            }
            for (nb, set) in byNotebook {
                if try pageCount(notebookId: nb) <= set.count {
                    throw LibretaError(.invalid, "Una libreta necesita al menos una página")
                }
            }
            for id in ids {
                let before = try requirePage(id)
                guard before.deletedAt == nil else { continue }
                var p = before
                p.deletedAt = t
                p.updatedAt = t
                try updatePageRow(p, before: before)
            }
        }
    }

    /// Restores trashed pages to their place. Pages of a trashed notebook come back with it instead.
    public func restorePages(_ ids: [String]) throws {
        try write {
            let t = now()
            for id in ids {
                let before = try requirePage(id)
                guard before.deletedAt != nil else { continue }
                var p = before
                p.deletedAt = nil
                p.updatedAt = t
                p.sortKey = try restoredKey(before)
                try updatePageRow(p, before: before)
            }
        }
    }

    /// The key a restored page keeps, unless a live page of its notebook holds the same key now (a sync peer purged
    /// this page and reused its key at the end): then a key right after that run, so order never becomes ambiguous.
    private func restoredKey(_ p: Page) throws -> String {
        guard try db.queryOne("SELECT 1 AS x FROM pages WHERE notebook_id = ? AND sort_key = ? AND id <> ? AND deleted_at IS NULL",
                              [p.notebookId, p.sortKey, p.id]) != nil else { return p.sortKey }
        let next = try db.queryOne("SELECT MIN(sort_key) AS k FROM pages WHERE notebook_id = ? AND sort_key > ?",
                                   [p.notebookId, p.sortKey])?.string("k")
        return try SortKey.between(p.sortKey, next)
    }

    /// Moves pages (kept in their current relative order) to `position`, which must not name one of them.
    public func movePages(_ ids: [String], to position: PagePosition) throws {
        try write {
            guard !ids.isEmpty else { return }
            let pages = try ids.map(requirePage)
            let nb = pages[0].notebookId
            guard pages.allSatisfy({ $0.notebookId == nb }) else {
                throw LibretaError(.invalid, "Las páginas son de libretas distintas")
            }
            switch position {
            case .after(let r), .before(let r):
                if ids.contains(r) { throw LibretaError(.invalid, "No se puede mover una página junto a sí misma") }
            default: break
            }
            let ordered = pages.sorted { ($0.sortKey, $0.id) < ($1.sortKey, $1.id) }
            let keys = try pageKeys(notebookId: nb, position: position, count: ordered.count, excluding: Set(ids))
            let t = now()
            for (i, before) in ordered.enumerated() {
                var p = before
                p.sortKey = keys[i]
                p.updatedAt = t
                try updatePageRow(p, before: before)
            }
        }
    }

    public func setBookmarked(_ pageId: String, _ bookmarked: Bool) throws {
        try write {
            let before = try requirePage(pageId)
            guard before.bookmarked != bookmarked else { return }
            var p = before
            p.bookmarked = bookmarked
            p.updatedAt = now()
            try updatePageRow(p, before: before)
        }
    }

    /// Changes the paper of the given pages (page / selection). Content never moves.
    public func setPaper(_ change: PaperChange, pageIds: [String]) throws {
        try write {
            let t = now()
            for id in pageIds {
                let before = try requirePage(id)
                var p = before
                p.paper = change.applied(to: before)
                guard p.paper != before.paper else { continue }
                p.updatedAt = t
                try updatePageRow(p, before: before)
            }
        }
    }

    /// Changes the paper of every live page of a notebook ("todas"). The default paper of new pages is separate
    /// (`setDefaultPaper`).
    public func setPaperForAllPages(_ change: PaperChange, notebookId: String) throws {
        try write {
            _ = try requireNotebook(notebookId)
            try setPaper(change, pageIds: try pages(notebookId: notebookId).map(\.id))
        }
    }

    /// Replaces a page's background (PDF page / image / none).
    public func setBackground(_ background: PageBackground, pageId: String) throws {
        try write {
            try validateBackground(background)
            let before = try requirePage(pageId)
            var p = before
            p.background = background
            p.updatedAt = now()
            try updatePageRow(p, before: before)
        }
    }

    /// A background must name an asset of the library of the right kind: a PDF page that exists, or an image.
    func validateBackground(_ background: PageBackground) throws {
        switch background {
        case .none:
            return
        case .pdf(let assetId, let pageIndex):
            guard let a = try asset(assetId) else { throw LibretaError(.invalid, "El fondo de la página no está en la biblioteca") }
            guard a.mime == "application/pdf" else { throw LibretaError(.invalid, "El fondo de la página no es un PDF") }
            guard pageIndex < (a.pageCount ?? 0) else {
                throw LibretaError(.invalid, "El PDF no tiene la página \(pageIndex + 1)")
            }
        case .image(let assetId):
            guard let a = try asset(assetId) else { throw LibretaError(.invalid, "El fondo de la página no está en la biblioteca") }
            guard a.mime.hasPrefix("image/") else { throw LibretaError(.invalid, "El fondo de la página no es una imagen") }
        }
    }
}
