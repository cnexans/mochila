import Foundation

/// A plan for `apply`: ops executed in ONE transaction and ONE batch.
///
/// JSON forms accepted: an array of ops, or `{"intent": "...", "board": "<ref>", "ops": [...]}`.
/// Every op is an object with `"op"` and op-specific fields. Any value that references a card,
/// board or connection may be `"$name"` to use an id created earlier in the plan (names are set
/// with `"ref"`, `"as"` or `"$ref"` on creating ops). `"$name.card"` is the board card created by
/// `board_new`. Other references use the normal resolver, with plain card titles looked up in
/// the plan board.
///
/// Ops:
/// - `add`: `kind` (note|link|video|image|column|board|ref; default note), `text`, `title`, `url`,
///   `summary`/`imageURL`/`siteName` (link metadata), `element` (note: sticky, text, a shape or a system piece, see
///   `ElementPreset`), `fontSize` (text elements: size of the letters, 8…400, default 18),
///   `path`/`assetId` (image), `to` (ref target `<board>[#card]`), `color`, `w`, `h`, placement
///   (`x`+`y` or `at:[x,y]`, or `near` + `dir` right|below), `in` (column) + `index`, `board`
///   (other board; default plan board).
/// - `edit`: `id`, `text`, `title`, `url`, `summary`, `element` (`note` = plain card), `fontSize` (text elements;
///   `null`/`default` resets), `color` (`default` clears), `x`, `y`, `w`, `h` (`auto` clears), `z`.
/// - `move`: `id` or `ids`, and one of `to:[x,y]`, `by:[dx,dy]`, `near`(+`dir`), `in`(+`index`),
///   `out:true`, `board` (other board).
/// - `connect`: `from`, `to`, `label`, `color`, `style` (solid|dashed|dotted), `shape` (straight|curved|elbow).
/// - `disconnect`: `id`, or `from` + `to`.
/// - `rm` (alias `delete`): `id` or `ids` (cards/connections; a `$ref` to a board created by the plan
///   deletes that board), `withBoard` (also delete child boards of board cards).
/// - `link`: `to` (`<board>[#card]`), placement fields, `board` (source; default plan board).
/// - `board_new`: `title`, `parent` (default plan board; `/` = root), placement fields.
/// - `rename_board`: `board` (default plan board), `title`.
/// - `layout`: `mode` (grid|tree|cluster), `items` (default all), `board`.
public struct Plan: Sendable {
    /// Returns a copy where every `add` op of kind link/video (or with a `url` and no kind) that has
    /// no `title` gets `title`/`summary`/`imageURL`/`siteName` from `fetcher` (requests run
    /// concurrently; failures are ignored). Call before `apply` unless `--no-fetch`.
    public func fetchingLinkMetadata(using fetcher: LinkMetadataFetcher) async -> Plan {
        var copy = self
        var targets: [(Int, String)] = []
        for (i, op) in ops.enumerated() {
            guard let o = op.objectValue, o["op"]?.stringValue?.lowercased() == "add",
                  let url = o["url"]?.stringValue, o["title"] == nil else { continue }
            let kind = o["kind"]?.stringValue?.lowercased() ?? "link"
            guard kind == "link" || kind == "video" else { continue }
            targets.append((i, url))
        }
        guard !targets.isEmpty, fetcher.isEnabled else { return copy }
        let results = await withTaskGroup(of: (Int, LinkMetadata?).self) { group -> [(Int, LinkMetadata?)] in
            for (i, url) in targets { group.addTask { (i, await fetcher.fetch(url)) } }
            var all: [(Int, LinkMetadata?)] = []
            for await r in group { all.append(r) }
            return all
        }
        for (i, meta) in results {
            guard let meta, var o = copy.ops[i].objectValue else { continue }
            if let t = meta.title { o["title"] = .string(t) }
            if let v = meta.summary, o["summary"] == nil { o["summary"] = .string(v) }
            if let v = meta.imageURL, o["imageURL"] == nil { o["imageURL"] = .string(v) }
            if let v = meta.siteName, o["siteName"] == nil { o["siteName"] = .string(v) }
            copy.ops[i] = .object(o)
        }
        return copy
    }

