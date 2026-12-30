import Foundation

// MARK: - Enums

/// Kind of a card on a board.
public enum ItemKind: String, Codable, CaseIterable, Sendable {
    /// Markdown text (`content.text`). Checklists `- [ ]`, wiki links `[[Board]]`, `[[Board#Card]]`.
    case note
    /// Web page (`content.url`, optional `title`, `summary`, `imageURL`, `imageAssetId`, `iconAssetId`, `siteName`,
    /// `contentType`).
    case link
    /// YouTube video (`content.url`, `content.videoId`, optional `title`, `imageURL`, `imageAssetId`, `channel`).
    case video
    /// Image asset (`content.assetId`, optional `title`); `h` follows the image aspect ratio.
    case image
    /// Child board card living in the parent (`content.linkedBoardId`).
    case board
    /// Reference card to another board or a card in it (`linkedBoardId`, optional `linkedItemId`).
    case ref
    /// Column (`content.title`); contains items through `parentItemId` + `sortIndex`.
    case column

    /// Default card width for new items of this kind.
    public var defaultWidth: Double {
        switch self {
        case .note: return 220
        case .link: return 260
        case .video: return 320
        case .image: return 240
        case .board: return 220
        case .ref: return 220
        case .column: return 260
        }
    }
}

/// Named card/connection colors (nil = default). Agent convention: yellow idea, green decision,
/// red risk, purple question.
public enum ItemColor: String, Codable, CaseIterable, Sendable {
    case white, yellow, green, blue, red, purple

    /// Parses a color name; `nil`, `""`, `default`, `none` mean "no color" and return `.some(nil)`.
    /// Returns `nil` for unknown names.
    public static func parse(_ raw: String?) -> ItemColor?? {
        guard let raw else { return .some(nil) }
        let s = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if s.isEmpty || s == "default" || s == "none" || s == "null" { return .some(nil) }
        if let c = ItemColor(rawValue: s) { return .some(c) }
        return nil
    }
}

/// Board permission for agent writes. User writes are never blocked.
public enum BoardPermission: String, Codable, CaseIterable, Sendable {
    /// Agents write freely.
    case free
    /// Agent batches touching the board are stored with status `pending` for the user to accept/discard.
    case confirm
    /// Agent writes are rejected with error `readonly`.
    case readonly

    /// Ordering free < confirm < readonly (agents may only raise it).
    public var strictness: Int {
        switch self {
        case .free: return 0
        case .confirm: return 1
        case .readonly: return 2
        }
    }
}

/// Line style of a connection.
public enum ConnectionStyle: String, Codable, CaseIterable, Sendable {
    case solid, dashed, dotted
}

/// How a connection is drawn between its two cards (see `ConnectionRoute`).
/// `curved` and `elbow` pass through `Connection.points`; without points they get an automatic bend.
public enum ConnectionShape: String, Codable, CaseIterable, Sendable {
    /// One straight segment.
    case straight
    /// Smooth curve through the bend points.
    case curved
    /// Straight stretches joined by rounded corners at the bend points.
    case elbow
}

/// A bend point of a connection, relative to the midpoint between the centers of its two cards: the bend
/// follows the cards when they move, without writing the connection.
public struct ConnectionPoint: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }

    /// Most bend points a connection keeps.
    public static let maxCount = 32

    /// Points as stored: finite, within ±`Geometry.maxCoordinate`, at most `maxCount`; nil when there are none.
    static func normalized(_ points: [ConnectionPoint]?) -> [ConnectionPoint]? {
        guard let points, !points.isEmpty else { return nil }
        func clamp(_ v: Double) -> Double {
            v.isFinite && v != 0 ? min(max(v, -Geometry.maxCoordinate), Geometry.maxCoordinate) : 0
        }
        return points.prefix(maxCount).map { ConnectionPoint(x: clamp($0.x), y: clamp($0.y)) }
    }
}

/// Status of a batch.
public enum BatchStatus: String, Codable, CaseIterable, Sendable {
    case applied, pending, undone, discarded
}

/// Entity type recorded in the change log.
public enum EntityType: String, Codable, CaseIterable, Sendable {
    case board, item, connection
    /// A sidebar folder (schema v4). Its changes carry no board id.
    case folder
}

/// Operation recorded in the change log. Restoring a soft-deleted entity is recorded as `create`.
public enum ChangeOp: String, Codable, CaseIterable, Sendable {
    case create, update, delete
}

/// Edge kinds of the links index / navigation graph.
public enum LinkKind: String, Codable, CaseIterable, Sendable {
    /// Parent board -> child board (via the board card when present).
    case child
    /// Reference card -> target board/item.
    case ref
    /// Note -> `[[wiki link]]` target board/item (also `lienzo://` deep links in note text).
    case wiki
    /// Connection from item -> to item.
    case connection
}

