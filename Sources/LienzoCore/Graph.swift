import Foundation

/// Edge kinds of the navigation graph.
public enum GraphEdgeKind: String, Codable, CaseIterable, Sendable {
    /// Parent board -> child board; board card -> its board.
    case child
    /// Reference card -> target board/card.
    case ref
    /// Note -> `[[wiki]]`/deep-link target.
    case wiki
    /// Card -> card (labeled connection).
    case connection
    /// Board -> card on it; column -> card in it.
    case contains
}

/// Traversal direction for `neighbors`.
public enum TraversalDirection: String, Codable, CaseIterable, Sendable {
    case `in`, out, both
}

/// A node of the navigation graph (board or card).
public struct GraphNode: Codable, Hashable, Sendable {
    public var entity: EntityType
    public var id: String
    /// Board id (the board itself for boards; the containing board for cards).
    public var boardId: String
    public var title: String
    /// Card kind (nil for boards).
    public var kind: ItemKind?
    /// Path of the board (for cards: of the containing board).
    public var path: String

    public var ref: EntityRef { EntityRef(entity: entity, id: id) }
}

/// A node reached by `neighbors`.
public struct NeighborHit: Codable, Hashable, Sendable {
    public var node: GraphNode
    /// Hops from the start node (1 = direct neighbor).
    public var depth: Int
    /// Edge used to reach the node.
    public var via: GraphEdgeKind
    /// `out` if the edge points from `from` to `node`, `in` if it points from `node` to `from`.
    public var direction: TraversalDirection
    /// Node the edge came from.
    public var from: EntityRef
    /// Connection label, if any.
    public var label: String?
}

/// One step of a `path` result. The first step has no `via`.
public struct PathStep: Codable, Hashable, Sendable {
    public var node: GraphNode
    public var via: GraphEdgeKind?
    /// Direction of the edge relative to the walk (`out` = followed forward, `in` = backward).
    public var direction: TraversalDirection?
    public var label: String?
}

/// Board hierarchy node for `tree`.
public struct TreeNode: Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var path: String
    public var permission: BoardPermission
    public var itemCount: Int
    /// Child boards (empty beyond the requested depth; see `truncated`).
    public var children: [TreeNode]
    /// Reference cards on this board shown as `↗` leaves.
    public var refs: [TreeRef]
    /// True when children exist but were cut by the depth limit.
    public var truncated: Bool
}

/// `↗` leaf of a tree: a ref card and its target.
public struct TreeRef: Codable, Hashable, Sendable {
    public var itemId: String
    public var targetBoardId: String
    public var targetItemId: String?
    public var title: String
    public var targetPath: String
}

/// One card in `ls`.
public struct ItemSummary: Codable, Hashable, Sendable {
    public var id: String
    public var kind: ItemKind
    public var title: String
    public var color: ItemColor?
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double?
    public var outConnections: Int
    public var inConnections: Int
    /// Column containing the card.
    public var columnId: String?
    public var columnTitle: String?
    /// For columns: ids of the cards inside, in order.
    public var children: [String]?
    /// link/video URL.
    public var url: String?
    /// board/ref target.
    public var linkedBoardId: String?
    public var linkedItemId: String?
    public var updatedBy: String
    public var updatedAt: Date
    /// Ref cards only: `true` when the target board or card was deleted (the app draws it as
    /// "Tablero eliminado"). Omitted otherwise.
    public var targetDeleted: Bool? = nil
}

/// Full card read for `cat`.
public struct ItemDetail: Codable, Hashable, Sendable {
    public var item: Item
    public var title: String
    public var boardPath: String
    public var boardTitle: String
    public var columnId: String?
    public var columnTitle: String?
    /// Direct neighbors (depth 1, both directions, all edge kinds, excluding the containing board).
    public var neighbors: [NeighborHit]
    /// Asset metadata for images.
    public var asset: Asset?
    public var deepLink: String
    /// Notes: `[[wiki links]]` that do not resolve to exactly one target (omitted when none).
    public var wikiIssues: [WikiLinkIssue]?
}