    public var intent: String?
    /// Board reference given inside the plan (`"board"` key), if any.
    public var board: String?
    public var ops: [JSONValue]

    public init(ops: [JSONValue], intent: String? = nil, board: String? = nil) {
        self.ops = ops; self.intent = intent; self.board = board
    }

    /// Parses plan JSON (array of ops or object with `ops`).
    public static func parse(_ data: Data) throws -> Plan {
        let value: JSONValue
        do { value = try LienzoJSON.decoder.decode(JSONValue.self, from: data) } catch {
            throw LienzoError(.invalid, "plan is not valid JSON: \(error.localizedDescription)")
        }
        return try parse(value)
    }

    public static func parse(_ value: JSONValue) throws -> Plan {
        switch value {
        case .array(let ops): return Plan(ops: ops)
        case .object(let o):
            guard let ops = o["ops"]?.arrayValue ?? o["plan"]?.arrayValue else {
                throw LienzoError(.invalid, "plan object needs an \"ops\" array")
            }
            return Plan(ops: ops, intent: o["intent"]?.stringValue, board: o["board"]?.stringValue)
        case .string(let s):
            return try parse(Data(s.utf8))
        default:
            throw LienzoError(.invalid, "plan must be a JSON array of ops or an object with \"ops\"")
        }
    }
}

/// Entity created by a plan op.
public struct PlanCreated: Codable, Hashable, Sendable {
    /// Index of the op (0-based).
    public var op: Int
    public var ref: String?
    public var entity: EntityType
    public var id: String
    public var kind: ItemKind?
}

/// Output of `apply`: `{"batch", "status", "refs", "created", "changes"}`.
public struct PlanResult: Codable, Hashable, Sendable {
    public var batch: String?
    public var status: BatchStatus?
    public var refs: [String: String]
    public var created: [PlanCreated]
    public var changes: Int
}

extension LienzoStore {
    /// Applies a plan as one batch in one transaction; any failure rolls back everything.
    /// `boardRef` (or `plan.board`) sets the plan board. Errors name the failing op index.
    public func apply(_ plan: Plan, board boardRef: String?, actor: String, intent: String? = nil) throws -> PlanResult {
        guard let ref = boardRef ?? plan.board else { throw LienzoError(.invalid, "apply needs a board") }
        let board = try resolveBoard(ref)
        let result = try write(actor: actor, intent: intent ?? plan.intent) { w in
            try w.apply(plan, boardId: board.id)
        }
        var r = result.value
        r.batch = result.batch?.id
        r.status = result.batch?.status
        r.changes = result.changeCount
        return r
    }
}

extension Writer {
    /// Applies a plan inside this write. `batch`/`status`/`changes` of the result are filled by
    /// `LienzoStore.apply`; here `batch` is this writer's batch id.
    public func apply(_ plan: Plan, boardId: String) throws -> PlanResult {
        var ctx = PlanContext(writer: self, boardId: boardId)
        for (index, op) in plan.ops.enumerated() {
            do {
                try ctx.run(op, index: index)
            } catch let e as LienzoError {
                var wrapped = e
                let name = op["op"]?.stringValue ?? "?"
                wrapped.message = "op #\(index) (\(name)): \(e.message)"
                throw wrapped
            } catch {
                throw LienzoError(.invalid, "op #\(index): \(error)")
            }
        }
        return PlanResult(batch: batchId, status: nil, refs: ctx.refs, created: ctx.created, changes: recordedChangeCount)
    }
}

struct PlanContext {
    let writer: Writer
    let boardId: String
    var refs: [String: String] = [:]
    var created: [PlanCreated] = []
    var store: LienzoStore { writer.store }

    init(writer: Writer, boardId: String) {
        self.writer = writer
        self.boardId = boardId
    }

    // MARK: field access

    func str(_ o: [String: JSONValue], _ key: String) -> String? {
        guard let v = o[key], !v.isNull else { return nil }
        return v.stringValue
    }