// MARK: - Content

/// Kind-specific card payload stored as JSON in `items.content`. Only the fields relevant to the
/// item's kind are set; nil fields are omitted from JSON.
public struct ItemContent: Codable, Hashable, Sendable {
    /// note: markdown text.
    public var text: String?
    /// link/video: URL string.
    public var url: String?
    /// link/video/image/column: title.
    public var title: String?
    /// link: description (OpenGraph/meta description).
    public var summary: String?
    /// link: preview image URL (og:image), kept as the source of `imageAssetId`. video: thumbnail URL.
    public var imageURL: String?
    /// link/video: stored copy of the preview image (asset id; downloaded once, ≤ 1200 px, or the rendered first
    /// page of a PDF). Apps show it before `imageURL`: it works offline and travels in `.lienzo` files.
    public var imageAssetId: String?
    /// link: site icon (asset id), stored only when there is no preview image; shown next to the title.
    public var iconAssetId: String?
    /// link: site name (og:site_name) or host.
    public var siteName: String?
    /// link: mime type of the page (`text/html`, `application/pdf`, …), set by the link preview.
    public var contentType: String?
    /// video: YouTube channel name.
    public var channel: String?
    /// image: asset id (sha256 hex).
    public var assetId: String?
    /// video: YouTube video id.
    public var videoId: String?
    /// board/ref: target board id.
    public var linkedBoardId: String?
    /// ref: optional target card id inside `linkedBoardId`.
    public var linkedItemId: String?
    /// link/video: `true` when the title was typed by the user or an agent (`editItem` with a title), not fetched:
    /// "Actualizar vista previa" (`LinkPreviewMode.refresh`) then keeps it. Absent otherwise; cleared with the title.
    public var titleEdited: Bool?
    /// note: how it is drawn (`ElementLook`); absent = the plain card. Kept as text so that a look added by a later
    /// version survives an edit made here.
    public var look: String?
    /// note: icon drawn above the text of a shape (`ElementIcon`).
    public var icon: String?
    /// note with look `text` only: size of its letters in board units (`TextScale`, 8…400, one decimal); absent = 18.
    public var fontSize: Double?

    public init(text: String? = nil, url: String? = nil, title: String? = nil, summary: String? = nil,
                imageURL: String? = nil, siteName: String? = nil, assetId: String? = nil,
                videoId: String? = nil, linkedBoardId: String? = nil, linkedItemId: String? = nil,
                imageAssetId: String? = nil, iconAssetId: String? = nil, contentType: String? = nil, channel: String? = nil,
                titleEdited: Bool? = nil) {
        self.text = text; self.url = url; self.title = title; self.summary = summary
        self.imageURL = imageURL; self.siteName = siteName; self.assetId = assetId
        self.videoId = videoId; self.linkedBoardId = linkedBoardId; self.linkedItemId = linkedItemId
        self.imageAssetId = imageAssetId; self.iconAssetId = iconAssetId; self.contentType = contentType; self.channel = channel
        self.titleEdited = titleEdited
    }

    /// Asset ids the card shows: `assetId` (image cards), `imageAssetId`, `iconAssetId`.
    public var assetIds: [String] { [assetId, imageAssetId, iconAssetId].compactMap { $0 } }

    public static func note(_ text: String) -> ItemContent { ItemContent(text: text) }
    public static func column(_ title: String) -> ItemContent { ItemContent(title: title) }
}

// MARK: - Entities

/// A board. Boards form a tree via `parentId` (nil = root).
public struct Board: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var parentId: String?
    public var permission: BoardPermission
    /// Folder holding this board in the sidebar (schema v4). Only top-level boards (no `parentId`) are in a folder:
    /// the writer clears it whenever the board gets a parent. A folder that is missing or deleted means the root.
    /// Local organization: never in `.lienzo` archives or sync documents.
    public var folderId: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var updatedBy: String
    public var version: Int
    public var deleted: Bool

    public init(id: String = IDGenerator.make(), title: String, parentId: String? = nil,
                permission: BoardPermission = .free, folderId: String? = nil, createdAt: Date = Date(), updatedAt: Date = Date(),
                updatedBy: String = Actor.user, version: Int = 1, deleted: Bool = false) {
        self.id = id; self.title = title; self.parentId = parentId; self.permission = permission
        self.folderId = folderId
        self.createdAt = createdAt; self.updatedAt = updatedAt; self.updatedBy = updatedBy
        self.version = version; self.deleted = deleted
    }

    /// `lienzo://b/<id>`
    public var deepLink: String { DeepLink.board(id) }
}

