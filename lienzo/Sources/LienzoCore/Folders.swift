import Foundation

/// One row of `LienzoStore.folderList()` (tree order: parents first, siblings by title).
public struct FolderListEntry: Codable, Hashable, Sendable {
    public var folder: Folder
    /// Folder path, e.g. `/Investigación/Papers` (folder titles; a namespace of its own, not a board path).
    public var path: String
    /// 0 for folders at the library root.
    public var depth: Int
    /// Live folders directly inside.
    public var folderCount: Int
    /// Live boards directly inside.
    public var boardCount: Int
}

/// Result of `Writer.deleteFolder`: every entity the delete soft-deleted.
public struct FolderDeletion: Codable, Hashable, Sendable {
    public var folders: [String] = []
    public var boards: [String] = []
    public var items: [String] = []
    public var connections: [String] = []
    public init() {}
}

/// Where `Writer.moveBoard(_:to:)` puts a board.
public enum BoardDestination: Hashable, Sendable {
    /// Top level of the library, outside any folder.
    case root
    /// Top level inside a folder (no board card anywhere).
    case folder(String)
    /// Inside a board: its board card goes on that board's canvas.
    case board(String)
}

extension LienzoStore {
    // MARK: Folders (reads)

    /// Folder by exact id (nil if missing; deleted folders only when `includeDeleted`).
    public func folder(_ id: String, includeDeleted: Bool = false) throws -> Folder? {
        try db.queryOne("SELECT \(folderColumns) FROM folders WHERE id = ?" + (includeDeleted ? "" : " AND deleted = 0"), [id])
            .map(Folder.init(row:))
    }

    /// Folder by id or throws `not_found`.
    public func requireFolder(_ id: String) throws -> Folder {
        guard let f = try folder(id) else { throw LienzoError.notFound("folder", id) }
        return f
    }

    /// All live folders ordered by title.
    public func folders() throws -> [Folder] {
        try db.query("SELECT \(folderColumns) FROM folders WHERE deleted = 0 ORDER BY title COLLATE NOCASE, created_at")
            .map(Folder.init(row:))
    }

    /// Live folders directly inside `folderId` (nil = the library root), by title.
    public func childFolders(of folderId: String?) throws -> [Folder] {
        let all = try folders()
        let live = Set(all.map(\.id))
        return all.filter { f in
            guard let p = f.parentId, live.contains(p) else { return folderId == nil }
            return p == folderId
        }
    }

    /// Ids of all live folders inside `folderId` (children, grandchildren, …).
    public func folderDescendantIds(of folderId: String) throws -> [String] {
        var result: [String] = []
        var queue = [folderId]
        var seen: Set<String> = [folderId]
        while !queue.isEmpty {
            let id = queue.removeFirst()
            for row in try db.query("SELECT id FROM folders WHERE parent_id = ? AND deleted = 0 ORDER BY title COLLATE NOCASE, created_at", [id]) {
                guard let c = row.string("id"), seen.insert(c).inserted else { continue }
                result.append(c); queue.append(c)
            }
        }
        return result
    }

    /// Folders from the root down to the folder's parent.
    public func folderAncestors(of folderId: String) throws -> [Folder] {
        var chain: [Folder] = []
        var seen: Set<String> = [folderId]
        var current = try folder(folderId, includeDeleted: true)?.parentId
        while let id = current, seen.insert(id).inserted, let f = try folder(id, includeDeleted: true) {
            chain.insert(f, at: 0)
            current = f.parentId
        }
        return chain
    }

    /// Folder path like `/Investigación/Papers`.
    public func folderPath(of folderId: String) throws -> String {
        guard let f = try folder(folderId, includeDeleted: true) else { return "/" }
        return "/" + (try folderAncestors(of: folderId).map(\.title) + [f.title]).joined(separator: "/")
    }

    /// The folder a board is shown in: its `folderId` when it has no parent board and that folder is live; else nil
    /// (the root, or inside its parent board).
    public func folderOfBoard(_ board: Board) throws -> String? {
        guard board.parentId == nil, let f = board.folderId, try folder(f) != nil else { return nil }
        return f
    }

