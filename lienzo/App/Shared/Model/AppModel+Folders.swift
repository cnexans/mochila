import Foundation
import LienzoCore

/// The «Mover a…» picker request (sheet item).
struct MoveRequest: Identifiable, Hashable {
    var item: SidebarItem
    var id: String { item.id }
}

/// Folders and moving boards in the sidebar (docs/SPEC.md «Folders»): Nueva carpeta, Nuevo tablero inside a
/// folder, Renombrar, Eliminar carpeta…, «Mover a…» and drag and drop between folders, boards and the root.
extension AppModel {
    /// The sidebar tree: folders and boards.
    var libraryTree: [LibraryTreeNode] {
        LibraryTreeNode.build(boards: library.boardList, folders: library.folderList)
    }

    // MARK: - Folders

    /// Creates a folder (at the root, or inside `parentId`) and starts its rename.
    func createFolder(parentId: String?) {
        commitEditing()
        let siblings = Set(library.folderList.filter { $0.folder.parentId == parentId }.map { $0.folder.title.lowercased() })
        var title = "Nueva carpeta"
        var n = 2
        while siblings.contains(title.lowercased()) { title = "Nueva carpeta \(n)"; n += 1 }
        guard let result = perform("Nueva carpeta", { try $0.createFolder(title: title, parentId: parentId) }) else { return }
        sidebarRenamingFolderId = result.value.id
    }

    /// Creates a top-level board inside a folder and opens it, starting the sidebar rename.
    func createBoard(inFolder folderId: String) {
        commitEditing()
        let siblings = Set(library.boardList.filter { $0.board.parentId == nil }.map { $0.board.title.lowercased() })
        var title = "Nuevo tablero"
        var n = 2
        while siblings.contains(title.lowercased()) { title = "Nuevo tablero \(n)"; n += 1 }
        guard let result = perform("Nuevo tablero", { try $0.createBoard(title: title, folderId: folderId) }) else { return }
        navigate(to: result.value.board.id)
        sidebarRenamingId = result.value.board.id
    }

    func renameFolder(_ id: String, to rawTitle: String) {
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, library.folderEntry(id)?.folder.title != title else { return }
        perform("Renombrar carpeta") { try $0.renameFolder(id, title: title) }
    }

    func requestDeleteFolder(_ id: String) {
        folderPendingDeletion = library.folderEntry(id)?.folder
    }

    /// Deletes the folder, its folders and every board in them (one batch: one undo, one «Papelera» entry).
    func confirmDeleteFolder() {
        guard let folder = folderPendingDeletion else { return }
        folderPendingDeletion = nil
        commitEditing()
        perform("Eliminar carpeta") { try $0.deleteFolder(folder.id) }
    }

    /// Subtitle for the folder delete confirmation («Se eliminarán 2 carpetas, 3 tableros y 12 tarjetas»).
    func folderDeletionSummary(for folder: Folder) -> String {
        let folderIds = [folder.id] + ((try? store.folderDescendantIds(of: folder.id)) ?? [])
        var boardIds: [String] = []
        for id in folderIds {
            for board in (try? store.boards(inFolder: id)) ?? [] {
                boardIds.append(board.id)
                boardIds += (try? store.descendantIds(of: board.id)) ?? []
            }
        }
        let cards = boardIds.reduce(0) { $0 + (library.entry($1)?.itemCount ?? 0) }
        let parts = [
            folderIds.count == 1 ? "1 carpeta" : "\(folderIds.count) carpetas",
            boardIds.count == 1 ? "1 tablero" : "\(boardIds.count) tableros",
            cards == 1 ? "1 tarjeta" : "\(cards) tarjetas",
        ]
        return "Se eliminarán " + parts.dropLast().joined(separator: ", ") + " y " + parts.last! + "."
    }

    // MARK: - Moving boards and folders

    func requestMove(_ item: SidebarItem) {
        moveRequest = MoveRequest(item: item)
    }

    /// Title of a board or folder, for messages.
    func sidebarTitle(_ item: SidebarItem) -> String {
        switch item {
        case .board(let id): return library.entry(id)?.board.title ?? "tablero"
        case .folder(let id): return library.folderEntry(id)?.folder.title ?? "carpeta"
        }
    }

    /// Where `item` is now: its container in the sidebar.
    func currentDestination(of item: SidebarItem) -> BoardDestination {
        switch item {
        case .board(let id):
            guard let board = library.entry(id)?.board else { return .root }
            if let parent = board.parentId { return .board(parent) }
            if let folder = board.folderId, library.folderEntry(folder) != nil { return .folder(folder) }
            return .root
        case .folder(let id):
            guard let parent = library.folderEntry(id)?.folder.parentId, library.folderEntry(parent) != nil else { return .root }
            return .folder(parent)
        }
    }

