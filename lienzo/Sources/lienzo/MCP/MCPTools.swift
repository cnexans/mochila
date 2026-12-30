import Foundation
import LienzoCore

/// An MCP tool: metadata for `tools/list` and a handler for `tools/call`.
struct MCPTool {
    let name: String
    let title: String
    let description: String
    let inputSchema: JSONValue
    /// True for tools that never write.
    let readOnly: Bool
    /// True for tools that may delete or overwrite user content.
    let destructive: Bool
    /// Returns the text content of the result (JSON or markdown).
    let handler: (ToolArguments, LienzoService) throws -> String

    var listing: JSONValue {
        .object([
            "name": .string(name),
            "title": .string(title),
            "description": .string(description),
            "inputSchema": inputSchema,
            "annotations": .object([
                "title": .string(title),
                "readOnlyHint": .bool(readOnly),
                "destructiveHint": .bool(destructive),
                "idempotentHint": .bool(readOnly),
                "openWorldHint": .bool(false),
            ]),
        ])
    }
}

/// The Lienzo tool catalog.
enum MCPTools {
    static func json(_ output: Output) -> String { Console.jsonLine(output.json) }

    static let all: [MCPTool] = [
        listBoards, readBoard, createBoard, addItems, updateItems, connect, disconnect, delete, applyPlan, autoLayout,
        search, recentActivity, undoBatch, getTree, listItems, getItem, neighbors, backlinks, findPath, linkBoard, moveBoard,
        refreshLink, listFolders, createFolder, renameFolder, moveFolder, deleteFolder,
    ]