/// An incoming link for `backlinks`.
public struct Backlink: Codable, Hashable, Sendable {
    public var kind: LinkKind
    public var sourceBoardId: String
    public var sourceBoardPath: String
    public var sourceItemId: String?
    /// Title of the source card (or board for child links without card).
    public var sourceTitle: String
    /// Context: note line containing the wiki link, connection label, etc.
    public var snippet: String?
    public var targetBoardId: String
    public var targetItemId: String?
}

/// Board info panel ("Este tablero").
public struct BoardInfo: Codable, Hashable, Sendable {
    public var board: Board
    public var path: String
    public var deepLink: String
    public var itemCount: Int
    public var children: [Board]
    /// "Enlazado desde": backlinks (ref/wiki/child) to the board or any of its cards.
    public var backlinks: [Backlink]
    /// "Enlaza a": distinct ref/wiki targets of this board's cards outside the board.
    public var linksTo: [GraphNode]
}

/// In-memory snapshot of the navigation graph.
struct GraphIndex {
    struct Edge: Hashable { var to: EntityRef; var kind: GraphEdgeKind; var label: String? }
    var nodes: [EntityRef: GraphNode] = [:]
    var out: [EntityRef: [Edge]] = [:]
    var incoming: [EntityRef: [Edge]] = [:]

    mutating func add(_ from: EntityRef, _ to: EntityRef, _ kind: GraphEdgeKind, _ label: String? = nil) {
        guard nodes[from] != nil, nodes[to] != nil, from != to else { return }
        out[from, default: []].append(Edge(to: to, kind: kind, label: label))
        incoming[to, default: []].append(Edge(to: from, kind: kind, label: label))
    }

    func edges(of n: EntityRef, dir: TraversalDirection) -> [(Edge, TraversalDirection)] {
        var r: [(Edge, TraversalDirection)] = []
        if dir != .in { r += (out[n] ?? []).map { ($0, .out) } }
        if dir != .out { r += (incoming[n] ?? []).map { ($0, .in) } }
        return r
    }
}

extension LienzoStore {
    func graphIndex() throws -> GraphIndex {
        try read {
            var g = GraphIndex()
            let list = try boardList()
            var paths: [String: String] = [:]
            for e in list {
                paths[e.board.id] = e.path
                let r = EntityRef(entity: .board, id: e.board.id)
                g.nodes[r] = GraphNode(entity: .board, id: e.board.id, boardId: e.board.id, title: e.board.title, kind: nil, path: e.path)
            }
            let items = try allItems().filter { paths[$0.boardId] != nil }
            let byId = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
            for i in items {
                g.nodes[EntityRef(entity: .item, id: i.id)] = GraphNode(entity: .item, id: i.id, boardId: i.boardId,
                                                                        title: try displayTitle(of: i), kind: i.kind,
                                                                        path: paths[i.boardId] ?? "/")
            }
            for e in list {
                if let p = e.board.parentId { g.add(EntityRef(entity: .board, id: p), EntityRef(entity: .board, id: e.board.id), .child) }
            }
            for i in items {
                let me = EntityRef(entity: .item, id: i.id)
                g.add(EntityRef(entity: .board, id: i.boardId), me, .contains)
                if let p = i.parentItemId, byId[p] != nil { g.add(EntityRef(entity: .item, id: p), me, .contains) }
                switch i.kind {
                case .board:
                    if let b = i.content.linkedBoardId { g.add(me, EntityRef(entity: .board, id: b), .child) }
                case .ref:
                    if let t = i.content.linkedItemId, byId[t] != nil {
                        g.add(me, EntityRef(entity: .item, id: t), .ref)
                    } else if let b = i.content.linkedBoardId {
                        g.add(me, EntityRef(entity: .board, id: b), .ref)
                    }
                default: break
                }
            }
            for row in try db.query("SELECT source_item_id, target_board_id, target_item_id FROM links WHERE kind = 'wiki'") {
                guard let s = row.string("source_item_id"), let tb = row.string("target_board_id") else { continue }
                let target = row.string("target_item_id").map { EntityRef(entity: .item, id: $0) } ?? EntityRef(entity: .board, id: tb)
                g.add(EntityRef(entity: .item, id: s), target, .wiki)
            }
            for row in try db.query("SELECT from_id, to_id, label FROM connections WHERE deleted = 0") {
                guard let f = row.string("from_id"), let t = row.string("to_id") else { continue }
                g.add(EntityRef(entity: .item, id: f), EntityRef(entity: .item, id: t), .connection, row.string("label"))
            }
            return g
        }
    }

