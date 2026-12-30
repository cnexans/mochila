package dev.lienzo.core

import kotlin.math.ceil
import kotlin.math.max

// MARK: - Enums (raw values identical to LienzoCore)

/** Kind of a card on a board. */
enum class ItemKind(override val raw: String, val defaultWidth: Double) : RawEnum {
    NOTE("note", 220.0), LINK("link", 260.0), VIDEO("video", 320.0), IMAGE("image", 240.0),
    BOARD("board", 220.0), REF("ref", 220.0), COLUMN("column", 260.0);

    companion object {
        fun from(raw: String?): ItemKind? = entries.firstOrNull { it.raw == raw }
    }
}

/** Named card/connection colors (null = default). */
enum class ItemColor(override val raw: String) : RawEnum {
    WHITE("white"), YELLOW("yellow"), GREEN("green"), BLUE("blue"), RED("red"), PURPLE("purple");

    /** Result of [parse]: `valid` false means the name is unknown (reject); else `color` (null = clear). */
    data class Parsed(val valid: Boolean, val color: ItemColor?)

    companion object {
        fun from(raw: String?): ItemColor? = entries.firstOrNull { it.raw == raw }

        /** null/""/`default`/`none`/`null` -> clear; valid name -> color; unknown -> invalid. */
        fun parse(raw: String?): Parsed {
            if (raw == null) return Parsed(true, null)
            val s = raw.trimSwiftWhitespace().lowercase()
            if (s.isEmpty() || s == "default" || s == "none" || s == "null") return Parsed(true, null)
            return from(s)?.let { Parsed(true, it) } ?: Parsed(false, null)
        }
    }
}

/** Board permission for agent writes. */
enum class BoardPermission(override val raw: String, val strictness: Int) : RawEnum {
    FREE("free", 0), CONFIRM("confirm", 1), READONLY("readonly", 2);

    companion object {
        fun from(raw: String?): BoardPermission? = entries.firstOrNull { it.raw == raw }
    }
}

enum class ConnectionStyle(override val raw: String) : RawEnum {
    SOLID("solid"), DASHED("dashed"), DOTTED("dotted");

    companion object {
        fun from(raw: String?): ConnectionStyle? = entries.firstOrNull { it.raw == raw }
    }
}

/**
 * How a connection is drawn between its two cards (see [ConnectionRoute]): one straight segment, a smooth curve
 * through [Connection.points], or straight stretches joined by rounded corners at them. Without points, `curved`
 * and `elbow` get an automatic bend.
 */
enum class ConnectionShape(override val raw: String) : RawEnum {
    STRAIGHT("straight"), CURVED("curved"), ELBOW("elbow");

    companion object {
        fun from(raw: String?): ConnectionShape? = entries.firstOrNull { it.raw == raw }
    }
}

/**
 * A bend point of a connection, relative to the midpoint between the centers of its two cards: the bend follows
 * the cards when they move, without writing the connection.
 */
data class ConnectionPoint(val x: Double, val y: Double) : JsonEncodable {
    override fun toJson() = jsonObject("x" to x, "y" to y)

    companion object {
        /** Most bend points a connection keeps. */
        const val MAX_COUNT = 32

        fun fromJson(v: JsonValue) = ConnectionPoint(v.requireTypedDbl("x"), v.requireTypedDbl("y"))

        fun listFromJson(v: JsonValue): List<ConnectionPoint> =
            (v as? JsonValue.Arr ?: throw LienzoException.invalid("points must be an array")).items.map(::fromJson)

        /** Points as stored: finite, within the coordinate limit, at most [MAX_COUNT]; null when there are none. */
        internal fun normalized(points: List<ConnectionPoint>?): List<ConnectionPoint>? {
            if (points.isNullOrEmpty()) return null
            fun clamp(v: Double) = if (v.isFinite() && v != 0.0) v.coerceIn(-Geometry.MAX_COORDINATE, Geometry.MAX_COORDINATE) else 0.0
            return points.take(MAX_COUNT).map { ConnectionPoint(clamp(it.x), clamp(it.y)) }
        }
    }
}

enum class BatchStatus(override val raw: String) : RawEnum {
    APPLIED("applied"), PENDING("pending"), UNDONE("undone"), DISCARDED("discarded");

    companion object {
        fun from(raw: String?): BatchStatus? = entries.firstOrNull { it.raw == raw }
    }
}

enum class EntityType(override val raw: String) : RawEnum {
    BOARD("board"), ITEM("item"), CONNECTION("connection"),
    /** A sidebar folder (schema v4). Its changes carry no board id. */
    FOLDER("folder");