    static let byName: [String: MCPTool] = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0) })

    // MARK: - Read tools

    static let listBoards = MCPTool(
        name: "list_boards", title: "List boards",
        description: """
        List every board in the user's Lienzo library in tree order: id, title, path, depth, itemCount, childCount, \
        permission (free = you may edit, confirm = your edits wait for the user's approval, readonly = do not edit). \
        Start here to find where things live; use get_tree for the hierarchy with reference cards.
        """,
        inputSchema: Schema.object([:]), readOnly: true, destructive: false
    ) { _, s in json(try s.boards()) }

    static let readBoard = MCPTool(
        name: "read_board", title: "Read board",
        description: """
        Read a whole board before changing it. format "md" (default) returns a compact outline: every card with its \
        kind, title, `id` and color, grouped by column, plus all connections — best for understanding the board. \
        format "json" returns full items (x, y, w, h, content) and connections — use it when you need exact \
        positions. depth > 0 also includes the child/reference boards it links to, that many levels deep. \
        [[wiki links]] in notes that do not resolve are flagged (md: "⚠ wiki link … unresolved|ambiguous"; json: wikiIssues).
        """,
        inputSchema: Schema.object([
            "board": Schema.string(Schema.boardRef),
            "format": Schema.string("md (readable outline, default) or json (full data with positions).", enum: ["md", "json"], default: "md"),
            "depth": Schema.integer("Levels of linked child/ref boards to include (0 = only this board).", minimum: 0, maximum: 5, default: 0),
        ], required: ["board"]),
        readOnly: true, destructive: false
    ) { a, s in
        let out = try s.show(try a.requireString("board"), depth: try a.int("depth") ?? 0)
        let format = try a.string("format")?.lowercased() ?? "md"
        guard format == "md" || format == "json" else { throw LienzoError(.invalid, "format must be md or json") }
        return format == "json" ? json(out) : (out.markdown ?? out.text)
    }

    static let getTree = MCPTool(
        name: "get_tree", title: "Board tree",
        description: """
        Board hierarchy as nested nodes {id, title, path, permission, itemCount, children, refs, truncated}. \
        refs are reference cards (↗) on that board pointing to other boards/cards. Omit path for all root boards.
        """,
        inputSchema: Schema.object([
            "path": Schema.string("Start board (\(Schema.boardRef)) Omit or \"/\" for all roots."),
            "depth": Schema.integer("Levels of child boards to include (omit = all, 0 = only the start level).", minimum: 0),
        ]),
        readOnly: true, destructive: false
    ) { a, s in json(try s.tree(try a.string("path"), depth: try a.int("depth"))) }

    static let listItems = MCPTool(
        name: "list_items", title: "List cards",
        description: """
        Cards of one board in reading order (cards inside a column right after it): id, kind, title, color, x, y, w, \
        outConnections, inConnections, columnId/columnTitle, url, linkedBoardId. Lighter than read_board when you \
        only need ids and titles.
        """,
        inputSchema: Schema.object(["board": Schema.string(Schema.boardRef)], required: ["board"]),
        readOnly: true, destructive: false
    ) { a, s in json(try s.ls(try a.requireString("board"))) }

    static let getItem = MCPTool(
        name: "get_item", title: "Get card",
        description: "One card in full: content (text/url/title/summary...), position, board path, column, deep link, image asset metadata and its direct neighbors (connections, refs, wiki links). wikiIssues lists [[wiki links]] that do not resolve (unresolved / ambiguous with candidates).",
        inputSchema: Schema.object(["item": Schema.string(Schema.cardRef)], required: ["item"]),
        readOnly: true, destructive: false
    ) { a, s in json(try s.cat(try a.requireString("item"))) }

    static let neighbors = MCPTool(
        name: "neighbors", title: "Neighbors",
        description: """
        Breadth-first walk from a card or board over every edge kind — connection (labeled arrows), ref (reference \
        cards), wiki ([[links]] in notes), child (sub-boards), contains (board → its cards) — crossing boards. \
        Returns hits {node, depth, via, direction, from, label} ordered by depth.
        """,
        inputSchema: Schema.object([
            "ref": Schema.string(Schema.nodeRef),
            "depth": Schema.integer("Maximum hops.", minimum: 1, maximum: 6, default: 1),
            "dir": Schema.string("Follow edges out of the node, into it, or both.", enum: ["in", "out", "both"], default: "both"),
        ], required: ["ref"]),
        readOnly: true, destructive: false
    ) { a, s in
        json(try s.neighbors(try a.requireString("ref"), depth: try a.int("depth") ?? 1,
                             direction: try a.enumValue("dir", TraversalDirection.self) ?? .both))
    }

    static let backlinks = MCPTool(
        name: "backlinks", title: "Backlinks",
        description: "Everything pointing at a board or card: reference cards, [[wiki]] links in notes (with the line as snippet), the parent board (child links) and, for cards, incoming connections. Use it to see where a topic is used before changing or deleting it.",
        inputSchema: Schema.object(["ref": Schema.string(Schema.nodeRef)], required: ["ref"]),
        readOnly: true, destructive: false
    ) { a, s in json(try s.backlinks(try a.requireString("ref"))) }

    static let findPath = MCPTool(
        name: "find_path", title: "Find path",
        description: "Shortest path between two cards/boards across all edge kinds (undirected unless directed=true). Returns steps [{node, via, direction, label}]; the first step has no via. not_found error when unconnected.",
        inputSchema: Schema.object([
            "from": Schema.string(Schema.nodeRef),
            "to": Schema.string(Schema.nodeRef),
            "directed": Schema.boolean("Only follow edges in their direction.", default: false),
        ], required: ["from", "to"]),
        readOnly: true, destructive: false
    ) { a, s in json(try s.path(from: try a.requireString("from"), to: try a.requireString("to"), directed: try a.bool("directed") ?? false)) }

    static let search = MCPTool(
        name: "search", title: "Search",
        description: "Full-text search over card text, titles, URLs, link summaries and board titles. Every word must match as a prefix (case/accent-insensitive). Returns hits {entity, id, boardId, boardPath, kind, title, snippet}; matched terms in snippets are wrapped in ⟦ ⟧.",
        inputSchema: Schema.object([
            "query": Schema.string("Words to find."),
            "board": Schema.string("Limit to this board (and the titles of its direct child boards). \(Schema.boardRef)"),
            "kind": Schema.string("Limit to one card kind.", enum: ItemKind.allCases.map(\.rawValue)),
            "limit": Schema.integer("Maximum results.", minimum: 1, maximum: 200, default: 50),
        ], required: ["query"]),
        readOnly: true, destructive: false
    ) { a, s in
        json(try s.search(try a.requireString("query"), board: try a.string("board"),
                          kind: try a.enumValue("kind", ItemKind.self), limit: try a.int("limit") ?? 50))
    }

    static let recentActivity = MCPTool(
        name: "recent_activity", title: "Recent activity",
        description: """
        Recent batches (one per tool call / CLI command / user edit group), newest first: {batch {id, actor, intent, \
        status}, counts, boardIds, changes [{seq, op, entity, entityId, kind, title}]}. Use it to see what the user \
        changed since you last looked (pass since = the highest seq you saw) and to find batch ids for undo_batch.
        """,
        inputSchema: Schema.object([
            "board": Schema.string("Only changes on this board. \(Schema.boardRef)"),
            "since": Schema.integer("Only changes with seq greater than this.", minimum: 0, default: 0),
            "limit": Schema.integer("Maximum batches.", minimum: 1, maximum: 100, default: 20),
            "full": Schema.boolean("Include full before/after snapshots of each change.", default: false),
        ]),
        readOnly: true, destructive: false
    ) { a, s in
        json(try s.activity(board: try a.string("board"), since: try a.int("since") ?? 0, limit: try a.int("limit") ?? 20,
                            full: try a.bool("full") ?? false))
    }

    // MARK: - Write tools

    static let createBoard = MCPTool(
        name: "create_board", title: "Create board",
        description: "Create a board. With parent, it becomes a child board and a board card linking to it is placed on the parent (auto-positioned, or next to `near`). Split big topics into child boards instead of overcrowding one board.",
        inputSchema: Schema.object([
            "title": Schema.string("Board title: short, single line, no '/'."),
            "parent": Schema.string("Parent board (omit or \"/\" for a root board). \(Schema.boardRef)"),
            "folder": Schema.string("Folder for a new top-level board (not with parent). \(Schema.folderRef)"),
            "near": Schema.string("Place the board card next to this card on the parent. \(Schema.cardRef)"),
            "dir": Schema.string("Side of near.", enum: ["right", "below"], default: "right"),
            "color": Schema.string(Schema.colorHint, enum: Schema.colors),
            "intent": Schema.intent,
        ], required: ["title"]),
        readOnly: false, destructive: false
    ) { a, s in
        var input = CardInput()
        input.near = try a.string("near")
        input.dir = try a.enumValue("dir", PlacementDirection.self)
        input.color = try a.color() ?? nil
        return json(try s.createBoard(title: try a.requireString("title"), parent: try a.string("parent"), folder: try a.string("folder"),
                                      input: input))
    }

    static var itemSchema: JSONValue {
        Schema.object([
            "kind": Schema.string("Card kind (default note; link if url is given; image if path is given). board creates a child board (title); ref points to `to`.",
                                  enum: ["note", "link", "video", "image", "column", "board", "ref"]),
            "text": Schema.string("note: markdown text. First line is the title — keep it short. [[Board]] or [[Board#Card]] creates a wiki link. Checklists: \"- [ ] task\"."),
            "element": Schema.string(Schema.elementHint, enum: ElementPreset.ids),
            "fontSize": Schema.number(Schema.fontSizeHint + " Alone it makes the note free text (element text).",
                                      minimum: TextScale.minFontSize, maximum: TextScale.maxFontSize),
            "url": Schema.string("link/video: page URL (YouTube URLs become playable video cards); image: http(s) URL to download."),
            "path": Schema.string("image: absolute path of a local image file."),
            "title": Schema.string("link/video/image/column/board title (links get title, summary, image or site icon from the page automatically; a title you give is kept)."),
            "to": Schema.string("ref: target \"<board>\" or \"<board>#<card>\" or \"$name\"."),
            "color": Schema.string(Schema.colorHint, enum: Schema.colors),
            "x": Schema.number("Exact x (top-left; give with y). Omit to auto-place without overlapping."),
            "y": Schema.number("Exact y (y grows downward)."),
            "w": Schema.number("Width in px (defaults: note 220 or its element's own, link 260, video 320, image 240, column 260).", exclusiveMinimum: 0),
            "near": Schema.string("Place next to this card: an existing card reference or \"$name\" of a card added earlier in this call."),
            "dir": Schema.string("Side of near.", enum: ["right", "below"], default: "right"),
            "in": Schema.string("Put the card inside this column (card reference or \"$name\")."),
            "ref": Schema.string("Name for this card so later items can use \"$name\" in near/in/to (and the result maps name → id)."),
        ], description: "A card to add.")
    }

    static let addItems = MCPTool(
        name: "add_items", title: "Add cards",
        description: """
        Add one or more cards to a board in ONE batch (the user can undo it as a whole). Cards are auto-placed \
        without overlapping unless you give x/y or near. Give a card "ref": "a" and later cards can use \
        "near": "$a" or "in": "$col". To also connect cards, prefer apply_plan. Returns {batch, status, refs, \
        created, items:[{id, kind, title, x, y}]}. status "pending" means the board asks the user to confirm.
        """,
        inputSchema: Schema.object([
            "board": Schema.string(Schema.boardRef),
            "items": Schema.array(itemSchema, "Cards to add, in order.", minItems: 1),
            "intent": Schema.intent,
        ], required: ["board", "items"]),
        readOnly: false, destructive: false
    ) { a, s in
        let board = try a.requireString("board")
        guard let items = try a.objects("items"), !items.isEmpty else { throw LienzoError(.invalid, "items must be a non-empty array") }
        var ops: [JSONValue] = []
        for (i, var o) in items.enumerated() {
            o["op"] = .string("add")
            var kind = o["kind"]?.stringValue?.lowercased()
            if kind == nil {
                if o["path"]?.stringValue != nil || o["assetId"]?.stringValue != nil { kind = "image" }
                else if o["url"]?.stringValue != nil { kind = "link" }
                else if o["to"]?.stringValue != nil { kind = "ref" }
                else { kind = "note" }
                o["kind"] = .string(kind!)
            }
            if kind == "image", o["path"] == nil, o["assetId"] == nil, let url = o["url"]?.stringValue {
                do {
                    let asset = try s.importAsset(source: url)
                    o["assetId"] = .string(asset.id)
                    o["url"] = nil
                } catch var e as LienzoError {
                    e.message = "items[\(i)]: \(e.message)"
                    throw e
                }
            }
            ops.append(.object(o))
        }
        let out = try s.apply(Plan(ops: ops), board: board, dryRun: false)
        return json(withCreatedItems(out, service: s))
    }

    /// Adds `items: [{id, kind, title, x, y, boardId}]` for created cards to a plan result.
    static func withCreatedItems(_ out: Output, service s: LienzoService) -> Output {
        guard let created = out.json["created"]?.arrayValue else { return out }
        var items: [JSONValue] = []
        for c in created {
            guard c["entity"]?.stringValue == "item", let id = c["id"]?.stringValue,
                  let it = try? s.store.item(id) else { continue }
            var o: [String: JSONValue] = ["id": .string(it.id), "kind": .string(it.kind.rawValue), "title": .string(s.title(of: it)),
                                          "x": .number(it.x), "y": .number(it.y), "boardId": .string(it.boardId)]
            if let r = c["ref"]?.stringValue { o["ref"] = .string(r) }
            items.append(.object(o))
        }
        var copy = out
        copy.json = out.json.merging(["items": .array(items)])
        return copy
    }

    static let updateItems = MCPTool(
        name: "update_items", title: "Update cards",
        description: """
        Edit cards in ONE batch: text (notes), title (link/video/image/column; on a board card it renames the board), \
        url, summary, element (notes), fontSize (text elements; null = default), color, position (x, y), size (w, h; h null = auto) or column (move into a column; null takes it \
        out). Only the fields you pass change. Do not move the user's cards unless asked.
        """,
        inputSchema: Schema.object([
            "items": Schema.array(Schema.object([
                "id": Schema.string(Schema.cardRef),
                "text": Schema.string("New markdown text (notes only)."),
                "element": Schema.string("Turn a note into this element; note = the plain card.", enum: ElementPreset.ids),
                "fontSize": .object(["type": .array([.string("number"), .string("null")]),
                                     "description": .string(Schema.fontSizeHint + " null = back to the default."),
                                     "minimum": .number(TextScale.minFontSize), "maximum": .number(TextScale.maxFontSize)]),
                "title": Schema.string("New title."),
                "url": Schema.string("New URL (link/video)."),
                "summary": Schema.string("New summary (link)."),
                "color": Schema.nullableString(Schema.colorHint, enum: Schema.colors),
                "x": Schema.number("New x."),
                "y": Schema.number("New y."),
                "w": Schema.number("New width.", exclusiveMinimum: 0),
                "h": .object(["type": .array([.string("number"), .string("null")]), "description": .string("New height; null = automatic.")]),
                "column": Schema.nullableString("Move into this column (card reference); null = take out of its column."),
                "index": Schema.integer("Position inside the column (0 = top).", minimum: 0),
            ], required: ["id"]), "Cards to edit.", minItems: 1),
            "intent": Schema.intent,
        ], required: ["items"]),
        readOnly: false, destructive: false
    ) { a, s in
        guard let entries = try a.objects("items"), !entries.isEmpty else { throw LienzoError(.invalid, "items must be a non-empty array") }
        struct Edit { var id: String; var patch: ItemPatch; var column: String??; var index: Int? }
        var edits: [Edit] = []
        for (i, raw) in entries.enumerated() {
            do {
                let e = try ToolArguments(.object(raw))
                let item = try s.item(try e.requireString("id"))
                var patch = ItemPatch()
                patch.text = try e.string("text")
                patch.title = try e.string("title")
                patch.url = try e.string("url")
                patch.summary = try e.string("summary")
                patch.element = try e.string("element").map(ElementPreset.required)
                if e.has("fontSize") { patch.fontSize = e.isNull("fontSize") ? .some(nil) : .some(try e.double("fontSize")) }
                patch.color = try e.color()
                patch.x = try e.double("x")
                patch.y = try e.double("y")
                patch.w = try Parse.positive(try e.double("w"), flag: "w")
                if e.has("h") { patch.h = e.isNull("h") ? .some(nil) : .some(try Parse.positive(try e.double("h"), flag: "h")) }
                var column: String??
                if e.has("column") {
                    let columnRef = try e.string("column")
                    if e.isNull("column") || columnRef?.isEmpty == true { column = .some(nil) }
                    else { column = .some(try s.item(try e.requireString("column"), in: item.boardId).id) }
                }
                guard !patch.isEmpty || column != nil else { throw LienzoError(.invalid, "nothing to change") }
                edits.append(Edit(id: item.id, patch: patch, column: column, index: try e.int("index")))
            } catch var err as LienzoError {
                err.message = "items[\(i)]: \(err.message)"
                throw err
            }
        }
        var r = try s.write { w -> [Item] in
            var result: [Item] = []
            for e in edits {
                var it = try s.store.requireItem(e.id)
                if !e.patch.isEmpty { it = try w.editItem(e.id, e.patch) }
                switch e.column {
                case .some(.some(let col)): it = try w.moveItems([e.id], to: .intoColumn(columnId: col, index: e.index))[0]
                case .some(.none): if it.parentItemId != nil { it = try w.moveItems([e.id], to: .outOfColumn)[0] }
                case .none: break
                }
                result.append(it)
            }
            return result
        }
        // Cards given a new url get the new page's preview in the same batch (not with `lienzo mcp --no-fetch`).
        let filled = try s.refetchRepointed(&r)
        r.value = r.value.map { filled[$0.id] ?? $0 }
        return Console.jsonLine(s.envelope(r, ["items": try .encode(r.value)]))
    }

    static let connect = MCPTool(
        name: "connect", title: "Connect cards",
        description: "Draw a labeled arrow from one card to another on the same board (if the arrow exists its label/color/style/shape are updated). Use short verb labels (\"causes\", \"depends on\", \"example of\").",
        inputSchema: Schema.object([
            "from": Schema.string(Schema.cardRef),
            "to": Schema.string("\(Schema.cardRef) Titles are looked up on the from card's board."),
            "label": Schema.string("Arrow label (short)."),
            "color": Schema.string("Arrow color.", enum: Schema.colors),
            "style": Schema.string("Line style.", enum: ["solid", "dashed", "dotted"]),
            "shape": Schema.string("Line shape: straight, curved (smooth arc) or elbow (right angles with rounded corners).", enum: ["straight", "curved", "elbow"]),
            "intent": Schema.intent,
        ], required: ["from", "to"]),
        readOnly: false, destructive: false
    ) { a, s in
        let svc = s
        return json(try svc.connect(from: try a.requireString("from"), to: try a.requireString("to"), label: try a.string("label"),
                                    color: try a.color() ?? nil, style: try a.enumValue("style", ConnectionStyle.self),
                                    shape: try a.enumValue("shape", ConnectionShape.self)))
    }

    static let disconnect = MCPTool(
        name: "disconnect", title: "Remove connection",
        description: "Remove an arrow: pass its connection id, or the from and to cards.",
        inputSchema: Schema.object([
            "id": Schema.string("Connection id."),
            "from": Schema.string(Schema.cardRef),
            "to": Schema.string(Schema.cardRef),
            "intent": Schema.intent,
        ]),
        readOnly: false, destructive: true
    ) { a, s in
        let svc = s
        if let id = try a.string("id") { return json(try svc.disconnect(id, nil)) }
        guard let from = try a.string("from"), let to = try a.string("to") else {
            throw LienzoError(.invalid, "pass id, or from and to")
        }
        return json(try svc.disconnect(from, to))
    }

    static let delete = MCPTool(
        name: "delete", title: "Delete",
        description: """
        Delete cards and/or connections (a card's connections go with it; cards in a deleted column are released onto \
        the board). Deleting a board card keeps its child board unless withBoards is true. Board references in ids are \
        deleted (with sub-boards and cards) only when withBoards is true. Everything is undoable with undo_batch. \
        Never delete the user's content unless asked.
        """,
        inputSchema: Schema.object([
            "ids": Schema.array(Schema.string("Card, connection or (with withBoards) board reference."), "What to delete.", minItems: 1),
            "withBoards": Schema.boolean("Also delete child boards of deleted board cards, and allow board references in ids.", default: false),
            "intent": Schema.intent,
        ], required: ["ids"]),
        readOnly: false, destructive: true
    ) { a, s in
        let svc = s
        guard let ids = try a.strings("ids"), !ids.isEmpty else { throw LienzoError(.invalid, "ids must be a non-empty array") }
        return json(try svc.delete(ids, withBoards: try a.bool("withBoards") ?? false, allowBoards: true))
    }

    static let applyPlan = MCPTool(
        name: "apply_plan", title: "Apply plan",
        description: """
        Run several operations as ONE atomic batch: if any op fails nothing is written and the error names the op \
        (\"op #3 (connect): …\"). Best way to build or restructure a map (more than ~3 changes). Ops (field "op"):
        - add: kind (note|link|video|image|column|board|ref), element (notes: sticky, text, a shape or a system piece \
        such as queue, database or server; see add_items), fontSize (free text: size of the letters, 8–400), text, title, \
        url, path (image file), to (ref target), color, w, h, x+y | near+dir (right|below) | in (column) + index, board (another board), ref (name)
        - edit: id|ids, text, title, url, summary, element, fontSize (null = default), color, x, y, w, h ("auto"), in/column
        - move: id|ids + one of to:[x,y], by:[dx,dy], near(+dir), in(+index), out:true, board
        - connect: from, to, label, color, style (solid|dashed|dotted), shape (straight|curved|elbow)
        - disconnect: id, or from+to
        - rm: id|ids (cards/connections), withBoard
        - link: to (<board>[#card] or $name) → reference card; placement fields; board (source)
        - board_new: title, parent (default: plan board; "/" = root), placement, color, ref → also "$name.card"
        - rename_board: board, title
        - layout: mode (grid|tree|cluster), items (default all), board
        Name created things with "ref": "x" and reuse them as "$x" in later ops (near, in, from, to, board, id). Plain \
        card titles of the plan board also work as references. Example: [{"op":"add","text":"Goal","ref":"g",\
        "color":"yellow"},{"op":"add","text":"Risk: budget","ref":"r","color":"red","near":"$g","dir":"below"},\
        {"op":"connect","from":"$r","to":"$g","label":"threatens"}]. Returns {batch, status, refs {name: id}, \
        created, items, changes}. Use dryRun to validate without writing.
        """,
        inputSchema: Schema.object([
            "board": Schema.string("Plan board: where cards go by default. \(Schema.boardRef)"),
            "plan": Schema.array(Schema.object([
                "op": Schema.string("Operation.", enum: ["add", "edit", "move", "connect", "disconnect", "rm", "link", "board_new", "rename_board", "layout"]),
            ], required: ["op"]), "Ops executed in order (see the tool description for fields). An object {\"ops\": [...], \"intent\": \"...\"} is also accepted.", minItems: 1),
            "dryRun": Schema.boolean("Validate and report what would be created, then roll back.", default: false),
            "intent": Schema.intent,
        ], required: ["board", "plan"]),
        readOnly: false, destructive: true
    ) { a, s in
        guard let raw = a.raw["plan"], !raw.isNull else { throw LienzoError(.invalid, "missing required argument 'plan'") }
        var plan = try Plan.parse(raw)
        if plan.ops.isEmpty { throw LienzoError(.invalid, "plan has no ops") }
        var svc = s
        // Per-call intent > the plan's own "intent" > server default (--intent).
        if try a.string("intent") == nil, let planIntent = plan.intent { svc.intent = planIntent }
        plan.intent = svc.intent
        let out = try svc.apply(plan, board: try a.string("board"), dryRun: try a.bool("dryRun") ?? false)
        return json(withCreatedItems(out, service: s))
    }

    static let autoLayout = MCPTool(
        name: "auto_layout", title: "Auto layout",
        description: "Rearrange cards of a board: grid (rows in reading order), tree (follows connections from roots, left → right; ideal for mind maps), cluster (groups by color). Pass items to only arrange those cards (e.g. the ones you just added) — avoid moving the user's cards unless asked.",
        inputSchema: Schema.object([
            "board": Schema.string(Schema.boardRef),
            "mode": Schema.string("Layout mode.", enum: ["grid", "tree", "cluster"], default: "grid"),
            "items": Schema.array(Schema.string(Schema.cardRef), "Only these cards (default: all cards of the board)."),
            "intent": Schema.intent,
        ], required: ["board"]),
        readOnly: false, destructive: false
    ) { a, s in
        let svc = s
        return json(try svc.layout(board: try a.requireString("board"), mode: try a.enumValue("mode", LayoutMode.self) ?? .grid,
                                   items: try a.strings("items")))
    }

    static let undoBatch = MCPTool(
        name: "undo_batch", title: "Undo batch",
        description: "Undo a whole batch (e.g. the batch id returned by your previous call, or one from recent_activity). Recorded as a new batch. Entities someone changed afterwards are skipped and reported in conflicts; if every entity conflicts, nothing is undone and the call fails with code conflict.",
        inputSchema: Schema.object([
            "batch": Schema.string("Batch id or unique prefix."),
            "intent": Schema.intent,
        ], required: ["batch"]),
        readOnly: false, destructive: true
    ) { a, s in
        let svc = s
        return json(try svc.undo(try a.requireString("batch")))
    }

    static let refreshLink = MCPTool(
        name: "refresh_link", title: "Refresh link preview",
        description: """
        Fetch the preview of a link or video card again (title, summary, image or site icon; YouTube title, channel \
        and thumbnail) and store it as one batch. Use it when a link card shows only its URL or an outdated preview. \
        If the page cannot be read the card keeps its data (updated false, source "derived").
        """,
        inputSchema: Schema.object([
            "card": Schema.string(Schema.cardRef),
            "intent": Schema.intent,
        ], required: ["card"]),
        readOnly: false, destructive: false
    ) { a, s in json(try s.refreshLink(try a.requireString("card"))) }

    static let linkBoard = MCPTool(
        name: "link_board", title: "Add reference card",
        description: "Put a reference card (↗) on a board that points to another board or to a specific card (\"<board>#<card>\"). Prefer references over duplicating content; cycles are allowed.",
        inputSchema: Schema.object([
            "board": Schema.string("Board that receives the reference card. \(Schema.boardRef)"),
            "to": Schema.string("Target: \(Schema.boardRef) Or a card: \"<board>#<card title or id>\" / card id."),
            "near": Schema.string("Place next to this card on the board."),
            "dir": Schema.string("Side of near.", enum: ["right", "below"], default: "right"),
            "x": Schema.number("Exact x (with y)."),
            "y": Schema.number("Exact y (with x)."),
            "color": Schema.string(Schema.colorHint, enum: Schema.colors),
            "intent": Schema.intent,
        ], required: ["board", "to"]),
        readOnly: false, destructive: false
    ) { a, s in
        let svc = s
        var input = CardInput()
        if let x = try a.double("x"), let y = try a.double("y") { input.at = (x, y) }
        input.near = try a.string("near")
        input.dir = try a.enumValue("dir", PlacementDirection.self)
        input.color = try a.color() ?? nil
        return json(try svc.link(board: try a.requireString("board"), to: try a.requireString("to"), input: input))
    }

    static let moveBoard = MCPTool(
        name: "move_board", title: "Move board",
        description: "Move a board: give parent (another board: its board card moves there; \"/\" = the library root, outside any folder) or folder (it becomes a top-level board in that folder, with no board card). Exactly one of them. Moving a board inside itself or one of its descendants fails with error code cycle. Folders are not part of board paths.",
        inputSchema: Schema.object([
            "board": Schema.string(Schema.boardRef),
            "parent": Schema.string("New parent board, or \"/\" for root. \(Schema.boardRef)"),
            "folder": Schema.string("Folder to put the board in. \(Schema.folderRef)"),
            "intent": Schema.intent,
        ], required: ["board"]),
        readOnly: false, destructive: false
    ) { a, s in
        let svc = s
        return json(try svc.moveBoard(try a.requireString("board"), parent: try a.string("parent"), folder: try a.string("folder")))
    }

    // MARK: - Folders

    static let listFolders = MCPTool(
        name: "list_folders", title: "List folders",
        description: """
        List the user's folders in tree order: id, title, path (folder titles, e.g. /Investigación/Papers), parentId, \
        depth, folderCount, boardCount. Folders only organize the sidebar: they have no canvas or cards. list_boards gives \
        each top-level board's folderId.
        """,
        inputSchema: Schema.object([:]), readOnly: true, destructive: false
    ) { _, s in json(try s.folders()) }

    static let createFolder = MCPTool(
        name: "create_folder", title: "Create folder",
        description: "Create a folder (a sidebar container of boards and folders, with no canvas), at the root or inside parent. Use it only when the user asks to organize boards into folders.",
        inputSchema: Schema.object([
            "title": Schema.string("Folder title: short, single line, no '/'."),
            "parent": Schema.string("Parent folder (omit or \"/\" for the root). \(Schema.folderRef)"),
            "intent": Schema.intent,
        ], required: ["title"]),
        readOnly: false, destructive: false
    ) { a, s in json(try s.createFolder(title: try a.requireString("title"), parent: try a.string("parent"))) }

    static let renameFolder = MCPTool(
        name: "rename_folder", title: "Rename folder",
        description: "Rename a folder. Nothing else changes (folders are not part of board paths or links).",
        inputSchema: Schema.object([
            "folder": Schema.string(Schema.folderRef),
            "title": Schema.string("New title: single line, no '/'."),
            "intent": Schema.intent,
        ], required: ["folder", "title"]),
        readOnly: false, destructive: false
    ) { a, s in json(try s.renameFolder(try a.requireString("folder"), title: try a.requireString("title"))) }

    static let moveFolder = MCPTool(
        name: "move_folder", title: "Move folder",
        description: "Move a folder into another folder, or to the root with parent \"/\". Moving a folder into itself or a folder inside it fails with error code cycle.",
        inputSchema: Schema.object([
            "folder": Schema.string(Schema.folderRef),
            "parent": Schema.string("New parent folder, or \"/\" for the root. \(Schema.folderRef)"),
            "intent": Schema.intent,
        ], required: ["folder", "parent"]),
        readOnly: false, destructive: false
    ) { a, s in json(try s.moveFolder(try a.requireString("folder"), parent: try a.requireString("parent"))) }

    static let deleteFolder = MCPTool(
        name: "delete_folder", title: "Delete folder",
        description: "Delete a folder WITH every folder and board inside it (soft delete, one batch: undo_batch brings it all back). Only when the user asks; prefer move_board to empty a folder first.",
        inputSchema: Schema.object([
            "folder": Schema.string(Schema.folderRef),
            "intent": Schema.intent,
        ], required: ["folder"]),
        readOnly: false, destructive: true
    ) { a, s in json(try s.deleteFolder(try a.requireString("folder"))) }
}
