import Foundation

/// Specification of a card to add.
public struct NewItem: Sendable {
    public var kind: ItemKind
    public var content: ItemContent
    public var color: ItemColor?
    /// Width (default: `kind.defaultWidth`).
    public var w: Double?
    /// Height (nil = auto; images default to the asset aspect ratio).
    public var h: Double?
    public var placement: Placement
    /// Column (item id) to insert the card into; position then follows the column.
    public var columnId: String?
    /// Index inside the column (nil = append).
    public var columnIndex: Int?

    public init(kind: ItemKind, content: ItemContent, color: ItemColor? = nil, w: Double? = nil, h: Double? = nil,
                placement: Placement = .auto, columnId: String? = nil, columnIndex: Int? = nil) {
        self.kind = kind; self.content = content; self.color = color; self.w = w; self.h = h
        self.placement = placement; self.columnId = columnId; self.columnIndex = columnIndex
    }

    public static func note(_ text: String, color: ItemColor? = nil, placement: Placement = .auto) -> NewItem {
        NewItem(kind: .note, content: ItemContent(text: text), color: color, placement: placement)
    }

    /// A sticky note, a shape or any other entry of the catalogue.
    public static func element(_ preset: ElementPreset, text: String, color: ItemColor? = nil, placement: Placement = .auto) -> NewItem {
        NewItem(kind: .note, content: preset.content(text: text), color: color, w: preset.width, placement: placement)
    }

    public static func column(_ title: String, placement: Placement = .auto) -> NewItem {
        NewItem(kind: .column, content: ItemContent(title: title), placement: placement)
    }

    /// Link card; YouTube URLs become video cards. `metadata` fills title/summary/image/site.
    public static func link(_ url: String, title: String? = nil, metadata: LinkMetadata? = nil, placement: Placement = .auto) -> NewItem {
        var c = ItemContent(url: url, title: title ?? metadata?.title)
        c.summary = metadata?.summary
        c.imageURL = metadata?.imageURL
        c.siteName = metadata?.siteName
        c.channel = metadata?.channel
        c.contentType = metadata?.contentType
        return NewItem(kind: .link, content: c, placement: placement)
    }

    public static func image(assetId: String, title: String? = nil, placement: Placement = .auto) -> NewItem {
        NewItem(kind: .image, content: ItemContent(title: title, assetId: assetId), placement: placement)
    }

    public static func ref(boardId: String, itemId: String? = nil, placement: Placement = .auto) -> NewItem {
        NewItem(kind: .ref, content: ItemContent(linkedBoardId: boardId, linkedItemId: itemId), placement: placement)
    }
}

/// Partial update of a card. nil fields are left unchanged. For double optionals, `.some(nil)`
/// clears the value (color -> default, h -> auto height, linkedItemId -> whole board).
public struct ItemPatch: Sendable {
    /// note only.
    public var text: String?
    /// link/video/image/column title; for a board card renames the linked board.
    public var title: String?
    /// link/video URL (video URLs must be YouTube).
    public var url: String?
    public var summary: String?
    public var imageURL: String?
    public var siteName: String?
    /// link/video: preview image asset (must exist; `""` clears).
    public var imageAssetId: String?
    /// link: site icon asset (must exist; `""` clears).
    public var iconAssetId: String?
    /// link: page mime type (`""` clears).
    public var contentType: String?
    /// video: channel name (`""` clears).
    public var channel: String?
    public var color: ItemColor??
    /// Setting x or y of an item inside a column takes it out of the column.
    public var x: Double?
    public var y: Double?
    public var w: Double?
    public var h: Double??
    public var z: Int?
    /// ref only: retarget.
    public var linkedBoardId: String?
    public var linkedItemId: String??
    /// note only: turns it into this element (`note` = the plain card). When the look changes, the card takes the
    /// element's width and an automatic height, unless the patch sets them.
    public var element: ElementPreset?
    /// text elements only: size of the letters (`TextScale`); `.some(nil)` back to the default. Unless the patch sets
    /// them, the width and a stored height scale with the letters (the text wraps as before, as with the corner handle).
    /// A note that stops being a text element loses its size.
    public var fontSize: Double??