    func num(_ o: [String: JSONValue], _ key: String) throws -> Double? {
        guard let v = o[key], !v.isNull else { return nil }
        guard let d = v.doubleValue, d.isFinite else { throw LienzoError(.invalid, "'\(key)' must be a number") }
        return d
    }

    /// Integer field (`z`, `index`). Rejects fractions and values outside ±1e9 instead of trapping.
    func int(_ o: [String: JSONValue], _ key: String) throws -> Int? {
        guard let d = try num(o, key) else { return nil }
        guard d.rounded() == d else { throw LienzoError(.invalid, "'\(key)' must be an integer") }
        guard abs(d) <= Geometry.maxIntegerField, let i = Int(exactly: d) else {
            throw LienzoError(.invalid, "'\(key)' is out of range")
        }
        return i
    }

    func pair(_ o: [String: JSONValue], _ key: String) throws -> (Double, Double)? {
        guard let v = o[key], !v.isNull else { return nil }
        if let a = v.arrayValue, a.count == 2, let x = a[0].doubleValue, let y = a[1].doubleValue { return (x, y) }
        if let obj = v.objectValue, let x = obj["x"]?.doubleValue ?? obj["dx"]?.doubleValue,
           let y = obj["y"]?.doubleValue ?? obj["dy"]?.doubleValue { return (x, y) }
        if let s = v.stringValue {
            let parts = s.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
            if parts.count == 2, let x = parts[0], let y = parts[1] { return (x, y) }
        }
        throw LienzoError(.invalid, "'\(key)' must be [x, y]")
    }

    func refName(_ o: [String: JSONValue]) -> String? {
        let raw = str(o, "ref") ?? str(o, "as") ?? str(o, "$ref") ?? str(o, "name")
        guard var r = raw, !r.isEmpty else { return nil }
        if r.hasPrefix("$") { r.removeFirst() }
        return r
    }

    func color(_ o: [String: JSONValue]) throws -> ItemColor?? {
        guard o.keys.contains("color") else { return nil }
        let raw = o["color"]!.isNull ? nil : o["color"]!.stringValue
        guard let c = ItemColor.parse(raw) else {
            throw LienzoError(.invalid, "unknown color '\(raw ?? "")'", hint: "use white, yellow, green, blue, red, purple or default")
        }
        return .some(c)
    }

    /// Looks up `$name` refs (id string) or returns nil for non-$ strings.
    func refId(_ value: String) throws -> String? {
        guard value.hasPrefix("$") else { return nil }
        let name = String(value.dropFirst())
        guard let id = refs[name] else {
            throw LienzoError(.invalid, "unknown plan reference '\(value)'", hint: "define it earlier with \"ref\": \"\(name)\"")
        }
        return id
    }

    func item(_ value: String) throws -> Item {
        if let id = try refId(value) { return try store.requireItem(id) }
        return try store.resolveItem(value, contextBoardId: boardId)
    }

    func board(_ value: String) throws -> Board {
        if let id = try refId(value) {
            if let b = try store.board(id) { return b }
            if let i = try store.item(id), let lb = i.content.linkedBoardId, let b = try store.board(lb) { return b }
            throw LienzoError.notFound("board", value)
        }
        return try store.resolveBoard(value)
    }

    func ids(_ o: [String: JSONValue]) throws -> [String] {
        var raw: [String] = []
        if let a = o["ids"]?.arrayValue { raw += a.compactMap(\.stringValue) }
        if let s = str(o, "id") { raw.append(s) }
        guard !raw.isEmpty else { throw LienzoError(.invalid, "needs \"id\" or \"ids\"") }
        return raw
    }

    func placement(_ o: [String: JSONValue], board: String) throws -> Placement {
        if let (x, y) = try pair(o, "at") { return .at(x: x, y: y) }
        if let x = try num(o, "x"), let y = try num(o, "y") { return .at(x: x, y: y) }
        if let near = str(o, "near") {
            let anchor = try item(near)
            let dir = PlacementDirection(rawValue: str(o, "dir") ?? "right")
            guard let dir else { throw LienzoError(.invalid, "dir must be right or below") }
            guard anchor.boardId == board else { throw LienzoError(.invalid, "near card \(anchor.id) is on another board") }
            return .near(itemId: anchor.id, direction: dir)
        }
        return .auto
    }