/// A sidebar folder (schema v4): an organization-only container with no canvas. It holds boards (top-level ones,
/// which have no board card anywhere) and other folders, at the library root or inside another folder; never
/// inside a board. Folders are not part of board paths, wiki links, deep links, search or permissions.
public struct Folder: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    /// Parent folder (nil = library root).
    public var parentId: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var updatedBy: String
    public var version: Int
    public var deleted: Bool

    public init(id: String = IDGenerator.make(), title: String, parentId: String? = nil, createdAt: Date = Date(),
                updatedAt: Date = Date(), updatedBy: String = Actor.user, version: Int = 1, deleted: Bool = false) {
        self.id = id; self.title = title; self.parentId = parentId
        self.createdAt = createdAt; self.updatedAt = updatedAt; self.updatedBy = updatedBy
        self.version = version; self.deleted = deleted
    }
}

/// A card on a board.
public struct Item: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var boardId: String
    public var kind: ItemKind
    public var x: Double
    public var y: Double
    public var w: Double
    /// nil = auto height (use `estimatedHeight` for layout).
    public var h: Double?
    public var z: Int
    public var color: ItemColor?
    /// Column containing this item (nil = free on the canvas).
    public var parentItemId: String?
    /// Order inside the column (ascending).
    public var sortIndex: Double
    public var content: ItemContent
    public var createdAt: Date
    public var updatedAt: Date
    public var updatedBy: String
    public var version: Int
    public var deleted: Bool

    public init(id: String = IDGenerator.make(), boardId: String, kind: ItemKind, x: Double = 0, y: Double = 0,
                w: Double? = nil, h: Double? = nil, z: Int = 0, color: ItemColor? = nil,
                parentItemId: String? = nil, sortIndex: Double = 0, content: ItemContent = ItemContent(),
                createdAt: Date = Date(), updatedAt: Date = Date(), updatedBy: String = Actor.user,
                version: Int = 1, deleted: Bool = false) {
        self.id = id; self.boardId = boardId; self.kind = kind; self.x = x; self.y = y
        self.w = w ?? kind.defaultWidth; self.h = h; self.z = z; self.color = color
        self.parentItemId = parentItemId; self.sortIndex = sortIndex; self.content = content
        self.createdAt = createdAt; self.updatedAt = updatedAt; self.updatedBy = updatedBy
        self.version = version; self.deleted = deleted
    }

    /// Title derivable from the item alone: note first line stripped of markdown, link/video/image
    /// title (or URL/host), column title. Board/ref cards need the target board title; use
    /// `LienzoStore.displayTitle(of:)` for those. Returns nil when nothing is available.
    public var intrinsicTitle: String? {
        switch kind {
        case .note:
            return MarkdownText.firstLineTitle(content.text ?? "")
        case .link, .video:
            if let t = content.title, !t.isEmpty { return t }
            return content.url
        case .image:
            if let t = content.title, !t.isEmpty { return t }
            return nil
        case .column:
            return content.title
        case .board, .ref:
            return content.title
        }
    }

    /// Height used for layout when the rendered height is unknown (`h == nil`).
    /// Columns: use `LienzoStore.frame(of:)`/`Geometry` which accounts for children.
    public var estimatedHeight: Double {
        if let h { return h }
        switch kind {
        case .note:
            let text = content.text ?? ""
            if let look { return look.estimatedHeight(text: text, width: w, icon: content.icon != nil, fontScale: fontScale) }
            let charsPerLine = max(10, (w - 24) / 7.2)
            let lines = MarkdownText.lines(text)
                .reduce(0.0) { $0 + max(1, ceil(Double($1.count) / charsPerLine)) }
            return 24 + lines * 19
        case .link:
            // Room for the preview image when the card has one (its source URL or the stored copy).
            return content.imageURL == nil && content.imageAssetId == nil ? 90 : 90 + w * 0.52
        case .video: return w * 9 / 16 + 56
        case .image: return w * 0.75
        case .board: return 140
        case .ref: return 90
        case .column: return 120
        }
    }

    /// `lienzo://b/<boardId>#<id>`
    public var deepLink: String { DeepLink.item(boardId: boardId, itemId: id) }
}

/// A connection (arrow) between two items of the same board.
public struct Connection: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var boardId: String
    public var fromId: String
    public var toId: String
    public var label: String?
    public var color: ItemColor?
    public var style: ConnectionStyle?
    /// Nil: never chosen; each app draws its default arrow.
    public var shape: ConnectionShape?
    /// Bend points from the source to the target (nil when there are none; unused by `straight`).
    public var points: [ConnectionPoint]?
    public var createdAt: Date
    public var updatedAt: Date
    public var updatedBy: String
    public var version: Int
    public var deleted: Bool

    public init(id: String = IDGenerator.make(), boardId: String, fromId: String, toId: String,
                label: String? = nil, color: ItemColor? = nil, style: ConnectionStyle? = nil,
                shape: ConnectionShape? = nil, points: [ConnectionPoint]? = nil,
                createdAt: Date = Date(), updatedAt: Date = Date(), updatedBy: String = Actor.user,
                version: Int = 1, deleted: Bool = false) {
        self.id = id; self.boardId = boardId; self.fromId = fromId; self.toId = toId
        self.label = label; self.color = color; self.style = style
        self.shape = shape; self.points = points
        self.createdAt = createdAt; self.updatedAt = updatedAt; self.updatedBy = updatedBy
        self.version = version; self.deleted = deleted
    }
}