    /// Live top-level boards directly inside `folderId` (nil = the library root), by title.
    public func boards(inFolder folderId: String?) throws -> [Board] {
        let live = Set(try folders().map(\.id))
        return try rootBoards().filter { b in
            guard let f = b.folderId, live.contains(f) else { return folderId == nil }
            return f == folderId
        }
    }

    /// All live folders in tree order (parents before children, siblings by title) with counts.
    public func folderList() throws -> [FolderListEntry] {
        let all = try folders()
        let live = Set(all.map(\.id))
        var byParent: [String?: [Folder]] = [:]
        for f in all { byParent[f.parentId.flatMap { live.contains($0) ? $0 : nil }, default: []].append(f) }
        var boardCounts: [String: Int] = [:]
        for b in try rootBoards() { if let f = b.folderId, live.contains(f) { boardCounts[f, default: 0] += 1 } }
        var result: [FolderListEntry] = []
        var visited: Set<String> = []
        func visit(_ parent: String?, depth: Int, prefix: String) {
            for f in byParent[parent] ?? [] where visited.insert(f.id).inserted {
                let path = prefix + "/" + f.title
                result.append(FolderListEntry(folder: f, path: path, depth: depth, folderCount: byParent[f.id]?.count ?? 0,
                                              boardCount: boardCounts[f.id] ?? 0))
                visit(f.id, depth: depth + 1, prefix: path)
            }
        }
        visit(nil, depth: 0, prefix: "")
        return result
    }

    // MARK: Folders (addressing)

    /// Resolves a folder: exact id, folder path (`/A/B`, titles case-insensitive), unique id prefix (≥ 4 chars) or
    /// unique title. `/` is the root, not a folder (`invalid`; see `resolveFolderParent`).
    public func resolveFolder(_ ref: String) throws -> Folder {
        let s = ref.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { throw LienzoError(.invalid, "empty folder reference") }
        if s == "/" { throw LienzoError(.invalid, "'/' is not a folder", hint: "use a folder path such as /Title") }
        if s.hasPrefix("/") {
            var parent: String? = nil
            var found: Folder?
            for part in s.split(separator: "/", omittingEmptySubsequences: true) {
                let key = part.lowercased()
                let matches = try childFolders(of: parent).filter { $0.title.lowercased() == key }
                if matches.count > 1 {
                    throw LienzoError(.ambiguous, "folder path '\(s)' matches \(matches.count) folders",
                                      hint: "use the folder id", candidates: try matches.map(folderCandidate))
                }
                guard let m = matches.first else {
                    throw LienzoError.notFound("folder path", s, hint: "use `lienzo folders` to see folder paths")
                }
                found = m; parent = m.id
            }
            guard let found else { throw LienzoError.notFound("folder path", s) }
            return found
        }
        if let f = try folder(s) { return f }
        if IDGenerator.isPrefix(s) {
            let like = s + "%"
            let matches = try db.query("SELECT \(folderColumns) FROM folders WHERE deleted = 0 AND id LIKE ? ORDER BY id LIMIT 20", [like])
                .map(Folder.init(row:))
            if matches.count == 1 { return matches[0] }
            if matches.count > 1 {
                throw LienzoError(.ambiguous, "id prefix '\(s)' matches \(matches.count) folders",
                                  hint: "use more characters of the id", candidates: try matches.map(folderCandidate))
            }
        }
        let key = s.lowercased()
        let titled = try folders().filter { $0.title.lowercased() == key }
        if titled.count == 1 { return titled[0] }
        if titled.count > 1 {
            throw LienzoError(.ambiguous, "folder title '\(s)' matches \(titled.count) folders",
                              hint: "use the folder path or id", candidates: try titled.map(folderCandidate))
        }
        throw LienzoError.notFound("folder", s, hint: "use a folder path (/A/B), an id or id prefix, or a folder title")
    }

    /// Resolves a folder parent: nil, empty or `/` -> nil (the root); otherwise a folder.
    public func resolveFolderParent(_ ref: String?) throws -> Folder? {
        guard let ref, !ref.trimmingCharacters(in: .whitespaces).isEmpty,
              ref.trimmingCharacters(in: .whitespaces) != "/" else { return nil }
        return try resolveFolder(ref)
    }