    mutating func remember(_ o: [String: JSONValue], index: Int, entity: EntityType, id: String, kind: ItemKind?) {
        let name = refName(o)
        if let name { refs[name] = id }
        created.append(PlanCreated(op: index, ref: name, entity: entity, id: id, kind: kind))
    }

    // MARK: ops

    mutating func run(_ op: JSONValue, index: Int) throws {
        guard let o = op.objectValue else { throw LienzoError(.invalid, "op must be an object") }
        guard let name = str(o, "op")?.lowercased() else { throw LienzoError(.invalid, "missing \"op\"") }
        switch name {
        case "add": try add(o, index: index)
        case "edit", "update": try edit(o)
        case "move": try move(o)
        case "connect": try connect(o, index: index)
        case "disconnect": try disconnect(o)
        case "rm", "delete", "remove": try remove(o)
        case "link": try link(o, index: index)
        case "board_new", "new_board", "create_board": try boardNew(o, index: index)
        case "rename_board": try renameBoard(o)
        case "layout": try layout(o)
        default:
            throw LienzoError(.invalid, "unknown op '\(name)'",
                              hint: "ops: add, edit, move, connect, disconnect, rm, link, board_new, rename_board, layout")
        }
    }

    mutating func add(_ o: [String: JSONValue], index: Int) throws {
        let dest = try str(o, "board").map { try board($0).id } ?? boardId
        let kindRaw = (str(o, "kind") ?? "note").lowercased()
        guard let kind = ItemKind(rawValue: kindRaw) else {
            throw LienzoError(.invalid, "unknown kind '\(kindRaw)'", hint: "note, link, video, image, column, board, ref")
        }
        let placement = try placement(o, board: dest)
        let colorValue = try color(o) ?? nil
        // A size alone makes free text.
        let element = try (str(o, "element") ?? (o["fontSize"].map { !$0.isNull } == true ? ElementLook.text.rawValue : nil)).map(ElementPreset.required)
        guard element == nil || kind == .note else { throw LienzoError(.invalid, "\"element\" only applies to notes (kind is \(kind.rawValue))") }
        if kind == .board {
            guard let title = str(o, "title") ?? str(o, "text") else { throw LienzoError(.invalid, "board needs a title") }
            let creation = try writer.createBoard(title: title, parentId: dest, placement: placement, cardColor: colorValue)
            remember(o, index: index, entity: .board, id: creation.board.id, kind: nil)
            if let card = creation.card, let n = refName(o) { refs[n + ".card"] = card.id }
            return
        }
        var content = ItemContent()
        switch kind {
        case .note:
            content.text = str(o, "text") ?? str(o, "title") ?? ""
            if let element {
                content.look = element.look?.rawValue
                content.icon = element.icon
            }
            content.fontSize = try num(o, "fontSize")
        case .column: content.title = str(o, "title") ?? str(o, "text")
        case .link, .video:
            content.url = str(o, "url")
            content.title = str(o, "title")
            content.summary = str(o, "summary")
            content.imageURL = str(o, "imageURL")
            content.siteName = str(o, "siteName")
        case .image:
            content.title = str(o, "title")
            if let a = str(o, "assetId") {
                content.assetId = a
            } else if let p = str(o, "path") {
                let url = URL(fileURLWithPath: (p as NSString).expandingTildeInPath)
                content.assetId = try store.importAsset(fileURL: url, requireImage: true).id
            } else {
                throw LienzoError(.invalid, "image needs \"path\" (local file) or \"assetId\"")
            }
        case .ref:
            guard let to = str(o, "to") ?? str(o, "target") else { throw LienzoError(.invalid, "ref needs \"to\"") }
            let t = try resolveTarget(to)
            content.linkedBoardId = t.board
            content.linkedItemId = t.item
        case .board: break
        }
        var spec = NewItem(kind: kind, content: content, color: colorValue,
                           w: try num(o, "w") ?? element.map { TextScale.width($0.width, fontSize: $0.look == .text ? content.fontSize : nil) }, h: try num(o, "h"),
                           placement: placement)
        if let col = str(o, "in") ?? str(o, "column") {
            spec.columnId = try item(col).id
            spec.columnIndex = try int(o, "index")
        }
        let created = try writer.addItem(to: dest, spec)
        remember(o, index: index, entity: .item, id: created.id, kind: created.kind)
    }