    companion object {
        fun from(raw: String?): EntityType? = entries.firstOrNull { it.raw == raw }
    }
}

/** Change-log operation; restoring a soft-deleted entity is recorded as `create`. */
enum class ChangeOp(override val raw: String) : RawEnum {
    CREATE("create"), UPDATE("update"), DELETE("delete");

    companion object {
        fun from(raw: String?): ChangeOp? = entries.firstOrNull { it.raw == raw }
    }
}

/** Edge kinds of the links index. */
enum class LinkKind(override val raw: String) : RawEnum {
    CHILD("child"), REF("ref"), WIKI("wiki"), CONNECTION("connection");

    companion object {
        fun from(raw: String?): LinkKind? = entries.firstOrNull { it.raw == raw }
    }
}

// MARK: - Content

/** Kind-specific card payload stored as JSON in `items.content` (null fields omitted). */
data class ItemContent(
    val text: String? = null,
    val url: String? = null,
    val title: String? = null,
    val summary: String? = null,
    /** link: preview image source (og:image), kept as the origin of [imageAssetId]. video: thumbnail URL. */
    val imageURL: String? = null,
    val siteName: String? = null,
    val assetId: String? = null,
    val videoId: String? = null,
    val linkedBoardId: String? = null,
    val linkedItemId: String? = null,
    /**
     * link/video: stored copy of the preview image (asset id; downloaded once, ≤ 1200 px, or the rendered first page
     * of a PDF). Apps draw it before [imageURL]: it works offline and travels inside `.lienzo` files.
     */
    val imageAssetId: String? = null,
    /** link: site icon (asset id), stored only when there is no preview image; drawn next to the title. */
    val iconAssetId: String? = null,
    /** link: mime type of the page or file (`text/html`, `application/pdf`, `image/png`…), set by the preview. */
    val contentType: String? = null,
    /** video: YouTube channel name. */
    val channel: String? = null,
    /**
     * link/video: `true` when the title was typed by the user or an agent (`editItem` with a title), not fetched: a
     * refresh ([LinkPreviewMode.REFRESH]) then keeps it. Null otherwise; cleared with the title.
     */
    val titleEdited: Boolean? = null,
    /**
     * note: how it is drawn ([ElementLook]); absent = the plain card. Kept as text so that a look added by a later
     * version survives an edit made here.
     */
    val look: String? = null,
    /** note: icon drawn above the text of a shape ([ElementIcon]). */
    val icon: String? = null,
    /** note with look `text` only: size of its letters in board units ([TextScale], 8…400, one decimal); null = 18. */
    val fontSize: Double? = null,
) : JsonEncodable {
    /** Asset ids the card shows: [assetId] (image cards), [imageAssetId], [iconAssetId]. */
    val assetIds: List<String> get() = listOfNotNull(assetId, imageAssetId, iconAssetId)

    override fun toJson() = jsonObject(
        "text" to text, "url" to url, "title" to title, "summary" to summary, "imageURL" to imageURL,
        "siteName" to siteName, "assetId" to assetId, "videoId" to videoId, "linkedBoardId" to linkedBoardId,
        "linkedItemId" to linkedItemId, "imageAssetId" to imageAssetId, "iconAssetId" to iconAssetId,
        "contentType" to contentType, "channel" to channel, "titleEdited" to titleEdited,
        "look" to look, "icon" to icon, "fontSize" to fontSize,
    )

    companion object {
        fun note(text: String) = ItemContent(text = text)
        fun column(title: String) = ItemContent(title = title)

        fun fromJson(v: JsonValue?): ItemContent {
            if (v == null || v !is JsonValue.Obj) return ItemContent()
            return ItemContent(
                text = v.typedStr("text"), url = v.typedStr("url"), title = v.typedStr("title"), summary = v.typedStr("summary"),
                imageURL = v.typedStr("imageURL"), siteName = v.typedStr("siteName"), assetId = v.typedStr("assetId"),
                videoId = v.typedStr("videoId"), linkedBoardId = v.typedStr("linkedBoardId"), linkedItemId = v.typedStr("linkedItemId"),
                imageAssetId = v.typedStr("imageAssetId"), iconAssetId = v.typedStr("iconAssetId"),
                contentType = v.typedStr("contentType"), channel = v.typedStr("channel"), titleEdited = v.typedBool("titleEdited"),
                look = v.typedStr("look"), icon = v.typedStr("icon"), fontSize = v.typedDbl("fontSize"),
            )
        }
    }
}

// MARK: - Entities

