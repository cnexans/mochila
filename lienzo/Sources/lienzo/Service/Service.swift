import Foundation
import LienzoCore

/// Operations shared by the CLI commands and the MCP tools. Each method maps to one command/tool,
/// performs at most ONE write (= one batch) and returns an `Output` (JSON + human text).
struct LienzoService {
    let store: LienzoStore
    /// Actor recorded on writes (`agent:cli`, `agent:<mcp client>`, `user`, …).
    let actor: String
    /// Default intent for the batch of a write.
    var intent: String?
    /// Fetch link previews (title, summary, image, icon) when adding links (`--no-fetch` turns it off).
    var fetchMetadata: Bool = true

    /// Link previewer: the network, or `LIENZO_HTTP_FIXTURES` recordings; off with `--no-fetch` or
    /// `LIENZO_NO_NETWORK=1` (fixtures still apply then).
    var fetcher: LinkPreviewer {
        fetchMetadata ? LinkPreviewer() : LinkPreviewer(isEnabled: false)
    }

    /// One write = one batch. `intent` overrides the service default.
    func write<T>(intent override: String? = nil, _ body: (Writer) throws -> T) throws -> WriteResult<T> {
        try store.write(actor: actor, intent: nonEmpty(override) ?? nonEmpty(intent), body)
    }

    /// Adds `batch`, `status` and `changes` to a payload object.
    func envelope<T>(_ result: WriteResult<T>, _ payload: [String: JSONValue]) -> JSONValue {
        var o = payload
        o["batch"] = .optString(result.batch?.id)
        o["status"] = .optString(result.batch?.status.rawValue)
        o["changes"] = .int(result.changeCount)
        return .object(o)
    }

    func nonEmpty(_ s: String?) -> String? {
        guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return s
    }

    // MARK: - Resolution helpers

    func resolve(_ ref: String, context: String? = nil) throws -> ResolvedRef {
        try store.resolve(ref, contextBoardId: context)
    }

    /// Resolves a reference that must designate a graph node (board or card); connections start from their `from` card.
    func resolveNode(_ ref: String) throws -> ResolvedRef {
        let r = try store.resolve(ref)
        if case .root = r {
            throw LienzoError(.invalid, "'/' is not a node", hint: "pass a board or card reference")
        }
        return r
    }

    /// Card reference, looked up in `boardId` when given (titles of cards on that board work).
    func item(_ ref: String, in boardId: String? = nil) throws -> Item {
        try store.resolveItem(ref, contextBoardId: boardId)
    }

    /// Target of a `ref` card: a board, or a card (`<board>#<card>`). Board cards target their board.
    func refTarget(_ ref: String) throws -> (board: Board, item: Item?) {
        switch try store.resolve(ref) {
        case .board(let b): return (b, nil)
        case .item(let i):
            if i.kind == .board, let linked = i.content.linkedBoardId, let b = try store.board(linked) { return (b, nil) }
            return (try store.requireBoard(i.boardId), i)
        case .root: throw LienzoError(.invalid, "cannot link to '/'", hint: "pass a board path, id or <board>#<card>")
        case .connection(let c): throw LienzoError(.invalid, "\(c.id) is a connection", hint: "link to a board or a card")
        }
    }

    func placement(at: (Double, Double)?, near: String?, dir: PlacementDirection?, boardId: String) throws -> Placement {
        if at != nil && near != nil { throw LienzoError(.invalid, "use either a position or near, not both") }
        if let at { return .at(x: at.0, y: at.1) }
        if let near {
            let anchor = try item(near, in: boardId)
            guard anchor.boardId == boardId else {
                throw LienzoError(.invalid, "near card \(anchor.id) is on another board", hint: "near must name a card on the same board")
            }
            return .near(itemId: anchor.id, direction: dir ?? .right)
        }
        return .auto
    }

    func title(of item: Item) -> String {
        (try? store.displayTitle(of: item)) ?? item.intrinsicTitle ?? item.kind.rawValue
    }