    func folderCandidate(_ f: Folder) throws -> Candidate {
        Candidate(id: f.id, entity: "folder", title: f.title, path: try folderPath(of: f.id))
    }
}

extension Writer {
    // MARK: Folders (writes)

    /// Folder titles follow the board rules: trimmed, non-empty, single line, no `/` (`invalid`).
    static func validateFolderTitle(_ raw: String) throws -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { throw LienzoError(.invalid, "folder title cannot be empty") }
        guard !t.contains("/") else {
            throw LienzoError(.invalid, "folder titles cannot contain '/' (it separates path components)")
        }
        guard !MarkdownText.containsLineBreak(t) else { throw LienzoError(.invalid, "folder titles must be a single line") }
        return t
    }

    /// Creates a folder at the root or inside `parentId` (a live folder). Title rules: `validateFolderTitle`.
    @discardableResult
    public func createFolder(title: String, parentId: String? = nil) throws -> Folder {
        let t = try Self.validateFolderTitle(title)
        if let parentId { _ = try store.requireFolder(parentId) }
        return try commit(folder: Folder(title: t, parentId: parentId, updatedBy: actor), before: nil)
    }

    /// Renames a folder. Folders are not part of any path or link, so nothing else changes.
    @discardableResult
    public func renameFolder(_ id: String, title: String) throws -> Folder {
        let before = try store.requireFolder(id)
        var f = before
        f.title = try Self.validateFolderTitle(title)
        return try commit(folder: f, before: before)
    }

    /// Moves a folder into another folder (nil = the root). Throws `cycle` when the target is the folder or a folder
    /// inside it.
    @discardableResult
    public func moveFolder(_ id: String, toParent parentId: String?) throws -> Folder {
        let before = try store.requireFolder(id)
        if let parentId {
            let target = try store.requireFolder(parentId)
            let inside = try store.folderDescendantIds(of: id)
            if parentId == id || inside.contains(parentId) {
                throw LienzoError(.cycle, "cannot move folder '\(before.title)' into '\(target.title)': it would be inside itself",
                                  hint: "choose a folder outside the folder being moved")
            }
        }
        var f = before
        f.parentId = parentId
        return try commit(folder: f, before: before)
    }

    /// Soft-deletes a folder, the folders inside it and every board in them (each as `deleteBoard`: sub-boards, cards,
    /// connections). One write, so one undo and one trash entry bring everything back. Agents follow the permission
    /// of each board inside (a read-only board makes the whole delete fail with `readonly`).
    @discardableResult
    public func deleteFolder(_ id: String) throws -> FolderDeletion {
        let root = try store.requireFolder(id)
        let folderIds = [root.id] + (try store.folderDescendantIds(of: root.id))
        var result = FolderDeletion()
        for folderId in folderIds {
            for board in try store.boards(inFolder: folderId) where try store.board(board.id) != nil {
                let r = try deleteBoard(board.id)
                result.boards += r.boards; result.items += r.items; result.connections += r.connections
            }
        }
        // Deepest first, so children are gone before their parents.
        for folderId in folderIds.reversed() {
            guard let f = try store.folder(folderId) else { continue }
            var n = f; n.deleted = true
            try commit(folder: n, before: f)
            result.folders.append(f.id)
        }
        return result
    }

    /// Moves a board to the root, into a folder or into a board. Into a board this is `moveBoard(_:toParent:)` (cycle
    /// check, board card on the new parent, wiki links kept). To the root or a folder the board becomes top-level: its
    /// board card leaves the old parent, and the wiki links its new path breaks are rewritten; between folders and the
    /// root nothing but the folder changes (folders are not part of board paths).
    @discardableResult
    public func moveBoard(_ id: String, to destination: BoardDestination, placement: Placement = .auto) throws -> Board {
        switch destination {
        case .board(let parent): return try moveBoard(id, toParent: parent, placement: placement)
        case .root, .folder:
            var folderId: String?
            if case .folder(let f) = destination { folderId = try store.requireFolder(f).id }
            let held = try wikiTargets(ofBoardMove: id)
            return try keepingWikiLinks(toBoards: held.boards, items: held.items) {
                try reparentBoard(id, toParent: nil, folderId: .some(folderId), placement: placement)
            }
        }
    }
}