/** A board. Boards form a tree via `parentId` (null = root). Timestamps are unix seconds. */
data class Board(
    var id: String = IdGenerator.make(),
    var title: String,
    var parentId: String? = null,
    var permission: BoardPermission = BoardPermission.FREE,
    /**
     * Folder holding this board in the sidebar (schema v4). Only top-level boards (no [parentId]) are in a folder: the
     * writer clears it whenever the board gets a parent. A folder that is missing or deleted means the root. Local
     * organization: never in `.lienzo` archives or sync documents.
     */
    var folderId: String? = null,
    var createdAt: Double = LienzoClock.now(),
    var updatedAt: Double = createdAt,
    var updatedBy: String = Actor.USER,
    var version: Int = 1,
    var deleted: Boolean = false,
) : JsonEncodable {
    /** `lienzo://b/<id>` */
    val deepLink: String get() = DeepLink.board(id)

    override fun toJson() = jsonObject(
        "id" to id, "title" to title, "parentId" to parentId, "permission" to permission, "folderId" to folderId,
        "createdAt" to createdAt, "updatedAt" to updatedAt, "updatedBy" to updatedBy, "version" to version, "deleted" to deleted,
    )

    companion object {
        fun fromJson(v: JsonValue) = Board(
            id = v.requireTypedStr("id"), title = v.requireTypedStr("title"), parentId = v.typedStr("parentId"),
            permission = BoardPermission.from(v.typedStr("permission")) ?: throw LienzoException.invalid("bad permission"),
            folderId = v.typedStr("folderId"),
            createdAt = v.requireTypedDbl("createdAt"), updatedAt = v.requireTypedDbl("updatedAt"),
            updatedBy = v.requireTypedStr("updatedBy"), version = v.requireInt("version"), deleted = v.requireBool("deleted"),
        )
    }
}

/**
 * A sidebar folder (schema v4): an organization-only container with no canvas. It holds boards (top-level ones, which
 * have no board card anywhere) and other folders, at the library root or inside another folder; never inside a
 * board. Folders are not part of board paths, wiki links, deep links, search or permissions. Twin of `Folder`.
 */
data class Folder(
    var id: String = IdGenerator.make(),
    var title: String,
    /** Parent folder (null = library root). */
    var parentId: String? = null,
    var createdAt: Double = LienzoClock.now(),
    var updatedAt: Double = createdAt,
    var updatedBy: String = Actor.USER,
    var version: Int = 1,
    var deleted: Boolean = false,
) : JsonEncodable {
    override fun toJson() = jsonObject(
        "id" to id, "title" to title, "parentId" to parentId, "createdAt" to createdAt, "updatedAt" to updatedAt,
        "updatedBy" to updatedBy, "version" to version, "deleted" to deleted,
    )

    companion object {
        fun fromJson(v: JsonValue) = Folder(
            id = v.requireTypedStr("id"), title = v.requireTypedStr("title"), parentId = v.typedStr("parentId"),
            createdAt = v.requireTypedDbl("createdAt"), updatedAt = v.requireTypedDbl("updatedAt"),
            updatedBy = v.requireTypedStr("updatedBy"), version = v.requireInt("version"), deleted = v.requireBool("deleted"),
        )
    }
}