    /// Resolves `<board>[#card]` (or `$ref`) to a ref target.
    func resolveTarget(_ value: String) throws -> (board: String, item: String?) {
        if let id = try refId(value) {
            if let b = try store.board(id) { return (b.id, nil) }
            let i = try store.requireItem(id)
            return (i.boardId, i.id)
        }
        switch try store.resolve(value) {
        case .board(let b): return (b.id, nil)
        case .item(let i): return (i.boardId, i.id)
        default: throw LienzoError(.invalid, "'\(value)' is not a board or card")
        }
    }

    mutating func edit(_ o: [String: JSONValue]) throws {
        for raw in try ids(o) {
            let it = try item(raw)
            var patch = ItemPatch()
            patch.text = str(o, "text")
            patch.title = str(o, "title")
            patch.url = str(o, "url")
            patch.summary = str(o, "summary")
            patch.element = try str(o, "element").map(ElementPreset.required)
            if let v = o["fontSize"] {
                if v.isNull || v.stringValue?.lowercased() == "default" { patch.fontSize = .some(nil) } else { patch.fontSize = .some(try num(o, "fontSize")) }
            }
            patch.color = try color(o)
            patch.x = try num(o, "x")
            patch.y = try num(o, "y")
            patch.w = try num(o, "w")
            if o.keys.contains("h") {
                let v = o["h"]!
                if v.isNull || v.stringValue?.lowercased() == "auto" { patch.h = .some(nil) } else { patch.h = .some(try num(o, "h")) }
            }
            patch.z = try int(o, "z")
            if let col = str(o, "in") ?? str(o, "column") {
                try writer.editItem(it.id, patch)
                try writer.moveItems([it.id], to: .intoColumn(columnId: try item(col).id, index: try int(o, "index")))
                continue
            }
            guard !patch.isEmpty else { throw LienzoError(.invalid, "edit needs at least one field") }
            try writer.editItem(it.id, patch)
        }
    }

    mutating func move(_ o: [String: JSONValue]) throws {
        let items = try ids(o).map { try item($0).id }
        let target: MoveTarget
        if let (x, y) = try pair(o, "to") {
            target = .to(x: x, y: y)
        } else if let x = try num(o, "x"), let y = try num(o, "y") {
            target = .to(x: x, y: y)
        } else if let (dx, dy) = try pair(o, "by") {
            target = .by(dx: dx, dy: dy)
        } else if let near = str(o, "near") {
            guard let dir = PlacementDirection(rawValue: str(o, "dir") ?? "right") else { throw LienzoError(.invalid, "dir must be right or below") }
            target = .near(itemId: try item(near).id, direction: dir)
        } else if let col = str(o, "in") ?? str(o, "column") {
            target = .intoColumn(columnId: try item(col).id, index: try int(o, "index"))
        } else if o["out"]?.boolValue == true {
            target = .outOfColumn
        } else if let b = str(o, "board") {
            target = .board(boardId: try board(b).id, placement: .auto)
        } else {
            throw LienzoError(.invalid, "move needs to, by, near, in, out or board")
        }
        try writer.moveItems(items, to: target)
    }

    mutating func connect(_ o: [String: JSONValue], index: Int) throws {
        guard let f = str(o, "from"), let t = str(o, "to") else { throw LienzoError(.invalid, "connect needs from and to") }
        var style: ConnectionStyle?
        if let s = str(o, "style") {
            guard let st = ConnectionStyle(rawValue: s.lowercased()) else { throw LienzoError(.invalid, "style must be solid, dashed or dotted") }
            style = st
        }
        var shape: ConnectionShape?
        if let s = str(o, "shape") {
            guard let sh = ConnectionShape(rawValue: s.lowercased()) else { throw LienzoError(.invalid, "shape must be straight, curved or elbow") }
            shape = sh
        }
        let c = try writer.connect(from: try item(f).id, to: try item(t).id, label: str(o, "label"),
                                   color: try color(o) ?? nil, style: style, shape: shape)
        remember(o, index: index, entity: .connection, id: c.id, kind: nil)
    }

