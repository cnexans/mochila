import Foundation

/// What the Papelera shows: items trashed on their own (a folder's contents come back with it).
public struct TrashContents: Hashable, Sendable {
    public var folders: [Folder]
    public var notebooks: [Notebook]
    /// Pages trashed individually from live notebooks.
    public var pages: [Page]
}

/// Outcome of `runMaintenance`.
public struct MaintenanceReport: Hashable, Sendable {
    public var purgedFolders: Int
    public var purgedNotebooks: Int
    public var purgedPages: Int
    public var prunedOperations: Int
    public var deletedAssets: Int
}

// Soft delete → Papelera → purge after 30 days (docs/SPEC.md "Data model"). Trashing a folder trashes its subtree
// (folders and notebooks not already in the trash) with the same `deleted_at`; restoring it restores exactly those.
extension LibretaStore {
    /// Days an item stays in the Papelera before `runMaintenance` purges it.
    public static let trashRetentionDays: Int64 = 30
    /// Days operation-log entries are kept (undo is per session; old sessions are history only).
    public static let operationRetentionDays: Int64 = 30

    // MARK: Trash

    public func trashFolder(_ id: String) throws {
        try write {
            let f = try requireFolder(id)
            guard f.deletedAt == nil else { return }
            let t = now()
            let subtree = try folderSubtree(id)
            for fid in subtree {
                try db.run("UPDATE folders SET deleted_at = ?, updated_at = ? WHERE id = ? AND deleted_at IS NULL", [t, t, fid])
                try db.run("UPDATE notebooks SET deleted_at = ? WHERE folder_id = ? AND deleted_at IS NULL", [t, fid])
            }
        }
    }

    /// Restores a trashed folder and what was trashed with it. When its parent is gone or in the trash it goes to
    /// the root.
    public func restoreFolder(_ id: String) throws {
        try write {
            let f = try requireFolder(id)
            guard let stamp = f.deletedAt else { return }
            let t = now()
            for fid in try folderSubtree(id) {
                try db.run("UPDATE folders SET deleted_at = NULL, updated_at = ? WHERE id = ? AND deleted_at = ?", [t, fid, stamp])
                try db.run("UPDATE notebooks SET deleted_at = NULL WHERE folder_id = ? AND deleted_at = ?", [fid, stamp])
            }
            if let p = f.parentId, try folder(p)?.deletedAt != nil {
                let last = try db.queryOne("SELECT MAX(sort_key) AS k FROM folders WHERE parent_id IS NULL")?.string("k")
                try db.run("UPDATE folders SET parent_id = NULL, sort_key = ? WHERE id = ?", [try SortKey.between(last, nil), id])
            }
        }
    }

    public func trashNotebook(_ id: String) throws {
        try write {
            let n = try requireNotebook(id)
            guard n.deletedAt == nil else { return }
            try db.run("UPDATE notebooks SET deleted_at = ? WHERE id = ?", [now(), id])
        }
    }

    /// Restores a trashed notebook; when its folder is in the trash it goes to the root.
    public func restoreNotebook(_ id: String) throws {
        try write {
            let n = try requireNotebook(id)
            guard n.deletedAt != nil else { return }
            var folderId = n.folderId
            var sortKey = n.sortKey
            if let f = folderId, try folder(f)?.deletedAt != nil {
                folderId = nil
                let last = try db.queryOne("SELECT MAX(sort_key) AS k FROM notebooks WHERE folder_id IS NULL")?.string("k")
                sortKey = try SortKey.between(last, nil)
            }
            try db.run("UPDATE notebooks SET deleted_at = NULL, folder_id = ?, sort_key = ? WHERE id = ?", [folderId, sortKey, id])
        }
    }