    private func entityRef(_ r: ResolvedRef) throws -> EntityRef {
        switch r {
        case .board(let b): return EntityRef(entity: .board, id: b.id)
        case .item(let i): return EntityRef(entity: .item, id: i.id)
        case .connection(let c): return EntityRef(entity: .item, id: c.fromId)
        case .root: throw LienzoError(.invalid, "'/' is not a graph node")
        }
    }

    // MARK: tree

    /// Board hierarchy from `rootBoardId` (nil = all roots) down to `depth` levels of children
    /// (nil = unlimited; 0 = only the given level). Reference cards appear as `refs` leaves.
    public func tree(from rootBoardId: String? = nil, depth: Int? = nil) throws -> [TreeNode] {
        try read {
            let list = try boardList()
            var counts: [String: Int] = [:], byParent: [String: [BoardListEntry]] = [:]
            var roots: [BoardListEntry] = []
            for e in list {
                counts[e.board.id] = e.itemCount
                if e.depth == 0 { roots.append(e) } else if let p = e.board.parentId { byParent[p, default: []].append(e) }
            }
            let paths = Dictionary(uniqueKeysWithValues: list.map { ($0.board.id, $0.path) })
            var refsByBoard: [String: [TreeRef]] = [:]
            for row in try db.query("SELECT \(itemColumns) FROM items WHERE deleted = 0 AND kind = 'ref' ORDER BY y, x") {
                let i = Item(row: row)
                guard let t = i.content.linkedBoardId, let tp = paths[t] else { continue }
                var title = try targetTitle(boardId: t, itemId: i.content.linkedItemId)
                var targetPath = tp
                if i.content.linkedItemId != nil { targetPath += "#\(title)"; title = try displayTitle(of: i) }
                refsByBoard[i.boardId, default: []].append(TreeRef(itemId: i.id, targetBoardId: t, targetItemId: i.content.linkedItemId,
                                                                    title: title, targetPath: targetPath))
            }
            func build(_ e: BoardListEntry, level: Int) -> TreeNode {
                let kids = byParent[e.board.id] ?? []
                let cut = depth.map { level >= $0 } ?? false
                return TreeNode(id: e.board.id, title: e.board.title, path: e.path, permission: e.board.permission,
                                itemCount: e.itemCount, children: cut ? [] : kids.map { build($0, level: level + 1) },
                                refs: refsByBoard[e.board.id] ?? [], truncated: cut && !kids.isEmpty)
            }
            if let rootBoardId {
                guard let e = list.first(where: { $0.board.id == rootBoardId }) else { throw LienzoError.notFound("board", rootBoardId) }
                return [build(e, level: 0)]
            }
            return roots.map { build($0, level: 0) }
        }
    }

    // MARK: ls / cat

    /// Cards of a board in reading order (columns first by x, then cards by y, x), with connection
    /// counts and column membership.
    public func list(board boardId: String) throws -> [ItemSummary] {
        try read {
            _ = try requireBoard(boardId)
            let items = try items(in: boardId)
            let conns = try connections(in: boardId)
            var outC: [String: Int] = [:], inC: [String: Int] = [:]
            for c in conns { outC[c.fromId, default: 0] += 1; inC[c.toId, default: 0] += 1 }
            let byId = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
            var children: [String: [Item]] = [:]
            for i in items { if let p = i.parentItemId, byId[p] != nil { children[p, default: []].append(i) } }
            for k in children.keys { children[k]!.sort { $0.sortIndex < $1.sortIndex } }
            var ordered: [Item] = []
            let top = items.filter { $0.parentItemId == nil || byId[$0.parentItemId!] == nil }
                .sorted { ($0.y, $0.x) < ($1.y, $1.x) }
            for i in top {
                ordered.append(i)
                if i.kind == .column { ordered += children[i.id] ?? [] }
            }
            return try ordered.map { i in
                let col = i.parentItemId.flatMap { byId[$0] }
                return ItemSummary(id: i.id, kind: i.kind, title: try displayTitle(of: i), color: i.color, x: i.x, y: i.y,
                                   w: i.w, h: i.h, outConnections: outC[i.id] ?? 0, inConnections: inC[i.id] ?? 0,
                                   columnId: col?.id, columnTitle: col?.content.title,
                                   children: i.kind == .column ? (children[i.id] ?? []).map(\.id) : nil,
                                   url: i.content.url, linkedBoardId: i.content.linkedBoardId,
                                   linkedItemId: i.content.linkedItemId, updatedBy: i.updatedBy, updatedAt: i.updatedAt,
                                   targetDeleted: try refTargetDeleted(i) ? true : nil)
            }
        }
    }