    mutating func disconnect(_ o: [String: JSONValue]) throws {
        if let id = str(o, "id") {
            if let rid = try refId(id) { try writer.disconnect(rid); return }
            try writer.disconnect(try store.resolveConnection(id).id)
            return
        }
        guard let f = str(o, "from"), let t = str(o, "to") else { throw LienzoError(.invalid, "disconnect needs id or from+to") }
        try writer.disconnect(from: try item(f).id, to: try item(t).id)
    }

    mutating func remove(_ o: [String: JSONValue]) throws {
        let withBoards = o["withBoard"]?.boolValue ?? o["withBoards"]?.boolValue ?? o["with_board"]?.boolValue ?? false
        var resolved: [String] = []
        for raw in try ids(o) {
            if let id = try refId(raw) {
                // A board created earlier in the plan (`board_new`) can be removed by its ref.
                if try store.board(id) != nil { try writer.deleteBoard(id); continue }
                resolved.append(id)
                continue
            }
            switch try store.resolve(raw, contextBoardId: boardId) {
            case .item(let i): resolved.append(i.id)
            case .connection(let c): resolved.append(c.id)
            case .board(let b): throw LienzoError(.invalid, "'\(raw)' is a board (\(b.id))", hint: "delete boards with `board rm`")
            case .root: throw LienzoError(.invalid, "cannot delete '/'")
            }
        }
        try writer.delete(resolved, withBoards: withBoards)
    }

    mutating func link(_ o: [String: JSONValue], index: Int) throws {
        guard let to = str(o, "to") ?? str(o, "target") else { throw LienzoError(.invalid, "link needs \"to\"") }
        let source = try str(o, "board").map { try board($0).id } ?? boardId
        let t = try resolveTarget(to)
        let card = try writer.addRef(to: source, targetBoardId: t.board, targetItemId: t.item, color: try color(o) ?? nil,
                                     placement: try placement(o, board: source))
        remember(o, index: index, entity: .item, id: card.id, kind: .ref)
    }

    mutating func boardNew(_ o: [String: JSONValue], index: Int) throws {
        guard let title = str(o, "title") else { throw LienzoError(.invalid, "board_new needs a title") }
        var parent: String? = boardId
        if o.keys.contains("parent") {
            if let p = str(o, "parent"), p != "/" { parent = try board(p).id } else { parent = nil }
        }
        var where_: Placement = .auto
        if let parent { where_ = try placement(o, board: parent) }
        let creation = try writer.createBoard(title: title, parentId: parent, placement: where_,
                                              cardColor: try color(o) ?? nil)
        remember(o, index: index, entity: .board, id: creation.board.id, kind: nil)
        if let card = creation.card, let n = refName(o) { refs[n + ".card"] = card.id }
    }

    mutating func renameBoard(_ o: [String: JSONValue]) throws {
        guard let title = str(o, "title") else { throw LienzoError(.invalid, "rename_board needs a title") }
        let b = try str(o, "board").map { try board($0) } ?? store.requireBoard(boardId)
        try writer.renameBoard(b.id, title: title)
    }

    mutating func layout(_ o: [String: JSONValue]) throws {
        guard let mode = LayoutMode(rawValue: (str(o, "mode") ?? "grid").lowercased()) else {
            throw LienzoError(.invalid, "mode must be grid, tree or cluster")
        }
        let b = try str(o, "board").map { try board($0).id } ?? boardId
        var items: [String]?
        if let a = o["items"]?.arrayValue { items = try a.compactMap(\.stringValue).map { try item($0).id } }
        try writer.autoLayout(board: b, mode: mode, itemIds: items)
    }
}