    /// Items shown in the Papelera, most recently deleted first.
    public func trash() throws -> TrashContents {
        try read {
            let folders = try db.query("""
                SELECT \(folderColumns.split(separator: ",").map { "f." + $0.trimmingCharacters(in: .whitespaces) }.joined(separator: ", "))
                FROM folders f LEFT JOIN folders p ON p.id = f.parent_id
                WHERE f.deleted_at IS NOT NULL AND (p.id IS NULL OR p.deleted_at IS NULL OR p.deleted_at <> f.deleted_at)
                ORDER BY f.deleted_at DESC, f.id
                """).map(Folder.init(row:))
            let notebooks = try db.query("""
                SELECT \(notebookColumns.split(separator: ",").map { "n." + $0.trimmingCharacters(in: .whitespaces) }.joined(separator: ", "))
                FROM notebooks n LEFT JOIN folders f ON f.id = n.folder_id
                WHERE n.deleted_at IS NOT NULL AND (f.id IS NULL OR f.deleted_at IS NULL OR f.deleted_at <> n.deleted_at)
                ORDER BY n.deleted_at DESC, n.id
                """).map(Notebook.init(row:))
            let pages = try db.query("""
                SELECT \(pageColumns.split(separator: ",").map { "p." + $0.trimmingCharacters(in: .whitespaces) }.joined(separator: ", "))
                FROM pages p JOIN notebooks n ON n.id = p.notebook_id
                WHERE p.deleted_at IS NOT NULL AND n.deleted_at IS NULL
                ORDER BY p.deleted_at DESC, p.id
                """).map(Page.init(row:))
            return TrashContents(folders: folders, notebooks: notebooks, pages: pages)
        }
    }

    // MARK: Delete forever

    /// Deletes a trashed folder and everything in it now ("Eliminar definitivamente"). Live items are refused.
    public func deleteFolderForever(_ id: String) throws {
        try write {
            let f = try requireFolder(id)
            guard f.deletedAt != nil else { throw LibretaError(.invalid, "Solo se puede eliminar definitivamente desde la Papelera") }
            try purgeFolderTree(id)
        }
    }

    public func deleteNotebookForever(_ id: String) throws {
        try write {
            let n = try requireNotebook(id)
            guard n.deletedAt != nil else { throw LibretaError(.invalid, "Solo se puede eliminar definitivamente desde la Papelera") }
            try db.run("DELETE FROM notebooks WHERE id = ?", [id])
        }
    }

    public func deletePagesForever(_ ids: [String]) throws {
        try write {
            for id in ids {
                let p = try requirePage(id)
                guard p.deletedAt != nil else { throw LibretaError(.invalid, "Solo se puede eliminar definitivamente desde la Papelera") }
                try db.run("DELETE FROM pages WHERE id = ?", [id])
            }
        }
    }

    /// Hard-deletes a folder subtree; notebooks that were restored out of it were moved away before.
    private func purgeFolderTree(_ id: String) throws {
        let ids = try folderSubtree(id)
        for fid in ids.reversed() {
            try db.run("DELETE FROM notebooks WHERE folder_id = ?", [fid])
        }
        try db.run("DELETE FROM folders WHERE id = ?", [id])
    }

    // MARK: Maintenance

    /// Run at app launch: purges trash older than 30 days, prunes operation-log entries older than 30 days and
    /// deletes assets nothing references (elements, page backgrounds, covers, the operation log).
    @discardableResult
    public func runMaintenance() throws -> MaintenanceReport {
        let limit = now() - Self.trashRetentionDays * millisecondsPerDay
        let opsLimit = now() - Self.operationRetentionDays * millisecondsPerDay
        var report = MaintenanceReport(purgedFolders: 0, purgedNotebooks: 0, purgedPages: 0, prunedOperations: 0, deletedAssets: 0)
        try write {
            // Pages, then notebooks, then folders: every row removed is counted once, in its own kind.
            report.purgedPages = try db.run("DELETE FROM pages WHERE deleted_at IS NOT NULL AND deleted_at <= ?", [limit])
            report.purgedNotebooks = try db.run("DELETE FROM notebooks WHERE deleted_at IS NOT NULL AND deleted_at <= ?", [limit])
            let before = try db.scalarInt("SELECT COUNT(*) FROM folders")
            let folders = try db.query("SELECT id FROM folders WHERE deleted_at IS NOT NULL AND deleted_at <= ?", [limit])
                .compactMap { $0.string("id") }
            for id in folders where try folder(id) != nil { try purgeFolderTree(id) }
            report.purgedFolders = before - (try db.scalarInt("SELECT COUNT(*) FROM folders"))
            report.prunedOperations = try db.run("DELETE FROM operations WHERE created_at <= ?", [opsLimit])
        }
        report.deletedAssets = try collectGarbage()
        return report
    }
}