/** A card on a board. Positions are top-left in board coordinates (y grows downward). */
data class Item(
    var id: String = IdGenerator.make(),
    var boardId: String,
    var kind: ItemKind,
    var x: Double = 0.0,
    var y: Double = 0.0,
    var w: Double = kind.defaultWidth,
    /** null = auto height (use [estimatedHeight]). */
    var h: Double? = null,
    var z: Int = 0,
    var color: ItemColor? = null,
    /** Column containing this item (null = free on the canvas). */
    var parentItemId: String? = null,
    /** Order inside the column (ascending). */
    var sortIndex: Double = 0.0,
    var content: ItemContent = ItemContent(),
    var createdAt: Double = LienzoClock.now(),
    var updatedAt: Double = createdAt,
    var updatedBy: String = Actor.USER,
    var version: Int = 1,
    var deleted: Boolean = false,
) : JsonEncodable {

    /** Title derivable from the item alone (board/ref cards need the store: use `displayTitle`). */
    val intrinsicTitle: String?
        get() = when (kind) {
            ItemKind.NOTE -> MarkdownText.firstLineTitle(content.text ?: "")
            ItemKind.LINK, ItemKind.VIDEO -> content.title?.takeIf { it.isNotEmpty() } ?: content.url
            ItemKind.IMAGE -> content.title?.takeIf { it.isNotEmpty() }
            ItemKind.COLUMN, ItemKind.BOARD, ItemKind.REF -> content.title
        }

    /** Height used for layout when the rendered height is unknown (`h == null`). */
    val estimatedHeight: Double
        get() {
            h?.let { return it }
            return when (kind) {
                ItemKind.NOTE -> {
                    val text = content.text ?: ""
                    look?.let { return it.estimatedHeight(text, w, icon = content.icon != null, fontScale = fontScale) }
                    val charsPerLine = max(10.0, (w - 24) / 7.2)
                    val lines = text.splitLines(omittingEmpty = false)
                        .fold(0.0) { acc, line -> acc + max(1.0, ceil(line.graphemeCount() / charsPerLine)) }
                    24 + lines * 19
                }
                // Room for the preview image when the card has one (its source URL or the stored copy).
                ItemKind.LINK -> if (content.imageURL == null && content.imageAssetId == null) 90.0 else 90 + w * 0.52
                ItemKind.VIDEO -> w * 9 / 16 + 56
                ItemKind.IMAGE -> w * 0.75
                ItemKind.BOARD -> 140.0
                ItemKind.REF -> 90.0
                ItemKind.COLUMN -> 120.0
            }
        }

    /** `lienzo://b/<boardId>#<id>` */
    val deepLink: String get() = DeepLink.item(boardId, id)

    override fun toJson() = jsonObject(
        "id" to id, "boardId" to boardId, "kind" to kind, "x" to x, "y" to y, "w" to w, "h" to h, "z" to z,
        "color" to color, "parentItemId" to parentItemId, "sortIndex" to sortIndex, "content" to content,
        "createdAt" to createdAt, "updatedAt" to updatedAt, "updatedBy" to updatedBy, "version" to version,
        "deleted" to deleted,
    )

    companion object {
        fun fromJson(v: JsonValue): Item {
            val kind = ItemKind.from(v.typedStr("kind")) ?: throw LienzoException.invalid("bad item kind ${v["kind"]}")
            val colorRaw = v.typedStr("color")
            return Item(
                id = v.requireTypedStr("id"), boardId = v.requireTypedStr("boardId"), kind = kind,
                x = v.requireTypedDbl("x"), y = v.requireTypedDbl("y"), w = v.requireTypedDbl("w"), h = v.typedDbl("h"),
                z = v.requireInt("z"),
                color = colorRaw?.let { ItemColor.from(it) ?: throw LienzoException.invalid("bad color $it") },
                parentItemId = v.typedStr("parentItemId"), sortIndex = v.requireTypedDbl("sortIndex"),
                content = ItemContent.fromJson(v["content"] as? JsonValue.Obj ?: throw LienzoException.invalid("missing \"content\"")),
                createdAt = v.requireTypedDbl("createdAt"), updatedAt = v.requireTypedDbl("updatedAt"),
                updatedBy = v.requireTypedStr("updatedBy"), version = v.requireInt("version"), deleted = v.requireBool("deleted"),
            )
        }
    }
}

/** A connection (arrow) between two items of the same board. */
data class Connection(
    var id: String = IdGenerator.make(),
    var boardId: String,
    var fromId: String,
    var toId: String,
    var label: String? = null,
    var color: ItemColor? = null,
    var style: ConnectionStyle? = null,
    /** Null: never chosen; each app draws its default arrow. */
    var shape: ConnectionShape? = null,
    /** Bend points from the source to the target (null when there are none; unused by `straight`). */
    var points: List<ConnectionPoint>? = null,
    var createdAt: Double = LienzoClock.now(),
    var updatedAt: Double = createdAt,
    var updatedBy: String = Actor.USER,
    var version: Int = 1,
    var deleted: Boolean = false,
) : JsonEncodable {
    override fun toJson() = jsonObject(
        "id" to id, "boardId" to boardId, "fromId" to fromId, "toId" to toId, "label" to label, "color" to color,
        "style" to style, "shape" to shape, "points" to points, "createdAt" to createdAt, "updatedAt" to updatedAt, "updatedBy" to updatedBy,
        "version" to version, "deleted" to deleted,
    )

    companion object {
        fun fromJson(v: JsonValue) = Connection(
            id = v.requireTypedStr("id"), boardId = v.requireTypedStr("boardId"), fromId = v.requireTypedStr("fromId"), toId = v.requireTypedStr("toId"),
            label = v.typedStr("label"),
            color = v.typedStr("color")?.let { ItemColor.from(it) ?: throw LienzoException.invalid("bad color $it") },
            style = v.typedStr("style")?.let { ConnectionStyle.from(it) ?: throw LienzoException.invalid("bad style $it") },
            shape = v.typedStr("shape")?.let { ConnectionShape.from(it) ?: throw LienzoException.invalid("bad shape $it") },
            points = v["points"]?.takeIf { !it.isNull }?.let(ConnectionPoint::listFromJson),
            createdAt = v.requireTypedDbl("createdAt"), updatedAt = v.requireTypedDbl("updatedAt"), updatedBy = v.requireTypedStr("updatedBy"),
            version = v.requireInt("version"), deleted = v.requireBool("deleted"),
        )
    }
}

