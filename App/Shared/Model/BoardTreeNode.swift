import LienzoCore

/// Node of the sidebar board tree.
struct BoardTreeNode: Identifiable, Hashable {
    var entry: BoardListEntry
    var children: [BoardTreeNode]
    var id: String { entry.board.id }

    /// Builds the tree from `LienzoStore.boardList()` (tree order: parents first).
    static func build(_ list: [BoardListEntry]) -> [BoardTreeNode] {
        let ids = Set(list.map(\.board.id))
        var childrenOf: [String: [BoardListEntry]] = [:]
        var roots: [BoardListEntry] = []
        for entry in list {
            if let parent = entry.board.parentId, ids.contains(parent) {
                childrenOf[parent, default: []].append(entry)
            } else {
                roots.append(entry)
            }
        }
        func node(_ entry: BoardListEntry, depth: Int) -> BoardTreeNode {
            // Depth guard: the core rejects cycles, but never recurse forever on corrupt data.
            let kids = depth > 64 ? [] : (childrenOf[entry.board.id] ?? []).map { node($0, depth: depth + 1) }
            return BoardTreeNode(entry: entry, children: kids)
        }
        return roots.map { node($0, depth: 0) }
    }
}