    /// Full card read with board path and direct neighbors.
    public func detail(of itemId: String) throws -> ItemDetail {
        let item = try requireItem(itemId)
        let board = try requireBoard(item.boardId)
        let col = try item.parentItemId.flatMap { try self.item($0) }
        let hits = try neighbors(of: .item(item), depth: 1, direction: .both)
            .filter { !($0.node.entity == .board && $0.node.id == item.boardId && $0.via == .contains) }
        let asset = try item.content.assetId.flatMap { try self.asset($0) }
        let issues = try wikiLinkIssues(of: item)
        return ItemDetail(item: item, title: try displayTitle(of: item), boardPath: try path(of: board.id),
                          boardTitle: board.title, columnId: col?.id, columnTitle: col?.content.title,
                          neighbors: hits, asset: asset, deepLink: item.deepLink,
                          wikiIssues: issues.isEmpty ? nil : issues)
    }

    // MARK: neighbors / path

    /// Breadth-first neighbors of a board or card over all edge kinds, crossing boards (entering a
    /// board yields its cards as the next hop). Results are ordered by depth; the start is excluded.
    public func neighbors(of start: ResolvedRef, depth: Int = 1, direction: TraversalDirection = .both) throws -> [NeighborHit] {
        let g = try graphIndex()
        let origin = try entityRef(start)
        guard g.nodes[origin] != nil else { throw LienzoError.notFound("node", origin.id) }
        var visited: Set<EntityRef> = [origin]
        var frontier: [EntityRef] = [origin]
        var hits: [NeighborHit] = []
        let maxDepth = max(1, depth)
        for level in 1...maxDepth {
            var next: [EntityRef] = []
            for n in frontier {
                for (edge, dir) in g.edges(of: n, dir: direction) where !visited.contains(edge.to) {
                    visited.insert(edge.to)
                    next.append(edge.to)
                    hits.append(NeighborHit(node: g.nodes[edge.to]!, depth: level, via: edge.kind, direction: dir, from: n, label: edge.label))
                }
            }
            if next.isEmpty { break }
            frontier = next
        }
        return hits
    }

    /// Shortest path between two nodes (BFS). Undirected by default; with `directed`, only follows
    /// edges forward. Throws `not_found` when no path exists.
    public func shortestPath(from: ResolvedRef, to: ResolvedRef, directed: Bool = false) throws -> [PathStep] {
        let g = try graphIndex()
        let a = try entityRef(from), b = try entityRef(to)
        guard let startNode = g.nodes[a] else { throw LienzoError.notFound("node", a.id) }
        guard g.nodes[b] != nil else { throw LienzoError.notFound("node", b.id) }
        if a == b { return [PathStep(node: startNode, via: nil, direction: nil, label: nil)] }
        var prev: [EntityRef: (EntityRef, GraphIndex.Edge, TraversalDirection)] = [:]
        var visited: Set<EntityRef> = [a]
        var queue: [EntityRef] = [a]
        var head = 0
        outer: while head < queue.count {
            let n = queue[head]; head += 1
            for (edge, dir) in g.edges(of: n, dir: directed ? .out : .both) where !visited.contains(edge.to) {
                visited.insert(edge.to)
                prev[edge.to] = (n, edge, dir)
                if edge.to == b { break outer }
                queue.append(edge.to)
            }
        }
        guard prev[b] != nil else {
            throw LienzoError(.notFound, "no path from \(a.id) to \(b.id)", hint: directed ? "try an undirected search" : nil)
        }
        var steps: [PathStep] = []
        var cur = b
        while let (p, edge, dir) = prev[cur] {
            steps.append(PathStep(node: g.nodes[cur]!, via: edge.kind, direction: dir, label: edge.label))
            cur = p
        }
        steps.append(PathStep(node: startNode, via: nil, direction: nil, label: nil))
        return steps.reversed()
    }

