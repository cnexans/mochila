import Foundation

/// Auto layout modes.
public enum LayoutMode: String, Codable, CaseIterable, Sendable {
    /// Rows in reading order.
    case grid
    /// Layered left-to-right layout following connections from roots.
    case tree
    /// Group by color, then a grid per group (groups side by side).
    case cluster
}

/// Pure layout algorithms over sized nodes. Positions are relative to (0, 0).
public enum LayoutEngine {
    public struct Node: Hashable, Sendable {
        public var id: String
        public var w: Double
        public var h: Double
        public var color: ItemColor?
        public init(id: String, w: Double, h: Double, color: ItemColor? = nil) {
            self.id = id; self.w = w; self.h = h; self.color = color
        }
    }

    public static let gap: Double = 40
    public static let layerGap: Double = 100
    public static let groupGap: Double = 120

    /// Row-major grid: nodes in order, wrapping when the row exceeds `rowWidth`; row height = tallest.
    public static func grid(_ nodes: [Node], rowWidth: Double = Geometry.minRowWidth) -> [String: (x: Double, y: Double)] {
        var result: [String: (Double, Double)] = [:]
        var x = 0.0, y = 0.0, rowH = 0.0
        for n in nodes {
            if x > 0 && x + n.w > rowWidth {
                x = 0; y += rowH + gap; rowH = 0
            }
            result[n.id] = (x, y)
            x += n.w + gap
            rowH = max(rowH, n.h)
        }
        return result
    }

    /// Layered tree layout (left to right). `edges` are (from, to) pairs among `nodes`. Roots are
    /// nodes without incoming edges (in input order); cycles fall back to the first unplaced node.
    /// Parents are vertically centered on their subtree.
    public static func tree(_ nodes: [Node], edges: [(String, String)]) -> [String: (x: Double, y: Double)] {
        let byId = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })  // like Kotlin associateBy
        var children: [String: [String]] = [:]
        var indegree: [String: Int] = [:]
        for (f, t) in edges where byId[f] != nil && byId[t] != nil && f != t {
            children[f, default: []].append(t)
            indegree[t, default: 0] += 1
        }
        // Spanning forest by BFS from roots.
        var layer: [String: Int] = [:]
        var treeChildren: [String: [String]] = [:]
        var roots: [String] = []
        func bfs(from root: String) {
            layer[root] = 0
            roots.append(root)
            var queue = [root]
            var head = 0
            while head < queue.count {
                let n = queue[head]; head += 1
                for c in children[n] ?? [] where layer[c] == nil {
                    layer[c] = layer[n]! + 1
                    treeChildren[n, default: []].append(c)
                    queue.append(c)
                }
            }
        }
        for n in nodes where (indegree[n.id] ?? 0) == 0 && layer[n.id] == nil { bfs(from: n.id) }
        for n in nodes where layer[n.id] == nil { bfs(from: n.id) }

        let maxLayer = layer.values.max() ?? 0
        var layerWidth = [Double](repeating: 0, count: maxLayer + 1)
        for n in nodes { layerWidth[layer[n.id]!] = max(layerWidth[layer[n.id]!], n.w) }
        var layerX = [Double](repeating: 0, count: maxLayer + 1)
        for l in stride(from: 1, through: maxLayer, by: 1) { layerX[l] = layerX[l - 1] + layerWidth[l - 1] + layerGap }

        var result: [String: (Double, Double)] = [:]
        var cursor = 0.0
        @discardableResult
        func place(_ id: String) -> (top: Double, bottom: Double) {
            let n = byId[id]!
            let x = layerX[layer[id]!]
            let kids = treeChildren[id] ?? []
            if kids.isEmpty {
                result[id] = (x, cursor)
                cursor += n.h + gap
                return (cursor - n.h - gap, cursor - gap)
            }
            var top = Double.greatestFiniteMagnitude, bottom = -Double.greatestFiniteMagnitude
            for k in kids {
                let span = place(k)
                top = min(top, span.top); bottom = max(bottom, span.bottom)
            }
            let y = max(top, (top + bottom) / 2 - n.h / 2)
            result[id] = (x, y)
            cursor = max(cursor, y + n.h + gap)
            return (min(top, y), max(bottom, y + n.h))
        }
        for r in roots {
            place(r)
            cursor += gap
        }
        return result
    }

    /// Groups by color (yellow, green, blue, red, purple, white, none), grid per group, groups placed
    /// left to right.
    public static func cluster(_ nodes: [Node]) -> [String: (x: Double, y: Double)] {
        let order: [ItemColor?] = [.yellow, .green, .blue, .red, .purple, .white, nil]
        var result: [String: (Double, Double)] = [:]
        var offsetX = 0.0
        for color in order {
            let group = nodes.filter { $0.color == color }
            guard !group.isEmpty else { continue }
            let cols = max(1, Int(Double(group.count).squareRoot().rounded(.up)))
            let maxW = group.map(\.w).max() ?? 0
            let width = Double(cols) * (maxW + gap) - gap
            let local = grid(group, rowWidth: width + 1)
            for (id, p) in local { result[id] = (p.x + offsetX, p.y) }
            offsetX += width + groupGap
        }
        return result
    }
}

