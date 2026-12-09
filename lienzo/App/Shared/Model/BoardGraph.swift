import CoreGraphics
import Foundation
import LienzoCore

/// Graph of boards for the sidebar "mapa de tableros": child edges (hierarchy, solid) and reference
/// edges (ref cards and wiki links between boards, dashed), laid out as a tidy tree in abstract
/// units (one unit between siblings and between levels).
struct BoardGraph: Equatable {
    struct Node: Identifiable, Equatable {
        var id: String
        var title: String
        var depth: Int
        var itemCount: Int
        /// Position in layout units (x: sibling slots, y: depth).
        var position: CGPoint
    }

    enum EdgeKind: Equatable { case child, ref }

    struct Edge: Hashable {
        var from: String
        var to: String
        var kind: EdgeKind
    }

    var nodes: [Node] = []
    var edges: [Edge] = []

    static let empty = BoardGraph()

    /// Layout size in units (max x, max y).
    var extent: CGSize {
        CGSize(width: nodes.map(\.position.x).max() ?? 0, height: nodes.map(\.position.y).max() ?? 0)
    }

    func node(_ id: String) -> Node? { nodes.first { $0.id == id } }

    /// Builds the graph from the board list (tree order) and board-to-board reference pairs.
    static func build(entries: [BoardListEntry], references: [(from: String, to: String)]) -> BoardGraph {
        let ids = Set(entries.map(\.board.id))
        var children: [String: [BoardListEntry]] = [:]
        var roots: [BoardListEntry] = []
        for entry in entries {
            if let parent = entry.board.parentId, ids.contains(parent), parent != entry.board.id {
                children[parent, default: []].append(entry)
            } else {
                roots.append(entry)
            }
        }
        var nodes: [Node] = []
        var edges: [Edge] = []
        var nextLeafX: CGFloat = 0
        var visited = Set<String>()

        /// Places a subtree; returns the x of its root.
        func place(_ entry: BoardListEntry, depth: Int) -> CGFloat {
            visited.insert(entry.board.id)
            let kids = (children[entry.board.id] ?? []).filter { !visited.contains($0.board.id) }
            let x: CGFloat
            if kids.isEmpty || depth > 64 {
                x = nextLeafX
                nextLeafX += 1
            } else {
                let xs = kids.map { kid -> CGFloat in
                    edges.append(Edge(from: entry.board.id, to: kid.board.id, kind: .child))
                    return place(kid, depth: depth + 1)
                }
                x = ((xs.first ?? 0) + (xs.last ?? 0)) / 2
            }
            nodes.append(Node(id: entry.board.id, title: entry.board.title, depth: depth, itemCount: entry.itemCount,
                              position: CGPoint(x: x, y: CGFloat(depth))))
            return x
        }
        for root in roots where !visited.contains(root.board.id) {
            _ = place(root, depth: 0)
            nextLeafX += 0.5 // a little air between separate trees
        }
        var seen = Set<Edge>(edges)
        for reference in references where reference.from != reference.to && ids.contains(reference.from) && ids.contains(reference.to) {
            let edge = Edge(from: reference.from, to: reference.to, kind: .ref)
            // A reference along an existing child edge adds nothing.
            if seen.contains(Edge(from: reference.from, to: reference.to, kind: .child)) { continue }
            if seen.insert(edge).inserted { edges.append(edge) }
        }
        // Tree order (parents first) for stable drawing.
        let order = Dictionary(uniqueKeysWithValues: entries.enumerated().map { ($1.board.id, $0) })
        nodes.sort { (order[$0.id] ?? 0) < (order[$1.id] ?? 0) }
        return BoardGraph(nodes: nodes, edges: edges)
    }

    /// Reads the board list and every board's outgoing ref / wiki links.
    static func load(from store: LienzoStore) throws -> BoardGraph {
        try store.read {
            let entries = try store.boardList()
            var references: [(from: String, to: String)] = []
            for entry in entries {
                for link in try store.outgoingLinks(fromBoard: entry.board.id) where link.kind == .ref || link.kind == .wiki {
                    references.append((entry.board.id, link.targetBoardId))
                }
            }
            return build(entries: entries, references: references)
        }
    }
}