    // MARK: backlinks

    /// Incoming `ref`/`wiki`/`child` links to a board (to the board itself, not its cards), or
    /// `ref`/`wiki`/`connection` links to a card. Only live sources are returned.
    public func backlinks(to target: ResolvedRef) throws -> [Backlink] {
        try read {
            let links: [Link]
            switch target {
            case .board(let b): links = try incomingLinks(toBoard: b.id).filter { $0.kind != .connection }
            case .item(let i): links = try incomingLinks(toItem: i.id)
            case .connection(let c): links = try incomingLinks(toItem: c.toId)
            case .root: throw LienzoError(.invalid, "'/' has no backlinks")
            }
            return try links.compactMap { try backlink(for: $0) }
        }
    }

    func backlink(for l: Link) throws -> Backlink? {
        guard try board(l.sourceBoardId) != nil else { return nil }
        var title = try board(l.sourceBoardId)?.title ?? l.sourceBoardId
        var snippet: String?
        if let sid = l.sourceItemId {
            guard let src = try item(sid) else { return nil }
            title = try displayTitle(of: src)
            switch l.kind {
            case .wiki:
                let text = src.content.text ?? ""
                let line = MarkdownText.lines(text, omittingEmpty: true).first { $0.contains("[[") || $0.contains("lienzo://") }
                snippet = line.map { MarkdownText.snippet(String($0)) }
            case .connection:
                let conn = try connections(of: sid).first { $0.fromId == sid && $0.toId == l.targetItemId }
                snippet = conn?.label
            case .ref:
                snippet = "↗ \(title)"
            case .child:
                snippet = nil
            }
        }
        return Backlink(kind: l.kind, sourceBoardId: l.sourceBoardId, sourceBoardPath: try path(of: l.sourceBoardId),
                        sourceItemId: l.sourceItemId, sourceTitle: title, snippet: snippet,
                        targetBoardId: l.targetBoardId, targetItemId: l.targetItemId)
    }

    // MARK: board info

    /// Data for the board info panel: path, children, backlinks to the board or its cards, and
    /// distinct outgoing ref/wiki targets.
    public func boardInfo(_ boardId: String) throws -> BoardInfo {
        try read {
            let b = try requireBoard(boardId)
            let incoming = try incomingLinks(toBoard: boardId, includeItems: true)
                .filter { $0.kind != .connection && $0.sourceBoardId != boardId }
            let back = try incoming.compactMap { try backlink(for: $0) }
            var targets: [GraphNode] = []
            var seen: Set<String> = []
            for l in try outgoingLinks(fromBoard: boardId) where l.kind == .ref || l.kind == .wiki {
                guard l.targetBoardId != boardId || l.targetItemId != nil else { continue }
                let key = l.targetBoardId + "#" + (l.targetItemId ?? "")
                guard !seen.contains(key), let tb = try board(l.targetBoardId) else { continue }
                seen.insert(key)
                if let tid = l.targetItemId, let ti = try item(tid) {
                    targets.append(GraphNode(entity: .item, id: ti.id, boardId: ti.boardId, title: try displayTitle(of: ti),
                                             kind: ti.kind, path: try path(of: ti.boardId)))
                } else {
                    targets.append(GraphNode(entity: .board, id: tb.id, boardId: tb.id, title: tb.title, kind: nil,
                                             path: try path(of: tb.id)))
                }
            }
            return BoardInfo(board: b, path: try path(of: boardId), deepLink: b.deepLink, itemCount: try itemCount(in: boardId),
                             children: try children(of: boardId), backlinks: back, linksTo: targets)
        }
    }
}