    public init(text: String? = nil, title: String? = nil, url: String? = nil, summary: String? = nil,
                imageURL: String? = nil, siteName: String? = nil, color: ItemColor?? = nil, x: Double? = nil,
                y: Double? = nil, w: Double? = nil, h: Double?? = nil, z: Int? = nil,
                linkedBoardId: String? = nil, linkedItemId: String?? = nil) {
        self.text = text; self.title = title; self.url = url; self.summary = summary; self.imageURL = imageURL
        self.siteName = siteName; self.color = color; self.x = x; self.y = y; self.w = w; self.h = h; self.z = z
        self.linkedBoardId = linkedBoardId; self.linkedItemId = linkedItemId
    }

    public var isEmpty: Bool {
        text == nil && title == nil && url == nil && summary == nil && imageURL == nil && siteName == nil &&
            imageAssetId == nil && iconAssetId == nil && contentType == nil && channel == nil && color == nil && x == nil && y == nil && w == nil && h == nil && z == nil && linkedBoardId == nil && linkedItemId == nil
            && element == nil && fontSize == nil
    }
}

/// Target of `Writer.moveItems`.
public enum MoveTarget: Hashable, Sendable {
    /// The first item goes to (x, y); the others keep their offsets relative to it.
    case to(x: Double, y: Double)
    /// Translate every item.
    case by(dx: Double, dy: Double)
    /// Place next to an item (each moved item placed in turn, avoiding overlap).
    case near(itemId: String, direction: PlacementDirection)
    /// Into a column at `index` (nil = append), preserving the given order.
    case intoColumn(columnId: String, index: Int?)
    /// Out of their column, placed to the right of it.
    case outOfColumn
    /// To another board (auto placement there). Connections to items left behind are deleted.
    case board(boardId: String, placement: Placement)
}

/// Ids affected by a delete.
public struct DeleteResult: Codable, Hashable, Sendable {
    public var items: [String] = []
    public var connections: [String] = []
    public var boards: [String] = []
    public init() {}

    mutating func merge(_ o: DeleteResult) {
        items += o.items.filter { !items.contains($0) }
        connections += o.connections.filter { !connections.contains($0) }
        boards += o.boards.filter { !boards.contains($0) }
    }
}

extension Writer {
    // MARK: Add