/** Stored binary asset (image). `id` is the sha256 hex of the bytes; file at `assets/<id>`. */
data class Asset(
    val id: String,
    val mime: String,
    val size: Int,
    val originalName: String?,
    val width: Int?,
    val height: Int?,
    val createdAt: Double = LienzoClock.now(),
) : JsonEncodable {
    val isImage: Boolean get() = mime.startsWith("image/")

    override fun toJson() = jsonObject(
        "id" to id, "mime" to mime, "size" to size, "originalName" to originalName, "width" to width,
        "height" to height, "createdAt" to createdAt,
    )
}

/** A batch groups the changes of one logical operation. */
data class Batch(
    val id: String,
    val actor: String,
    val intent: String?,
    val status: BatchStatus,
    val createdAt: Double,
    /** When this batch is the undo of another batch, that batch's id. */
    val undoOf: String? = null,
) : JsonEncodable {
    override fun toJson() = jsonObject(
        "id" to id, "actor" to actor, "intent" to intent, "status" to status, "createdAt" to createdAt, "undoOf" to undoOf,
    )
}

/** One row of the change log. `before`/`after` are the full entity JSON. */
data class Change(
    val seq: Int,
    val batchId: String,
    val boardId: String?,
    val entity: EntityType,
    val entityId: String,
    val op: ChangeOp,
    val actor: String,
    val before: JsonValue?,
    val after: JsonValue?,
    val at: Double,
) : JsonEncodable {
    /** Version of the entity after this change. */
    val afterVersion: Int? get() = after?.get("version")?.doubleValue?.let { clampToInt(it) }

    /** `boardId` ∪ previous `boardId` (moves) ∪ board parents (old/new). */
    val affectedBoardIds: Set<String>
        get() {
            val s = LinkedHashSet<String>()
            boardId?.let { s.add(it) }
            before?.get("boardId")?.stringValue?.let { s.add(it) }
            if (entity == EntityType.BOARD) {
                after?.get("parentId")?.stringValue?.let { s.add(it) }
                before?.get("parentId")?.stringValue?.let { s.add(it) }
            }
            return s
        }

    override fun toJson() = jsonObject(
        "seq" to seq, "batchId" to batchId, "boardId" to boardId, "entity" to entity, "entityId" to entityId,
        "op" to op, "actor" to actor, "before" to before, "after" to after, "at" to at,
    )
}

/** A row of the links index. */
data class Link(
    val sourceBoardId: String,
    val sourceItemId: String?,
    val targetBoardId: String,
    val targetItemId: String?,
    val kind: LinkKind,
) : JsonEncodable {
    override fun toJson() = jsonObject(
        "sourceBoardId" to sourceBoardId, "sourceItemId" to sourceItemId, "targetBoardId" to targetBoardId,
        "targetItemId" to targetItemId, "kind" to kind,
    )
}

/** Full read of a board. */
data class BoardSnapshot(val board: Board, val path: String, val items: List<Item>, val connections: List<Connection>) : JsonEncodable {
    override fun toJson() = jsonObject("board" to board, "path" to path, "items" to items, "connections" to connections)
}

/** (entity, id) pair. */
data class EntityRef(val entity: EntityType, val id: String) : JsonEncodable {
    override fun toJson() = jsonObject("entity" to entity, "id" to id)
}

// MARK: - Deep links

object DeepLink {
    const val SCHEME = "lienzo"

    fun board(id: String) = "lienzo://b/$id"
    fun item(boardId: String, itemId: String) = "lienzo://b/$boardId#$itemId"

    data class Parsed(val boardId: String, val itemId: String?)

    /** Parses `lienzo://b/<boardId>` or `lienzo://b/<boardId>#<itemId>`. */
    fun parse(s: String): Parsed? {
        val trimmed = s.trimSwiftWhitespaceAndNewlines()
        if (!trimmed.lowercase().startsWith("lienzo://b/")) return null
        val rest = trimmed.substring("lienzo://b/".length)
        val hash = rest.indexOf('#')
        val boardPart = if (hash >= 0) rest.substring(0, hash) else rest
        val board = boardPart.trim('/')
        if (board.isEmpty()) return null
        val item = if (hash >= 0 && hash + 1 < rest.length) rest.substring(hash + 1) else null
        return Parsed(board, item)
    }
}