    /// True when moving `item` to `destination` would put it inside itself.
    func moveIsCycle(_ item: SidebarItem, to destination: BoardDestination) -> Bool {
        switch (item, destination) {
        case (_, .root):
            return false
        case (.board(let id), .board(let target)):
            return target == id || ((try? store.descendantIds(of: id)) ?? []).contains(target)
        case (.folder(let id), .folder(let target)):
            return target == id || ((try? store.folderDescendantIds(of: id)) ?? []).contains(target)
        case (.board, .folder), (.folder, .board):
            return false
        }
    }

    /// Rows of the «Mover a…» picker: «Biblioteca (raíz)», then every folder and board in sidebar order. Disabled: the
    /// item itself and what is inside it, its current container and, when moving a folder, boards (a folder can only
    /// go into a folder or the root).
    func moveDestinations(for item: SidebarItem) -> [MoveDestinationRow] {
        let current = currentDestination(of: item)
        var rows = [MoveDestinationRow(destination: .root, title: "Biblioteca (raíz)", depth: 0, isFolder: true,
                                       isDisabled: current == .root)]
        var insideMoved = false
        var movedDepth = 0
        for (node, depth) in LibraryTreeNode.flatten(libraryTree) {
            if insideMoved, depth <= movedDepth { insideMoved = false }
            if node.item == item { insideMoved = true; movedDepth = depth }
            let destination: BoardDestination
            switch node.content {
            case .folder(let f): destination = .folder(f.folder.id)
            case .board(let b): destination = .board(b.board.id)
            }
            var disabled = insideMoved || destination == current
            if case .folder = item, case .board = destination { disabled = true }
            rows.append(MoveDestinationRow(destination: destination, title: node.title, depth: depth + 1,
                                           isFolder: destination.boardId == nil, isDisabled: disabled))
        }
        return rows
    }

    /// Moves a board or folder. Returns false (with a message) when nothing moved.
    @discardableResult
    func move(_ item: SidebarItem, to destination: BoardDestination) -> Bool {
        moveRequest = nil
        guard destination != currentDestination(of: item) else { return false }
        if moveIsCycle(item, to: destination) {
            show("No se puede mover «\(sidebarTitle(item))» dentro de sí mismo", style: .error)
            return false
        }
        commitEditing()
        switch item {
        case .board(let id):
            return perform("Mover tablero") { try $0.moveBoard(id, to: destination) } != nil
        case .folder(let id):
            let parent: String?
            switch destination {
            case .root: parent = nil
            case .folder(let f): parent = f
            case .board:
                show("Una carpeta sólo puede ir dentro de otra carpeta o en la raíz", style: .error)
                return false
            }
            return perform("Mover carpeta") { try $0.moveFolder(id, toParent: parent) } != nil
        }
    }

    /// Drop of dragged sidebar text (a board deep link or a folder token) onto a folder, a board or the root.
    @discardableResult
    func handleSidebarDrop(_ texts: [String], onto destination: BoardDestination) -> Bool {
        guard let item = texts.lazy.compactMap(SidebarItem.init(dragText:)).first else { return false }
        switch item {
        case .board(let id): guard library.entry(id) != nil else { return false }
        case .folder(let id): guard library.folderEntry(id) != nil else { return false }
        }
        return move(item, to: destination)
    }
}

extension BoardDestination {
    /// The board id of a `.board` destination.
    var boardId: String? {
        if case .board(let id) = self { return id }
        return nil
    }
}

extension AppModel {
    /// Sidebar node ids to expand so `boardId` is visible: its ancestor boards and the folders around its top board.
    func sidebarExpansionIds(forBoard boardId: String?) -> [String] {
        guard let boardId, let board = library.entry(boardId)?.board else { return [] }
        var ids: [String] = []
        var top = board
        var guardDepth = 0
        while let parent = top.parentId, let entry = library.entry(parent), guardDepth < 64 {
            ids.append(entry.board.id)
            top = entry.board
            guardDepth += 1
        }
        if let folder = top.folderId, library.folderEntry(folder) != nil {
            ids.append("folder:" + folder)
            for ancestor in (try? store.folderAncestors(of: folder)) ?? [] { ids.append("folder:" + ancestor.id) }
        }
        return ids
    }
}