    func boardPath(_ boardId: String) -> String {
        (try? store.path(of: boardId)) ?? boardId
    }

    // MARK: - Boards (read)

    func boards() throws -> Output {
        let list = try store.boardList()
        let liveFolders = Set(try store.folders().map(\.id))
        let json: [JSONValue] = list.map { e in
            .object([
                "id": .string(e.board.id), "title": .string(e.board.title), "path": .string(e.path),
                "parentId": .optString(e.board.parentId), "depth": .int(e.depth), "itemCount": .int(e.itemCount),
                "childCount": .int(e.childCount), "permission": .string(e.board.permission.rawValue),
                "deepLink": .string(e.board.deepLink), "updatedBy": .string(e.board.updatedBy),
                "updatedAt": .number(e.board.updatedAt.timeIntervalSince1970),
                "folderId": .optString(e.depth == 0 && liveFolders.contains(e.board.folderId ?? "") ? e.board.folderId : nil),
            ])
        }
        func line(_ e: BoardListEntry, indent: String) -> String {
            var line = "\(indent)\(e.board.title)  \(Text.id(e.board.id)) · \(e.itemCount) card\(e.itemCount == 1 ? "" : "s")"
            if e.board.permission != .free { line += " · \(e.board.permission.rawValue)" }
            return line
        }
        var lines: [String] = []
        if liveFolders.isEmpty {
            for e in list { lines.append(line(e, indent: String(repeating: "  ", count: e.depth))) }
        } else {
            // Folders first (as in the sidebar), each board with its sub-boards below it.
            lines = try libraryLines { root, indent in
                guard let start = list.firstIndex(of: root) else { return [] }
                var out = [line(root, indent: indent)]
                for e in list[(start + 1)...] {
                    guard e.depth > 0 else { break }
                    out.append(line(e, indent: indent + String(repeating: "  ", count: e.depth)))
                }
                return out
            }
        }
        if lines.isEmpty { lines = ["(no boards — create one with: lienzo board new \"Title\")"] }
        return Output(json: .array(json), text: lines.joined(separator: "\n"))
    }

    /// Full board read. JSON: `{board, path, deepLink, items, connections, linked:[…]}` (linked boards up to `depth`).
    func show(_ ref: String, depth: Int = 0) throws -> Output {
        if try isRoot(ref) { return try rootListing(markdownTitle: true) }
        let board = try store.resolveBoard(ref)
        // Each linked board is visited once, so more levels than boards add nothing.
        let depth = min(max(0, depth), try store.boardList().count)
        let md = try store.renderMarkdown(boardId: board.id, depth: depth, wikiIssues: true)
        let root = try store.snapshot(of: board.id)
        var linked: [JSONValue] = []
        if depth > 0 {
            var seen: Set<String> = [board.id]
            var frontier = [root]
            for level in 1...depth {
                var next: [BoardSnapshot] = []
                for snap in frontier {
                    for it in snap.items where it.kind == .board || it.kind == .ref {
                        guard let target = it.content.linkedBoardId, !seen.contains(target),
                              try store.board(target) != nil else { continue }
                        seen.insert(target)
                        let s = try store.snapshot(of: target)
                        next.append(s)
                        linked.append(try snapshotJSON(s).merging(["depth": .int(level), "via": .string(it.id)]))
                    }
                }
                if next.isEmpty { break }
                frontier = next
            }
        }
        var json = try snapshotJSON(root)
        if depth > 0 { json = json.merging(["linked": .array(linked)]) }
        // Notes whose [[wiki links]] do not resolve (unresolved / ambiguous), keyed by note id.
        let issues = try store.wikiLinkIssues(inBoard: board.id)
        if !issues.isEmpty { json = json.merging(["wikiIssues": try .encode(issues)]) }
        return Output(json: json, text: md, markdown: md)
    }