extension Writer {
    /// Lays out cards of a board. Only `itemIds` move (default: all top-level cards; cards inside
    /// columns follow their column). The block keeps the top-left of the moved cards' bounding box,
    /// or goes below the other cards when it would overlap them. Returns the moved items.
    @discardableResult
    public func autoLayout(board boardId: String, mode: LayoutMode, itemIds: [String]? = nil) throws -> [Item] {
        _ = try store.requireBoard(boardId)
        let all = try store.items(in: boardId)
        let byId = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let frames = Geometry.frames(of: all)
        var selected: [Item]
        if let itemIds {
            selected = try itemIds.map { id in
                guard let i = byId[id] else { throw LienzoError.notFound("item on this board", id) }
                return i
            }.filter { frames[$0.id] != nil }
            // The same card may be named twice (id and prefix, id and title): it moves once.
            var seen: Set<String> = []
            selected = selected.filter { seen.insert($0.id).inserted }
        } else {
            selected = all.filter { frames[$0.id] != nil }
        }
        guard !selected.isEmpty else { return [] }
        selected.sort { ($0.y, $0.x) < ($1.y, $1.x) }
        let nodes = selected.map { LayoutEngine.Node(id: $0.id, w: frames[$0.id]!.w, h: frames[$0.id]!.h, color: $0.color) }
        let selectedIds = Set(selected.map(\.id))
        let positions: [String: (x: Double, y: Double)]
        switch mode {
        case .grid:
            positions = LayoutEngine.grid(nodes)
        case .cluster:
            positions = LayoutEngine.cluster(nodes)
        case .tree:
            let edges = try store.connections(in: boardId)
                .filter { selectedIds.contains($0.fromId) && selectedIds.contains($0.toId) }
                .map { ($0.fromId, $0.toId) }
            positions = LayoutEngine.tree(nodes, edges: edges)
        }
        let currentBox = Rect.boundingBox(selected.compactMap { frames[$0.id] }) ?? Rect(x: 0, y: 0, w: 0, h: 0)
        var origin = (x: currentBox.x, y: currentBox.y)
        let others = frames.filter { !selectedIds.contains($0.key) }.map(\.value)
        let laidOut = nodes.map { n in Rect(x: origin.x + positions[n.id]!.x, y: origin.y + positions[n.id]!.y, w: n.w, h: n.h) }
        if !others.isEmpty, laidOut.contains(where: { Geometry.overlaps($0, others) != nil }), let ob = Rect.boundingBox(others) {
            origin = (ob.x, ob.maxY + 80)
        }
        var moved: [Item] = []
        for i in selected {
            guard let p = positions[i.id] else { continue }
            var n = i
            n.x = (origin.x + p.x).rounded()
            n.y = (origin.y + p.y).rounded()
            let dx = n.x - i.x, dy = n.y - i.y
            moved.append(try commit(item: n, before: i))
            if i.kind == .column, dx != 0 || dy != 0 {
                for c in try store.columnChildren(i.id) {
                    var m = c; m.x += dx; m.y += dy
                    try commit(item: m, before: c)
                }
            }
        }
        return moved
    }
}
