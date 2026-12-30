import Foundation
import LienzoCore

/// Something the sidebar can move: a board or a folder (docs/SPEC.md «Folders»).
enum SidebarItem: Hashable, Sendable {
    case board(String)
    case folder(String)

    var id: String {
        switch self {
        case .board(let id), .folder(let id): return id
        }
    }

    /// Text dragged from a sidebar row. Boards drag their deep link (dropped on the canvas it is a reference
    /// card); folders drag `lienzo-folder:<id>`, which only the sidebar accepts (the canvas ignores it).
    var dragText: String {
        switch self {
        case .board(let id): return DeepLink.board(id)
        case .folder(let id): return Self.folderScheme + id
        }
    }

    static let folderScheme = "lienzo-folder:"

    /// The item a dragged string stands for: a folder token or a board deep link (without a card).
    init?(dragText raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix(Self.folderScheme) {
            let id = String(text.dropFirst(Self.folderScheme.count))
            guard !id.isEmpty else { return nil }
            self = .folder(id)
        } else if let link = DeepLink.parse(text), link.itemId == nil {
            self = .board(link.boardId)
        } else {
            return nil
        }
    }

    static func isFolderDragText(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(folderScheme)
    }
}

/// Node of the sidebar library tree: folders and boards. In each container, folders come first, then boards,
/// both by title (the order of `folderList()` and `boardList()`).
struct LibraryTreeNode: Identifiable, Hashable {
    enum Content: Hashable {
        case folder(FolderListEntry)
        case board(BoardListEntry)
    }

    var content: Content
    var children: [LibraryTreeNode]

    /// Unique across both kinds (a folder and a board never share a row id).
    var id: String {
        switch content {
        case .folder(let f): return "folder:" + f.folder.id
        case .board(let b): return b.board.id
        }
    }

    var item: SidebarItem {
        switch content {
        case .folder(let f): return .folder(f.folder.id)
        case .board(let b): return .board(b.board.id)
        }
    }

    var title: String {
        switch content {
        case .folder(let f): return f.folder.title
        case .board(let b): return b.board.title
        }
    }

    /// Builds the tree. A top-level board whose folder is missing or deleted sits at the root; a board
    /// inside another board stays under it (its folderId is ignored).
    static func build(boards: [BoardListEntry], folders: [FolderListEntry]) -> [LibraryTreeNode] {
        let boardIds = Set(boards.map(\.board.id))
        let folderIds = Set(folders.map(\.folder.id))
        var boardChildren: [String: [BoardListEntry]] = [:]
        var folderBoards: [String: [BoardListEntry]] = [:]
        var rootBoards: [BoardListEntry] = []
        for entry in boards {
            if let parent = entry.board.parentId, boardIds.contains(parent) {
                boardChildren[parent, default: []].append(entry)
            } else if let folder = entry.board.folderId, folderIds.contains(folder) {
                folderBoards[folder, default: []].append(entry)
            } else {
                rootBoards.append(entry)
            }
        }
        var subfolders: [String: [FolderListEntry]] = [:]
        var rootFolders: [FolderListEntry] = []
        for entry in folders {
            if let parent = entry.folder.parentId, folderIds.contains(parent) {
                subfolders[parent, default: []].append(entry)
            } else {
                rootFolders.append(entry)
            }
        }
        // Depth guards: the core rejects cycles, but never recurse forever on corrupt data.
        func boardNode(_ entry: BoardListEntry, depth: Int) -> LibraryTreeNode {
            let kids = depth > 64 ? [] : (boardChildren[entry.board.id] ?? []).map { boardNode($0, depth: depth + 1) }
            return LibraryTreeNode(content: .board(entry), children: kids)
        }
        func folderNode(_ entry: FolderListEntry, depth: Int) -> LibraryTreeNode {
            let id = entry.folder.id
            let kids = depth > 64 ? [] : (subfolders[id] ?? []).map { folderNode($0, depth: depth + 1) }
                + (folderBoards[id] ?? []).map { boardNode($0, depth: depth + 1) }
            return LibraryTreeNode(content: .folder(entry), children: kids)
        }
        return rootFolders.map { folderNode($0, depth: 0) } + rootBoards.map { boardNode($0, depth: 0) }
    }

    /// Every node of `nodes`, depth first, with its depth (the «Mover a…» list).
    static func flatten(_ nodes: [LibraryTreeNode], depth: Int = 0) -> [(node: LibraryTreeNode, depth: Int)] {
        nodes.flatMap { [($0, depth)] + flatten($0.children, depth: depth + 1) }
    }
}

/// One row of the «Mover a…» picker.
struct MoveDestinationRow: Identifiable, Hashable {
    var destination: BoardDestination
    var title: String
    var depth: Int
    var isFolder: Bool
    /// The item itself, one of its descendants, its current container, or (when moving a folder) a board.
    var isDisabled: Bool

    var id: String {
        switch destination {
        case .root: return "root"
        case .folder(let id), .board(let id): return id
        }
    }
}