    /// True when the reference is `/` (the virtual root above the root boards).
    func isRoot(_ ref: String) throws -> Bool {
        ref.trimmingCharacters(in: .whitespaces) == "/"
    }

    /// `ls /` and `show /`: the root boards. JSON `{"path":"/","boards":[{id,title,path,itemCount,childCount,…}]}`.
    func rootListing(markdownTitle: Bool) throws -> Output {
        let roots = try store.boardList().filter { $0.depth == 0 }
        let json: JSONValue = .object([
            "path": .string("/"),
            "boards": .array(roots.map { e in
                .object([
                    "id": .string(e.board.id), "kind": .string("board"), "title": .string(e.board.title),
                    "path": .string(e.path), "itemCount": .int(e.itemCount), "childCount": .int(e.childCount),
                    "permission": .string(e.board.permission.rawValue), "deepLink": .string(e.board.deepLink),
                ])
            }),
        ])
        var lines = markdownTitle ? ["# /", "", "\(roots.count) root board\(roots.count == 1 ? "" : "s")", ""]
                                  : ["/ · \(roots.count) root board\(roots.count == 1 ? "" : "s")"]
        for e in roots {
            let counts = "\(e.itemCount) card\(e.itemCount == 1 ? "" : "s") · \(e.childCount) sub-board\(e.childCount == 1 ? "" : "s")"
            lines.append(markdownTitle ? "- **\(e.board.title)** `\(e.board.id)` · \(counts)"
                                       : "  \(e.board.id)  board   \(Text.line(e.board.title, max: 60))  \(counts)")
        }
        if roots.isEmpty { lines.append(markdownTitle ? "_(no boards)_" : "  (no boards)") }
        let text = lines.joined(separator: "\n")
        return Output(json: json, text: text, markdown: markdownTitle ? text : nil)
    }

    func snapshotJSON(_ s: BoardSnapshot) throws -> JSONValue {
        .object([
            "board": try .encode(s.board), "path": .string(s.path), "deepLink": .string(s.board.deepLink),
            "items": try .encode(s.items), "connections": try .encode(s.connections),
        ])
    }

    func boardInfo(_ ref: String) throws -> Output {
        let board = try store.resolveBoard(ref)
        let info = try store.boardInfo(board.id)
        var lines = ["# \(info.board.title)", "\(Text.id(info.board.id)) · \(info.path) · permission: \(info.board.permission.rawValue) · \(info.itemCount) cards",
                     info.deepLink]
        lines.append("")
        lines.append("Children (\(info.children.count)):")
        for c in info.children { lines.append("  - \(c.title) \(Text.id(c.id))") }
        lines.append("Linked from (\(info.backlinks.count)):")
        for b in info.backlinks { lines.append("  - " + Render.backlink(b)) }
        lines.append("Links to (\(info.linksTo.count)):")
        for n in info.linksTo { lines.append("  - " + Render.node(n)) }
        return try Output(info, text: lines.joined(separator: "\n"))
    }

    // MARK: - Navigation

