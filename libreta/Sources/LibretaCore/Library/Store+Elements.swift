import Foundation

// Element storage (strokes, text boxes, images). Called directly they are plain transactions; through
// `OperationLog` they become undo steps (a gesture = one `perform`).
extension LibretaStore {
    // MARK: Reading

    public func element(_ id: String) throws -> Element? {
        try db.queryOne("SELECT \(elementColumns) FROM elements WHERE id = ?", [id]).map(Element.init(row:))
    }

    public func requireElement(_ id: String) throws -> Element {
        guard let e = try element(id) else { throw LibretaError.notFound("el elemento", id) }
        return e
    }

    /// Elements of a page bottom to top (`z_key`, then id).
    public func elements(pageId: String) throws -> [Element] {
        try db.query("SELECT \(elementColumns) FROM elements WHERE page_id = ? ORDER BY z_key, id", [pageId])
            .map(Element.init(row:))
    }

    /// Elements whose stored bounds intersect `rect` (culling, hit-testing candidates), bottom to top.
    public func elements(pageId: String, intersecting rect: Rect) throws -> [Element] {
        try db.query("""
            SELECT \(elementColumns) FROM elements
            WHERE page_id = ? AND max_x >= ? AND min_x <= ? AND max_y >= ? AND min_y <= ?
            ORDER BY z_key, id
            """, [pageId, rect.minX, rect.maxX, rect.minY, rect.maxY]).map(Element.init(row:))
    }

    public func elementCount(pageId: String) throws -> Int {
        try db.scalarInt("SELECT COUNT(*) FROM elements WHERE page_id = ?", [pageId])
    }

    // MARK: Writing

    /// Validates content before it is stored: stroke blobs decode and are not empty, referenced assets exist,
    /// geometry is finite and in range; cached formulas over the SVG parsing budget are dropped.
    func validated(_ content: ElementContent) throws -> (ElementContent, Rect) {
        let checked = try ElementContent(kind: content.kind, data: content.dataJSON, strokeBlob: content.strokeBlob)
            .droppingOverBudgetMath()
        if let a = checked.assetId {
            guard let found = try asset(a) else { throw LibretaError(.invalid, "La imagen no está en la biblioteca (\(a.prefix(12)))") }
            guard found.mime.hasPrefix("image/") else { throw LibretaError(.invalid, "El recurso \(a.prefix(12)) no es una imagen") }
        }
        let b = try checked.bounds()
        let lim = Limits.maxCoordinate
        guard [b.minX, b.minY, b.maxX, b.maxY].allSatisfy({ $0.isFinite && abs($0) <= lim * 2 }) else {
            throw LibretaError(.invalid, "Elemento fuera de la página")
        }
        return (checked, b)
    }

    /// Adds elements on top of `pageId`, in order (the last one ends up on top). Returns them as stored.
    @discardableResult
    public func addElements(_ contents: [ElementContent], pageId: String) throws -> [Element] {
        try write {
            let page = try requirePage(pageId)
            guard page.deletedAt == nil else { throw LibretaError(.invalid, "La página está en la Papelera") }
            guard !contents.isEmpty else { return [] }
            let top = try db.queryOne("SELECT MAX(z_key) AS k FROM elements WHERE page_id = ?", [pageId])?.string("k")
            let keys = try SortKey.between(top, nil, count: contents.count)
            let t = now()
            var out: [Element] = []
            for (i, c) in contents.enumerated() {
                let (content, bounds) = try validated(c)
                let e = Element(id: IDGenerator.make(), pageId: pageId, zKey: keys[i], content: content, bounds: bounds,
                                createdAt: t, updatedAt: t)
                try insertElementRow(e)
                out.append(e)
            }
            return out
        }
    }

    @discardableResult
    public func addElement(_ content: ElementContent, pageId: String) throws -> Element {
        try addElements([content], pageId: pageId)[0]
    }

    /// Stores new versions of existing elements (content, page or z order changed by lasso transforms, recolor,
    /// restyle, text edits, moves across pages of the library). Bounds are recomputed; `updatedAt` set to now.
    @discardableResult
    public func updateElements(_ updated: [Element]) throws -> [Element] {
        try write {
            let t = now()
            var out: [Element] = []
            for u in updated {
                let before = try requireElement(u.id)
                guard SortKey.isValid(u.zKey) else { throw LibretaError(.invalid, "Clave de orden no válida: \(u.zKey)") }
                if u.pageId != before.pageId {
                    let target = try requirePage(u.pageId)
                    guard target.deletedAt == nil else { throw LibretaError(.invalid, "La página está en la Papelera") }
                }
                let (content, bounds) = try validated(u.content)
                var e = u
                e.content = content
                e.bounds = bounds
                e.createdAt = before.createdAt
                e.updatedAt = t
                if e.content == before.content && e.pageId == before.pageId && e.zKey == before.zKey {
                    out.append(before)
                    continue
                }
                try updateElementRow(e, before: before)
                out.append(e)
            }
            return out
        }
    }

    /// Deletes elements (hard delete; the operation log keeps them for undo).
    public func removeElements(_ ids: [String]) throws {
        try write {
            for id in ids {
                guard let e = try element(id) else { continue }
                try deleteElementRow(e)
            }
        }
    }

    /// Precise eraser / split: removes `ids` and adds `contents` on `pageId` in one step. New elements take the z
    /// keys right above the highest removed one, so the remaining pieces stay where the stroke was in the stack.
    @discardableResult
    public func replaceElements(_ ids: [String], with contents: [ElementContent], pageId: String) throws -> [Element] {
        try write {
            let removed = try ids.compactMap { try element($0) }
            let anchor = removed.filter { $0.pageId == pageId }.map(\.zKey).max()
            for e in removed { try deleteElementRow(e) }
            guard !contents.isEmpty else { return [] }
            guard let anchor else { return try addElements(contents, pageId: pageId) }
            let next = try db.queryOne("SELECT MIN(z_key) AS k FROM elements WHERE page_id = ? AND z_key > ?",
                                       [pageId, anchor])?.string("k")
            let keys = try SortKey.between(anchor, next, count: contents.count)
            let t = now()
            var out: [Element] = []
            for (i, c) in contents.enumerated() {
                let (content, bounds) = try validated(c)
                let e = Element(id: IDGenerator.make(), pageId: pageId, zKey: keys[i], content: content, bounds: bounds,
                                createdAt: t, updatedAt: t)
                try insertElementRow(e)
                out.append(e)
            }
            return out
        }
    }

    /// Puts elements on top of their page, keeping their relative order.
    public func bringToFront(_ ids: [String]) throws {
        try write {
            let els = try ids.map(requireElement).sorted { ($0.zKey, $0.id) < ($1.zKey, $1.id) }
            for pageId in Set(els.map(\.pageId)).sorted() {
                let group = els.filter { $0.pageId == pageId }
                let top = try db.queryOne("SELECT MAX(z_key) AS k FROM elements WHERE page_id = ?", [pageId])?.string("k")
                let keys = try SortKey.between(top, nil, count: group.count)
                try updateElements(group.enumerated().map { i, e in var c = e; c.zKey = keys[i]; return c })
            }
        }
    }
}