    /// Adds a card. Validates kind-specific content:
    /// - note: text (may be empty); link: URL required (YouTube URLs become `video`);
    /// - video: YouTube URL (videoId derived, thumbnail set); image: existing asset (h from aspect);
    /// - ref: live target board (+ optional card in it); column: title required;
    /// - board: not allowed here, use `createBoard`.
    /// Placement: `columnId` > `placement`. Throws `not_found`, `invalid`, `readonly`.
    @discardableResult
    public func addItem(to boardId: String, _ spec: NewItem) throws -> Item {
        let board = try store.requireBoard(boardId)
        var kind = spec.kind
        var content = spec.content
        var h = spec.h
        if let w = spec.w { try Geometry.validateSize(w, "width") }
        if let h { try Geometry.validateSize(h, "height") }

        switch kind {
        case .note:
            var note = ItemContent(text: content.text ?? "")
            note.look = content.look
            note.icon = content.look == nil ? nil : content.icon
            if let size = content.fontSize {
                guard content.look == ElementLook.text.rawValue else {
                    throw LienzoError(.invalid, "fontSize only applies to text elements", hint: "add it with element text")
                }
                note.fontSize = try TextScale.validated(size)
            }
            content = note
        case .link, .video:
            let raw = content.url ?? (content.videoId.map { "https://www.youtube.com/watch?v=\($0)" } ?? "")
            guard let url = URLTools.normalize(raw) else {
                throw LienzoError(.invalid, "a \(kind.rawValue) needs a valid URL (got '\(raw)')")
            }
            content.url = url
            if let vid = YouTube.videoId(from: url) {
                kind = .video
                content.videoId = vid
                if content.imageURL == nil { content.imageURL = YouTube.thumbnailURL(vid) }
                content.summary = nil; content.siteName = nil; content.iconAssetId = nil; content.contentType = nil
            } else if kind == .video {
                throw LienzoError(.invalid, "not a YouTube URL: \(url)", hint: "add it as a link instead")
            } else {
                if content.siteName == nil { content.siteName = URL(string: url)?.host }
                content.videoId = nil; content.channel = nil
            }
            // Preview assets must exist in this library.
            if let a = content.imageAssetId, try store.asset(a) == nil { content.imageAssetId = nil }
            if let a = content.iconAssetId, try store.asset(a) == nil { content.iconAssetId = nil }
            content.text = nil; content.assetId = nil; content.linkedBoardId = nil; content.linkedItemId = nil
        case .image:
            guard let assetId = content.assetId, let asset = try store.asset(assetId) else {
                throw LienzoError(.notFound, "asset not found: \(content.assetId ?? "(none)")", hint: "import the file first")
            }
            content = ItemContent(title: content.title, assetId: asset.id)
        case .ref:
            guard let target = content.linkedBoardId, try store.board(target) != nil else {
                throw LienzoError(.notFound, "target board not found: \(content.linkedBoardId ?? "(none)")")
            }
            if let tid = content.linkedItemId {
                guard let t = try store.item(tid), t.boardId == target else {
                    throw LienzoError(.notFound, "target card not found in board \(target): \(tid)")
                }
            }
            content = ItemContent(linkedBoardId: target, linkedItemId: content.linkedItemId)
        case .column:
            let title = (content.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { throw LienzoError(.invalid, "a column needs a title") }
            content = ItemContent(title: title)
        case .board:
            throw LienzoError(.invalid, "board cards are created with createBoard", hint: "use `board new` / `add board`")
        }

        let w = spec.w ?? kind.defaultWidth
        if kind == .image, spec.h == nil, let assetId = content.assetId, let asset = try store.asset(assetId),
           let aw = asset.width, let ah = asset.height, aw > 0 {
            h = (w * Double(ah) / Double(aw)).rounded()
        }
        var item = Item(boardId: board.id, kind: kind, w: w, h: h, z: try nextZ(in: board.id), color: spec.color,
                        content: content, updatedBy: actor)
        if let columnId = spec.columnId {
            let column = try requireColumn(columnId, in: board.id)
            guard kind != .column else { throw LienzoError(.invalid, "columns cannot be nested") }
            item.parentItemId = column.id
            item.sortIndex = try sortIndex(inColumn: column.id, at: spec.columnIndex, excluding: [])
            let pos = try columnSlot(column: column, sortIndex: item.sortIndex)
            item.x = pos.x; item.y = pos.y
        } else {
            let pos = try position(w: item.w, h: item.estimatedHeight, in: board.id, placement: spec.placement, excluding: [])
            item.x = pos.x; item.y = pos.y
        }
        let committed = try commit(item: item, before: nil)
        if committed.kind == .column {
            // Cards added to it later in this write grow it: it is re-placed if it would overlap.
            if case .at = spec.placement {} else { autoPlacedColumns[committed.id] = (spec.placement, committed.x, committed.y) }
        }
        return committed
    }

    /// Adds a note.
    @discardableResult
    public func addNote(to boardId: String, text: String, color: ItemColor? = nil, w: Double? = nil,
                        placement: Placement = .auto, columnId: String? = nil) throws -> Item {
        try addItem(to: boardId, NewItem(kind: .note, content: ItemContent(text: text), color: color, w: w,
                                          placement: placement, columnId: columnId))
    }

    /// Adds a link card (or video card for YouTube URLs) with optional fetched metadata.
    @discardableResult
    public func addLink(to boardId: String, url: String, title: String? = nil, metadata: LinkMetadata? = nil,
                        color: ItemColor? = nil, placement: Placement = .auto, columnId: String? = nil) throws -> Item {
        var spec = NewItem.link(url, title: title, metadata: metadata, placement: placement)
        spec.color = color; spec.columnId = columnId
        return try addItem(to: boardId, spec)
    }

    /// Adds a column.
    @discardableResult
    public func addColumn(to boardId: String, title: String, color: ItemColor? = nil, placement: Placement = .auto) throws -> Item {
        try addItem(to: boardId, NewItem(kind: .column, content: ItemContent(title: title), color: color, placement: placement))
    }

    /// Adds an image card for an imported asset.
    @discardableResult
    public func addImage(to boardId: String, assetId: String, title: String? = nil, w: Double? = nil,
                         placement: Placement = .auto, columnId: String? = nil) throws -> Item {
        try addItem(to: boardId, NewItem(kind: .image, content: ItemContent(title: title, assetId: assetId), w: w,
                                          placement: placement, columnId: columnId))
    }

    /// Adds a `ref` card pointing at a board (or a card in it).
    @discardableResult
    public func addRef(to boardId: String, targetBoardId: String, targetItemId: String? = nil,
                       color: ItemColor? = nil, placement: Placement = .auto) throws -> Item {
        var spec = NewItem.ref(boardId: targetBoardId, itemId: targetItemId, placement: placement)
        spec.color = color
        return try addItem(to: boardId, spec)
    }

    // MARK: Edit

    /// Applies a patch to a card. See `ItemPatch` for per-kind rules. Throws `invalid` for fields
    /// that do not apply to the card's kind.
    /// A card whose title changes keeps the `[[Board#Card]]` links that named it working: they are rewritten
    /// in the same batch (see `keepingWikiLinks`). Board cards are renamed through `renameBoard`.
    @discardableResult
    public func editItem(_ id: String, _ patch: ItemPatch) throws -> Item {
        let current = try store.requireItem(id)
        guard current.kind != .board, patch.text != nil || patch.title != nil || patch.url != nil else {
            return try applyEdit(id, patch)
        }
        return try keepingWikiLinks(toBoards: [], items: [id]) { try applyEdit(id, patch) }
    }

    private func applyEdit(_ id: String, _ patch: ItemPatch) throws -> Item {
        let before = try store.requireItem(id)
        var item = before
        if let text = patch.text {
            guard item.kind == .note else { throw LienzoError(.invalid, "--text only applies to notes (card is a \(item.kind.rawValue))", hint: "use --title") }
            item.content.text = text
        }
        if let element = patch.element {
            guard item.kind == .note else { throw LienzoError(.invalid, "only notes can become an element (card is a \(item.kind.rawValue))") }
            if item.content.look != element.look?.rawValue {
                if patch.w == nil { item.w = element.width }
                if patch.h == nil { item.h = nil }
            }
            item.content.look = element.look?.rawValue
            item.content.icon = element.icon
        }
        if item.kind == .note, item.content.look == ElementLook.text.rawValue {
            if let size = patch.fontSize {
                let old = item.content.fontSize
                item.content.fontSize = try size.flatMap(TextScale.validated)
                let k = TextScale.factor(item.content.fontSize) / TextScale.factor(old)
                if k != 1 {
                    if patch.w == nil { item.w = min(max((item.w * k).rounded(), 1), Geometry.maxSize) }
                    if patch.h == nil, let h = item.h { item.h = min(max((h * k).rounded(), 1), Geometry.maxSize) }
                }
            }
        } else {
            if case .some(.some) = patch.fontSize {
                throw LienzoError(.invalid, "fontSize only applies to text elements (card is \(item.element?.id ?? item.kind.rawValue))",
                                  hint: "turn it into text first (element text)")
            }
            item.content.fontSize = nil
        }
        if let title = patch.title {
            switch item.kind {
            case .link, .video:
                item.content.title = title.isEmpty ? nil : title
                // A typed title survives "Actualizar vista previa" (`LinkPreviewMode.refresh`).
                item.content.titleEdited = title.isEmpty ? nil : true
            case .image:
                item.content.title = title.isEmpty ? nil : title
            case .column:
                let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { throw LienzoError(.invalid, "a column needs a title") }
                item.content.title = t
            case .board:
                guard let target = item.content.linkedBoardId else { throw LienzoError(.invalid, "board card has no board") }
                try renameBoard(target, title: title)
            case .note:
                throw LienzoError(.invalid, "notes have no separate title", hint: "edit the first line with --text")
            case .ref:
                throw LienzoError(.invalid, "a reference card shows its target's title")
            }
        }
        if let raw = patch.url {
            guard item.kind == .link || item.kind == .video else { throw LienzoError(.invalid, "--url only applies to links and videos") }
            guard let url = URLTools.normalize(raw) else { throw LienzoError(.invalid, "invalid URL: \(raw)") }
            if item.kind == .video {
                guard let vid = YouTube.videoId(from: url) else {
                    throw LienzoError(.invalid, "not a YouTube URL: \(url)", hint: "add it as a new link card instead")
                }
                if vid != item.content.videoId {
                    // The preview described the previous video (its title too, unless this patch gives one).
                    if patch.title == nil { item.content.title = nil; item.content.titleEdited = nil }
                    item.content.imageURL = YouTube.thumbnailURL(vid)
                    item.content.imageAssetId = nil
                    item.content.channel = nil
                }
                item.content.videoId = vid
            } else if let vid = YouTube.videoId(from: url) {
                // A link pointing at a YouTube video becomes a playable video card (as `addItem` does).
                item.kind = .video
                item.content.videoId = vid
                if patch.title == nil, url != item.content.url { item.content.title = nil; item.content.titleEdited = nil }
                item.content.summary = nil
                item.content.siteName = nil
                item.content.imageURL = YouTube.thumbnailURL(vid)
                item.content.imageAssetId = nil
                item.content.iconAssetId = nil
                item.content.contentType = nil
                if patch.w == nil, item.w == ItemKind.link.defaultWidth { item.w = ItemKind.video.defaultWidth }
                if patch.h == nil { item.h = nil }
            } else if url != item.content.url {
                // Metadata described the previous URL.
                if patch.title == nil { item.content.title = nil; item.content.titleEdited = nil }
                item.content.summary = nil
                item.content.imageURL = nil
                item.content.imageAssetId = nil
                item.content.iconAssetId = nil
                item.content.contentType = nil
                item.content.siteName = URL(string: url)?.host
            }
            item.content.url = url
        }
        if let s = patch.summary {
            guard item.kind == .link else { throw LienzoError(.invalid, "summary only applies to links") }
            item.content.summary = s.isEmpty ? nil : s
        }
        if let s = patch.siteName {
            guard item.kind == .link else { throw LienzoError(.invalid, "siteName only applies to links") }
            item.content.siteName = s.isEmpty ? nil : s
        }
        if let s = patch.imageURL {
            guard item.kind == .link || item.kind == .video else { throw LienzoError(.invalid, "imageURL only applies to links and videos") }
            item.content.imageURL = s.isEmpty ? nil : s
        }
        if let a = patch.imageAssetId {
            guard item.kind == .link || item.kind == .video else { throw LienzoError(.invalid, "imageAssetId only applies to links and videos") }
            if !a.isEmpty, try store.asset(a) == nil { throw LienzoError.notFound("asset", a) }
            item.content.imageAssetId = a.isEmpty ? nil : a
        }
        if let a = patch.iconAssetId {
            guard item.kind == .link else { throw LienzoError(.invalid, "iconAssetId only applies to links") }
            if !a.isEmpty, try store.asset(a) == nil { throw LienzoError.notFound("asset", a) }
            item.content.iconAssetId = a.isEmpty ? nil : a
        }
        if let s = patch.contentType {
            guard item.kind == .link else { throw LienzoError(.invalid, "contentType only applies to links") }
            item.content.contentType = s.isEmpty ? nil : s
        }
        if let s = patch.channel {
            guard item.kind == .video else { throw LienzoError(.invalid, "channel only applies to videos") }
            item.content.channel = s.isEmpty ? nil : s
        }
        if let target = patch.linkedBoardId {
            guard item.kind == .ref else { throw LienzoError(.invalid, "only reference cards can be retargeted") }
            guard try store.board(target) != nil else { throw LienzoError.notFound("board", target) }
            item.content.linkedBoardId = target
            if patch.linkedItemId == nil { item.content.linkedItemId = nil }
        }
        if let targetItem = patch.linkedItemId {
            guard item.kind == .ref else { throw LienzoError(.invalid, "only reference cards can be retargeted") }
            if let tid = targetItem {
                guard let t = try store.item(tid), t.boardId == item.content.linkedBoardId else {
                    throw LienzoError.notFound("card in target board", tid)
                }
            }
            item.content.linkedItemId = targetItem
        }
        if let color = patch.color { item.color = color }
        if let w = patch.w {
            try Geometry.validateSize(w, "width")
            if item.kind == .image, patch.h == nil, let oldH = item.h, item.w > 0 { item.h = (oldH * w / item.w).rounded() }
            item.w = w
        }
        if let h = patch.h {
            if let v = h { try Geometry.validateSize(v, "height") }
            item.h = h
        }
        if let z = patch.z { item.z = z }
        if patch.x != nil || patch.y != nil {
            if let x = patch.x { try Geometry.validateCoordinate(x, "x") }
            if let y = patch.y { try Geometry.validateCoordinate(y, "y") }
            item.x = patch.x ?? item.x
            item.y = patch.y ?? item.y
            item.parentItemId = nil
        }
        return try commit(item: item, before: before)
    }

    // MARK: Move

    /// Moves cards. Returns the updated items in input order.
    @discardableResult
    public func moveItems(_ ids: [String], to target: MoveTarget) throws -> [Item] {
        guard !ids.isEmpty else { return [] }
        let items = try ids.map { try store.requireItem($0) }
        let idSet = Set(items.map(\.id))
        switch target {
        case .to(let x, let y):
            try Geometry.validateCoordinate(x, "x")
            try Geometry.validateCoordinate(y, "y")
            return try translate(items, dx: x - items[0].x, dy: y - items[0].y)
        case .by(let dx, let dy):
            return try translate(items, dx: dx, dy: dy)
        case .near(let anchorId, let dir):
            let anchor = try store.requireItem(anchorId)
            guard !idSet.contains(anchor.id) else { throw LienzoError(.invalid, "cannot place an item next to itself") }
            var result: [Item] = []
            for i in items {
                guard i.boardId == anchor.boardId else {
                    throw LienzoError(.invalid, "item \(i.id) is on another board than \(anchor.id)", hint: "move it to the board first")
                }
                var n = i
                n.parentItemId = nil
                let h = try frameHeight(of: n)
                let pos = try position(w: n.w, h: h, in: n.boardId, placement: .near(itemId: anchor.id, direction: dir),
                                       excluding: idSet.subtracting(result.map(\.id)))
                n.x = pos.x; n.y = pos.y
                result.append(try commit(item: n, before: i))
            }
            return result
        case .intoColumn(let columnId, let index):
            let column = try requireColumn(columnId, in: items[0].boardId)
            var result: [Item] = []
            var insertAt = index
            for i in items {
                guard i.boardId == column.boardId else { throw LienzoError(.invalid, "item \(i.id) is on another board than the column") }
                guard i.kind != .column else { throw LienzoError(.invalid, "columns cannot be nested") }
                guard i.id != column.id else { throw LienzoError(.invalid, "cannot put a column inside itself") }
                var n = i
                n.parentItemId = column.id
                n.sortIndex = try sortIndex(inColumn: column.id, at: insertAt, excluding: [i.id])
                let pos = try columnSlot(column: column, sortIndex: n.sortIndex)
                n.x = pos.x; n.y = pos.y
                result.append(try commit(item: n, before: i))
                if let k = insertAt { insertAt = k + 1 }
            }
            return result
        case .outOfColumn:
            var result: [Item] = []
            for i in items {
                guard let colId = i.parentItemId else { result.append(i); continue }
                var n = i
                n.parentItemId = nil
                let anchor = try store.item(colId)
                let placement: Placement = anchor.map { .near(itemId: $0.id, direction: .right) } ?? .auto
                let pos = try position(w: n.w, h: n.estimatedHeight, in: n.boardId, placement: placement,
                                       excluding: Set([i.id]))
                n.x = pos.x; n.y = pos.y
                result.append(try commit(item: n, before: i))
            }
            return result
        case .board(let boardId, let placement):
            // `[[Board#Card]]` links to the moved cards (and path links to boards reparented through their
            // board cards) follow them, rewritten in this batch (see `keepingWikiLinks`).
            var heldBoards: Set<String> = [], heldItems: Set<String> = []
            for i in items where i.boardId != boardId {
                if i.kind == .board, let linked = i.content.linkedBoardId {
                    let t = try wikiTargets(ofBoardMove: linked)
                    heldBoards.formUnion(t.boards); heldItems.formUnion(t.items)
                } else {
                    heldItems.insert(i.id)
                    if i.kind == .column { heldItems.formUnion(try store.columnChildren(i.id).map(\.id)) }
                }
            }
            return try keepingWikiLinks(toBoards: heldBoards, items: heldItems) {
                try moveItems(items, idSet: idSet, toBoard: boardId, placement: placement)
            }
        }
    }

    /// `moveItems(.board)` without the wiki link rewrite (the caller holds the links).
    private func moveItems(_ input: [Item], idSet: Set<String>, toBoard boardId: String, placement: Placement) throws -> [Item] {
        var items = input
        let dest = try store.requireBoard(boardId)
        var result: [Item] = []
        items.sort { ($0.parentItemId == nil ? 0 : 1) < ($1.parentItemId == nil ? 0 : 1) }
        // Everything that travels: the given cards plus the cards inside moved columns (board cards
        // reparent their board instead and stay out of this set).
        var moving: Set<String> = []
        var followers: [String: [Item]] = [:]
        for i in items where i.boardId != dest.id && i.kind != .board {
            moving.insert(i.id)
            if i.kind == .column {
                let kids = try store.columnChildren(i.id).filter { !idSet.contains($0.id) }
                followers[i.id] = kids
                moving.formUnion(kids.map(\.id))
            }
        }
        // Connections cannot span boards: drop those whose other end stays behind.
        var moved: [Item] = []
        var columnDelta: [String: (dx: Double, dy: Double)] = [:]
        for id in moving {
            for c in try store.connections(of: id) {
                let other = c.fromId == id ? c.toId : c.fromId
                if !moving.contains(other) { try deleteConnection(c) }
            }
        }
        for i in items {
            guard i.boardId != dest.id else { result.append(i); continue }
            if i.kind == .board, let linked = i.content.linkedBoardId {
                // Moving a board card reparents its board.
                try reparentBoard(linked, toParent: dest.id, placement: placement)
                if let moved = try store.item(i.id) { result.append(moved) }
                continue
            }
            var n = i
            n.boardId = dest.id
            if let p = i.parentItemId, !idSet.contains(p) { n.parentItemId = nil }
            n.z = try nextZ(in: dest.id)
            if let p = n.parentItemId, let d = columnDelta[p] {
                n.x += d.dx; n.y += d.dy
            } else if n.parentItemId == nil {
                // Cards moved before this one are already on the destination: they are obstacles too.
                let pos = try position(w: n.w, h: try frameHeight(of: n), in: dest.id, placement: placement, excluding: [])
                n.x = pos.x; n.y = pos.y
            }
            let committed = try commit(item: n, before: i)
            result.append(committed)
            moved.append(committed)
            if i.kind == .column { columnDelta[i.id] = (committed.x - i.x, committed.y - i.y) }
            // Children of a moved column follow it, keeping their offset from the column.
            for child in followers[i.id] ?? [] {
                var c = child
                c.boardId = dest.id
                c.x += committed.x - i.x; c.y += committed.y - i.y
                moved.append(try commit(item: c, before: child))
            }
        }
        // Connections whose both ends moved follow them to the destination board.
        var seen: Set<String> = []
        for item in moved {
            for c in try store.connections(of: item.id) where c.boardId != dest.id && seen.insert(c.id).inserted {
                if let f = try store.item(c.fromId), let t = try store.item(c.toId), f.boardId == dest.id, t.boardId == dest.id {
                    var n = c; n.boardId = dest.id
                    _ = try commit(connection: n, before: c)
                }
            }
        }
        return result
    }

    /// Translates cards (taking them out of their columns), validating the resulting coordinates.
    private func translate(_ items: [Item], dx: Double, dy: Double) throws -> [Item] {
        guard dx.isFinite, dy.isFinite else { throw LienzoError(.invalid, "the offset must be finite") }
        return try items.map { i in
            var n = i; n.x += dx; n.y += dy; n.parentItemId = nil
            try Geometry.validateCoordinate(n.x, "x")
            try Geometry.validateCoordinate(n.y, "y")
            return try commit(item: n, before: i)
        }
    }

    // MARK: Duplicate

    /// Duplicates cards (and the connections among them) offset by (dx, dy). Column children are
    /// duplicated with their column. Board cards are duplicated as `ref` cards to the same board.
    @discardableResult
    public func duplicateItems(_ ids: [String], dx: Double = 30, dy: Double = 30) throws -> [Item] {
        var originals = try ids.map { try store.requireItem($0) }
        for o in originals where o.kind == .column {
            for c in try store.columnChildren(o.id) where !originals.contains(where: { $0.id == c.id }) { originals.append(c) }
        }
        var map: [String: String] = [:]
        for o in originals { map[o.id] = IDGenerator.make() }
        var created: [Item] = []
        for o in originals.sorted(by: { ($0.kind == .column ? 0 : 1) < ($1.kind == .column ? 0 : 1) }) {
            var n = o
            n.id = map[o.id]!
            n.createdAt = Date()
            n.x += dx; n.y += dy
            n.z = try nextZ(in: o.boardId)
            n.deleted = false
            if let p = o.parentItemId { n.parentItemId = map[p] ?? p }
            if o.kind == .board {
                n.kind = .ref
                n.content = ItemContent(linkedBoardId: o.content.linkedBoardId)
            }
            n.version = 0
            created.append(try commit(item: n, before: nil))
        }
        for o in originals {
            for c in try store.connections(of: o.id) where c.fromId == o.id {
                guard let f = map[c.fromId], let t = map[c.toId] else { continue }
                var n = c
                n.id = IDGenerator.make(); n.fromId = f; n.toId = t; n.createdAt = Date()
                _ = try commit(connection: n, before: nil)
            }
        }
        let order = Dictionary(uniqueKeysWithValues: created.map { ($0.id, $0) })
        return ids.compactMap { map[$0].flatMap { order[$0] } }
    }

    // MARK: Delete

    /// Soft-deletes items and/or connections by id. Deleting an item also deletes its connections;
    /// deleting a column releases its cards onto the canvas; deleting a `board` card deletes the child
    /// board only when `withBoards` is true.
    @discardableResult
    public func delete(_ ids: [String], withBoards: Bool = false) throws -> DeleteResult {
        var result = DeleteResult()
        for id in ids {
            if let item = try store.item(id) {
                result.merge(try deleteItem(item, withBoard: withBoards))
            } else if let c = try store.connection(id) {
                try deleteConnection(c)
                result.connections.append(c.id)
            } else if try store.item(id, includeDeleted: true) != nil || store.connection(id, includeDeleted: true) != nil {
                continue // already deleted (e.g. a connection removed with its item)
            } else {
                throw LienzoError.notFound("item or connection", id)
            }
        }
        return result
    }

    func deleteItem(_ item: Item, withBoard: Bool) throws -> DeleteResult {
        var result = DeleteResult()
        for c in try store.connections(of: item.id) {
            try deleteConnection(c)
            result.connections.append(c.id)
        }
        if item.kind == .column {
            let children = try store.columnChildren(item.id)
            for p in Geometry.columnChildPositions(column: item, children: children) {
                guard let child = children.first(where: { $0.id == p.id }) else { continue }
                var n = child
                n.parentItemId = nil; n.x = p.x; n.y = p.y
                try commit(item: n, before: child)
            }
        }
        var n = item
        n.deleted = true
        try commit(item: n, before: item)
        result.items.append(item.id)
        if withBoard, item.kind == .board, let linked = item.content.linkedBoardId, try store.board(linked) != nil {
            result.merge(try deleteBoard(linked))
        }
        return result
    }

    func deleteConnection(_ c: Connection) throws {
        var n = c
        n.deleted = true
        try commit(connection: n, before: c)
    }

    // MARK: - Placement helpers

    func requireColumn(_ id: String, in boardId: String) throws -> Item {
        guard let c = try store.item(id) else { throw LienzoError.notFound("column", id) }
        guard c.kind == .column else { throw LienzoError(.invalid, "\(id) is a \(c.kind.rawValue), not a column") }
        guard c.boardId == boardId else { throw LienzoError(.invalid, "column \(id) is on another board") }
        return c
    }

    /// sort_index for inserting at `index` among the column's children (excluding `excluding`).
    func sortIndex(inColumn columnId: String, at index: Int?, excluding: Set<String>) throws -> Double {
        let children = try store.columnChildren(columnId).filter { !excluding.contains($0.id) }
        guard !children.isEmpty else { return 0 }
        guard let index, index < children.count else { return (children.last!.sortIndex).rounded(.down) + 1 }
        if index <= 0 { return children[0].sortIndex - 1 }
        return (children[index - 1].sortIndex + children[index].sortIndex) / 2
    }

    /// Approximate canvas position of a card at `sortIndex` inside a column.
    func columnSlot(column: Item, sortIndex: Double) throws -> (x: Double, y: Double) {
        let before = try store.columnChildren(column.id).filter { $0.sortIndex < sortIndex }
        let y = before.reduce(column.y + Geometry.columnHeader) { $0 + Geometry.childHeight($1, in: column) + Geometry.columnSpacing }
        return (column.x + Geometry.columnInset, y)
    }

    func frameHeight(of item: Item) throws -> Double {
        if item.kind == .column { return Geometry.columnHeight(item, children: try store.columnChildren(item.id)) }
        return item.estimatedHeight
    }

    /// Resolves a placement to coordinates on `boardId`, ignoring `excluding` items as obstacles.
    func position(w: Double, h: Double, in boardId: String, placement: Placement, excluding: Set<String>) throws -> (x: Double, y: Double) {
        if case .at(let x, let y) = placement {
            try Geometry.validateCoordinate(x, "x")
            try Geometry.validateCoordinate(y, "y")
            return (x, y)
        }
        let all = try store.items(in: boardId)
        let frames = Geometry.frames(of: all)
        let occupied = frames.filter { !excluding.contains($0.key) }.map(\.value)
        switch placement {
        case .at(let x, let y):
            return (x, y)
        case .auto:
            return Geometry.findSlot(w: w, h: h, occupied: occupied)
        case .near(let anchorId, let dir):
            guard let anchor = try store.item(anchorId) else { throw LienzoError.notFound("item", anchorId) }
            guard anchor.boardId == boardId else {
                throw LienzoError(.invalid, "--near item \(anchorId) is on another board")
            }
            let anchorFrame = frames[anchor.parentItemId ?? anchor.id] ?? Rect(x: anchor.x, y: anchor.y, w: anchor.w, h: anchor.estimatedHeight)
            return Geometry.findSlot(w: w, h: h, occupied: occupied, near: anchorFrame, direction: dir)
        }
    }
}