    func tree(_ path: String?, depth: Int?) throws -> Output {
        var rootId: String?
        if let path, path != "/" { rootId = try store.resolveBoard(path).id }
        let nodes = try store.tree(from: rootId, depth: depth)
        var lines: [String] = []
        if rootId == nil, !(try store.folders()).isEmpty {
            // Folders as the sidebar shows them; the JSON stays the board tree (each root board once).
            let byId = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0) })
            lines = try libraryLines { e, indent in
                guard let n = byId[e.board.id] else { return [] }
                var out: [String] = []
                Render.tree(n, prefix: indent, isLast: true, isRoot: true, into: &out)
                return out
            }
        } else {
            for (i, n) in nodes.enumerated() {
                Render.tree(n, prefix: "", isLast: i == nodes.count - 1, isRoot: true, into: &lines)
            }
        }
        if lines.isEmpty { lines = ["(no boards)"] }
        return try Output(nodes, text: lines.joined(separator: "\n"))
    }

    func ls(_ ref: String) throws -> Output {
        if try isRoot(ref) { return try rootListing(markdownTitle: false) }
        let board = try store.resolveBoard(ref)
        let rows = try store.list(board: board.id)
        let path = try store.path(of: board.id)
        let json: JSONValue = .object([
            "board": .object(["id": .string(board.id), "title": .string(board.title), "path": .string(path),
                              "permission": .string(board.permission.rawValue)]),
            "items": try .encode(rows),
        ])
        var lines = ["\(path) \(Text.id(board.id)) · \(rows.count) card\(rows.count == 1 ? "" : "s")"]
        for r in rows {
            let indent = r.columnId != nil ? "    " : "  "
            var line = "\(indent)\(r.id)  \(Text.pad(r.kind.rawValue, 6))  \(Text.line(r.title, max: 60))"
            var extras: [String] = []
            if let c = r.color { extras.append(c.rawValue) }
            if r.outConnections > 0 || r.inConnections > 0 { extras.append("→\(r.outConnections) ←\(r.inConnections)") }
            if let ct = r.columnTitle { extras.append("in \(ct)") }
            if let ch = r.children { extras.append("\(ch.count) inside") }
            if let u = r.url { extras.append(u) }
            if let lb = r.linkedBoardId {
                extras.append((r.kind == .board ? "▸ " : "↗ ") + boardPath(lb) + (r.linkedItemId.map { "#\($0)" } ?? "")
                              + (r.targetDeleted == true ? " (deleted)" : ""))
            }
            if !extras.isEmpty { line += "  [" + extras.joined(separator: " · ") + "]" }
            lines.append(line)
        }
        return Output(json: json, text: lines.joined(separator: "\n"))
    }

    func cat(_ ref: String) throws -> Output {
        let resolved = try store.resolve(ref)
        let itemId: String
        switch resolved {
        case .item(let i): itemId = i.id
        case .board(let b):
            throw LienzoError(.invalid, "'\(ref)' is a board (\(b.id)), not a card",
                              hint: "use 'lienzo show \(b.id)' to read a board or 'lienzo board info \(b.id)'")
        case .connection(let c):
            throw LienzoError(.invalid, "'\(ref)' is a connection (\(c.fromId) → \(c.toId))", hint: "cat a card id instead")
        case .root:
            throw LienzoError(.invalid, "'/' is not a card", hint: "use 'lienzo tree' to list boards")
        }
        let d = try store.detail(of: itemId)
        return try Output(d, text: Render.detail(d, service: self))
    }

    func neighbors(_ ref: String, depth: Int, direction: TraversalDirection) throws -> Output {
        guard depth >= 1 else { throw LienzoError(.invalid, "depth must be >= 1") }
        let start = try resolveNode(ref)
        let hits = try store.neighbors(of: start, depth: depth, direction: direction)
        var lines = hits.map(Render.neighbor)
        if lines.isEmpty { lines = ["(no neighbors)"] }
        return try Output(hits, text: lines.joined(separator: "\n"))
    }

    func backlinks(_ ref: String) throws -> Output {
        let target = try resolveNode(ref)
        let links = try store.backlinks(to: target)
        var lines = links.map(Render.backlink)
        if lines.isEmpty { lines = ["(no backlinks)"] }
        return try Output(links, text: lines.joined(separator: "\n"))
    }

    func path(from: String, to: String, directed: Bool) throws -> Output {
        let a = try resolveNode(from)
        let b = try resolveNode(to)
        let steps = try store.shortestPath(from: a, to: b, directed: directed)
        return try Output(steps, text: Render.path(steps))
    }

    // MARK: - Search & activity

    func search(_ query: String, board: String?, kind: ItemKind?, limit: Int) throws -> Output {
        let boardId = try board.map { try store.resolveBoard($0).id }
        let hits = try store.search(query, boardId: boardId, kind: kind, limit: max(1, limit))
        var lines: [String] = []
        for h in hits {
            let k = h.entity == .board ? "board" : (h.kind?.rawValue ?? "item")
            lines.append("[\(k)] \(Text.line(h.title, max: 60)) \(Text.id(h.id)) · \(h.boardPath)")
            if let s = h.snippet, !s.isEmpty { lines.append("    \(Text.line(s, max: 100))") }
        }
        if lines.isEmpty { lines = ["(no results)"] }
        return try Output(hits, text: lines.joined(separator: "\n"))
    }

    /// Compact change description (no before/after snapshots).
    func changeSummary(_ c: Change) -> JSONValue {
        var o: [String: JSONValue] = [
            "seq": .int(c.seq), "op": .string(c.op.rawValue), "entity": .string(c.entity.rawValue),
            "entityId": .string(c.entityId), "boardId": .optString(c.boardId), "actor": .string(c.actor),
            "at": .number(c.at.timeIntervalSince1970),
        ]
        let snap = c.after ?? c.before
        switch c.entity {
        case .board, .folder:
            o["title"] = .optString(snap?["title"]?.stringValue)
        case .item:
            if let snap, let it = try? snap.decode(Item.self) {
                o["kind"] = .string(it.kind.rawValue)
                o["title"] = .string(title(of: it))
            }
        case .connection:
            if let snap {
                o["fromId"] = .optString(snap["fromId"]?.stringValue)
                o["toId"] = .optString(snap["toId"]?.stringValue)
                if let l = snap["label"]?.stringValue { o["label"] = .string(l) }
            }
        }
        return .object(o)
    }

    func activity(board: String?, since: Int, limit: Int, full: Bool) throws -> Output {
        let boardId = try board.map { try store.resolveBoard($0).id }
        let entries = try store.activity(boardId: boardId, since: max(0, since), limit: max(1, limit))
        var json: [JSONValue] = []
        var lines: [String] = []
        for a in entries {
            let changes: JSONValue = full ? try .encode(a.changes) : .array(a.changes.map(changeSummary))
            json.append(.object([
                "batch": try .encode(a.batch), "boardIds": try .encode(a.boardIds), "counts": try .encode(a.counts),
                "firstSeq": .int(a.firstSeq), "lastSeq": .int(a.lastSeq), "changes": changes,
            ]))
            lines.append(Render.batchLine(a.batch) + " · " + Text.counts(a.counts))
            for c in a.changes.prefix(30) {
                let s = changeSummary(c)
                let what = s["title"]?.stringValue.map { " " + Text.quote(Text.line($0, max: 50)) } ?? ""
                lines.append("    #\(c.seq) \(c.op.rawValue) \(c.entity.rawValue) \(c.entityId)\(what)")
            }
            if a.changes.count > 30 { lines.append("    … \(a.changes.count - 30) more") }
        }
        if lines.isEmpty { lines = ["(no activity)"] }
        return Output(json: .array(json), text: lines.joined(separator: "\n"))
    }

    func batches(status: BatchStatus?, actor filterActor: String?, board: String?, limit: Int) throws -> Output {
        let boardId = try board.map { try store.resolveBoard($0).id }
        let actorFilter = filterActor.map { Actor.normalize($0) }
        let list = try store.batches(status: status, actor: actorFilter, boardId: boardId, limit: max(1, limit))
        var json: [JSONValue] = []
        var lines: [String] = []
        for b in list {
            let act = try store.batchActivity(b.id)
            json.append(try JSONValue.encode(b).merging([
                "counts": try .encode(act.counts), "boardIds": try .encode(act.boardIds), "changes": .int(act.changes.count),
            ]))
            lines.append(Render.batchLine(b) + " · " + Text.counts(act.counts))
        }
        if lines.isEmpty { lines = ["(no batches)"] }
        return Output(json: .array(json), text: lines.joined(separator: "\n"))
    }
}