/// Stored binary asset (image). `id` is the sha256 hex of the bytes; file at `assets/<id>`.
public struct Asset: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var mime: String
    public var size: Int
    public var originalName: String?
    public var width: Int?
    public var height: Int?
    public var createdAt: Date

    public init(id: String, mime: String, size: Int, originalName: String?, width: Int?, height: Int?, createdAt: Date = Date()) {
        self.id = id; self.mime = mime; self.size = size; self.originalName = originalName
        self.width = width; self.height = height; self.createdAt = createdAt
    }

    public var isImage: Bool { mime.hasPrefix("image/") }
}

/// A batch groups the changes of one logical operation (one CLI invocation, one MCP tool call,
/// one `apply` plan, one app gesture).
public struct Batch: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var actor: String
    public var intent: String?
    public var status: BatchStatus
    public var createdAt: Date
    /// When this batch is the undo of another batch, that batch's id.
    public var undoOf: String?

    public init(id: String, actor: String, intent: String?, status: BatchStatus, createdAt: Date, undoOf: String? = nil) {
        self.id = id; self.actor = actor; self.intent = intent; self.status = status
        self.createdAt = createdAt; self.undoOf = undoOf
    }
}

/// One row of the change log.
public struct Change: Codable, Hashable, Sendable {
    /// Monotonic sequence number (global across the library).
    public var seq: Int
    public var batchId: String
    /// Board affected (for board entities: the board itself).
    public var boardId: String?
    public var entity: EntityType
    public var entityId: String
    public var op: ChangeOp
    public var actor: String
    /// Full entity JSON before the change (nil for create of a new entity).
    public var before: JSONValue?
    /// Full entity JSON after the change.
    public var after: JSONValue?
    public var at: Date

    public init(seq: Int, batchId: String, boardId: String?, entity: EntityType, entityId: String, op: ChangeOp,
                actor: String, before: JSONValue?, after: JSONValue?, at: Date) {
        self.seq = seq; self.batchId = batchId; self.boardId = boardId; self.entity = entity
        self.entityId = entityId; self.op = op; self.actor = actor; self.before = before
        self.after = after; self.at = at
    }

    /// Version of the entity after this change (from the `after` snapshot).
    public var afterVersion: Int? { after?["version"]?.doubleValue.map { Int(clamping: $0) } }
}

/// A row of the links index.
public struct Link: Codable, Hashable, Sendable {
    public var sourceBoardId: String
    public var sourceItemId: String?
    public var targetBoardId: String
    public var targetItemId: String?
    public var kind: LinkKind

    public init(sourceBoardId: String, sourceItemId: String?, targetBoardId: String, targetItemId: String?, kind: LinkKind) {
        self.sourceBoardId = sourceBoardId; self.sourceItemId = sourceItemId
        self.targetBoardId = targetBoardId; self.targetItemId = targetItemId; self.kind = kind
    }
}

/// Full read of a board.
public struct BoardSnapshot: Codable, Hashable, Sendable {
    public var board: Board
    /// Board path, e.g. `/Investigación/Lanzamiento Q1`.
    public var path: String
    /// Live items ordered by z then creation.
    public var items: [Item]
    /// Live connections.
    public var connections: [Connection]

    public init(board: Board, path: String, items: [Item], connections: [Connection]) {
        self.board = board; self.path = path; self.items = items; self.connections = connections
    }
}

// MARK: - Deep links

public enum DeepLink {
    public static let scheme = "lienzo"

    public static func board(_ id: String) -> String { "lienzo://b/\(id)" }
    public static func item(boardId: String, itemId: String) -> String { "lienzo://b/\(boardId)#\(itemId)" }

    /// Parses `lienzo://b/<boardId>` or `lienzo://b/<boardId>#<itemId>`.
    public static func parse(_ s: String) -> (boardId: String, itemId: String?)? {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("lienzo://b/") else { return nil }
        let rest = trimmed.dropFirst("lienzo://b/".count)
        let parts = rest.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let board = String(parts[0]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !board.isEmpty else { return nil }
        let item = parts.count > 1 && !parts[1].isEmpty ? String(parts[1]) : nil
        return (board, item)
    }
}
