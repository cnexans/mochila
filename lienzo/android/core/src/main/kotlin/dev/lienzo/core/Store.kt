package dev.lienzo.core

import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.asSharedFlow
import java.io.File
import java.io.IOException

/**
 * Where a library lives: `<root>/lienzo.sqlite` and `<root>/assets/<sha256>`. `<root>/.staging` holds the
 * asset files of a `.lienzo` being imported ([readArchive]) until they move into `assets/`.
 */
data class LibraryLocation(val root: File) {
    val databaseFile: File get() = File(root, "lienzo.sqlite")
    val assetsDir: File get() = File(root, "assets")
    val stagingDir: File get() = File(root, ".staging")
    fun assetFile(id: String) = File(assetsDir, id)
    val path: String get() = root.path

    fun ensureExists() {
        if (!(root.isDirectory || root.mkdirs()) || !(assetsDir.isDirectory || assetsDir.mkdirs())) {
            throw LienzoException(LienzoErrorCode.IO, "cannot create library at ${root.path}")
        }
    }

    companion object {
        /** `LIENZO_HOME` when set (tests, CLI); otherwise `defaultRoot` (the app's private files dir on Android). */
        fun resolve(defaultRoot: File, environment: Map<String, String> = System.getenv()): LibraryLocation {
            val home = environment["LIENZO_HOME"]
            if (!home.isNullOrEmpty()) {
                val expanded = if (home.startsWith("~/")) System.getProperty("user.home") + home.substring(1) else home
                return LibraryLocation(File(expanded).absoluteFile.normalize())
            }
            return LibraryLocation(defaultRoot.absoluteFile.normalize())
        }
    }
}

/** In-process change signal (the Swift core also posts a distributed notification on macOS). */
object ChangeNotifier {
    private val signals = MutableSharedFlow<String>(extraBufferCapacity = 64)

    /** Library paths that changed (emitted after each committed write). */
    val changes: SharedFlow<String> = signals.asSharedFlow()

    fun post(libraryPath: String) {
        signals.tryEmit(libraryPath)
    }
}

/** Result of [LienzoStore.write]. `batch` is null when nothing was recorded (or for nested writes). */
data class WriteResult<T>(val value: T, val batch: Batch?, val changeCount: Int, val boardIds: Set<String>)

/** One entry of [LienzoStore.boardList]. */
data class BoardListEntry(val board: Board, val path: String, val depth: Int, val itemCount: Int, val childCount: Int) : JsonEncodable {
    override fun toJson() = jsonObject("board" to board, "path" to path, "depth" to depth, "itemCount" to itemCount, "childCount" to childCount)
}

/** A resolved reference. */
sealed class ResolvedRef {
    object Root : ResolvedRef()
    data class BoardRef(val board: Board) : ResolvedRef()
    data class ItemRef(val item: Item) : ResolvedRef()
    data class ConnectionRef(val connection: Connection) : ResolvedRef()

    val id: String?
        get() = when (this) {
            Root -> null
            is BoardRef -> board.id
            is ItemRef -> item.id
            is ConnectionRef -> connection.id
        }

    val boardId: String?
        get() = when (this) {
            Root -> null
            is BoardRef -> board.id
            is ItemRef -> item.boardId
            is ConnectionRef -> connection.boardId
        }
}

enum class WikiLinkProblem(override val raw: String) : RawEnum { UNRESOLVED("unresolved"), AMBIGUOUS("ambiguous") }

data class WikiLinkIssue(val text: String, val board: String, val card: String?, val problem: WikiLinkProblem, val candidates: List<Candidate>? = null) :
    JsonEncodable {
    override fun toJson() = jsonObject("text" to text, "board" to board, "card" to card, "problem" to problem, "candidates" to candidates)
}

sealed class WikiLinkResolution {
    data class Resolved(val boardId: String, val itemId: String?) : WikiLinkResolution()
    object Unresolved : WikiLinkResolution()
    data class Ambiguous(val candidates: List<Candidate>) : WikiLinkResolution()
}

/** A search result. Item hits carry an FTS snippet with matches between ⟦ and ⟧. */
data class SearchHit(
    val entity: EntityType,
    val id: String,
    val boardId: String,
    val boardPath: String,
    val kind: ItemKind?,
    val title: String,
    val snippet: String?,
    val rank: Double,
) : JsonEncodable {
    override fun toJson() = jsonObject(
        "entity" to entity, "id" to id, "boardId" to boardId, "boardPath" to boardPath, "kind" to kind, "title" to title,
        "snippet" to snippet, "rank" to rank,
    )

    companion object {
        const val MATCH_START = "⟦"
        const val MATCH_END = "⟧"
    }
}

internal const val BOARD_COLUMNS = "id, title, parent_id, permission, created_at, updated_at, updated_by, version, deleted, folder_id"
internal const val FOLDER_COLUMNS = "id, title, parent_id, created_at, updated_at, updated_by, version, deleted"
internal const val ITEM_COLUMNS =
    "id, board_id, kind, x, y, w, h, z, color, parent_item_id, sort_index, content, created_at, updated_at, updated_by, version, deleted"
internal const val CONNECTION_COLUMNS =
    "id, board_id, from_id, to_id, label, color, style, shape, points, created_at, updated_at, updated_by, version, deleted"

internal fun boardFromRow(r: SqlRow) = Board(
    id = r.string("id") ?: "", title = r.string("title") ?: "", parentId = r.string("parent_id"),
    permission = BoardPermission.from(r.string("permission")) ?: BoardPermission.FREE, folderId = r.string("folder_id"),
    createdAt = r.date("created_at"), updatedAt = r.date("updated_at"), updatedBy = r.string("updated_by") ?: "",
    version = r.int("version") ?: 1, deleted = r.bool("deleted"),
)

internal fun folderFromRow(r: SqlRow) = Folder(
    id = r.string("id") ?: "", title = r.string("title") ?: "", parentId = r.string("parent_id"),
    createdAt = r.date("created_at"), updatedAt = r.date("updated_at"), updatedBy = r.string("updated_by") ?: "",
    version = r.int("version") ?: 1, deleted = r.bool("deleted"),
)

internal fun itemFromRow(r: SqlRow): Item {
    val content = runCatching { ItemContent.fromJson(Json.parse(r.string("content") ?: "{}")) }.getOrElse { ItemContent() }
    val kind = ItemKind.from(r.string("kind")) ?: ItemKind.NOTE
    return Item(
        id = r.string("id") ?: "", boardId = r.string("board_id") ?: "", kind = kind,
        x = r.double("x") ?: 0.0, y = r.double("y") ?: 0.0, w = r.double("w") ?: kind.defaultWidth, h = r.double("h"),
        z = r.int("z") ?: 0, color = ItemColor.from(r.string("color")), parentItemId = r.string("parent_item_id"),
        sortIndex = r.double("sort_index") ?: 0.0, content = content, createdAt = r.date("created_at"),
        updatedAt = r.date("updated_at"), updatedBy = r.string("updated_by") ?: "", version = r.int("version") ?: 1,
        deleted = r.bool("deleted"),
    )
}

internal fun connectionFromRow(r: SqlRow) = Connection(
    id = r.string("id") ?: "", boardId = r.string("board_id") ?: "", fromId = r.string("from_id") ?: "",
    toId = r.string("to_id") ?: "", label = r.string("label"), color = ItemColor.from(r.string("color")),
    style = ConnectionStyle.from(r.string("style")), shape = ConnectionShape.from(r.string("shape")),
    points = r.string("points")?.let { runCatching { ConnectionPoint.listFromJson(Json.parse(it)) }.getOrNull() }, createdAt = r.date("created_at"), updatedAt = r.date("updated_at"),
    updatedBy = r.string("updated_by") ?: "", version = r.int("version") ?: 1, deleted = r.bool("deleted"),
)

internal fun assetFromRow(r: SqlRow) = Asset(
    id = r.string("id") ?: "", mime = r.string("mime") ?: "application/octet-stream", size = r.int("size") ?: 0,
    originalName = r.string("original_name"), width = r.int("width"), height = r.int("height"), createdAt = r.date("created_at"),
)

internal fun batchFromRow(r: SqlRow) = Batch(
    id = r.string("id") ?: "", actor = r.string("actor") ?: "", intent = r.string("intent"),
    status = BatchStatus.from(r.string("status")) ?: BatchStatus.APPLIED, createdAt = r.date("created_at"), undoOf = r.string("undo_of"),
)

internal fun changeFromRow(r: SqlRow): Change {
    fun json(key: String): JsonValue? = r.string(key)?.let { runCatching { Json.parse(it) }.getOrNull() }
    return Change(
        seq = r.int("seq") ?: 0, batchId = r.string("batch_id") ?: "", boardId = r.string("board_id"),
        entity = EntityType.from(r.string("entity")) ?: EntityType.ITEM, entityId = r.string("entity_id") ?: "",
        op = ChangeOp.from(r.string("op")) ?: ChangeOp.UPDATE, actor = r.string("actor") ?: "", before = json("before"),
        after = json("after"), at = r.date("at"),
    )
}

internal fun linkFromRow(r: SqlRow) = Link(
    sourceBoardId = r.string("source_board_id") ?: "", sourceItemId = r.string("source_item_id"),
    targetBoardId = r.string("target_board_id") ?: "", targetItemId = r.string("target_item_id"),
    kind = LinkKind.from(r.string("kind")) ?: LinkKind.REF,
)

/**
 * The library store (port of `LienzoStore`): owns the SQLite database, serializes writes through [write]
 * (one batch per call) and offers consistent reads through [read].
 */
class LienzoStore(val location: LibraryLocation) : AutoCloseable {
    internal val db: SqliteDatabase
    private var activeWriter: Writer? = null

    /** Post a [ChangeNotifier] signal after each committed write. */
    var postsNotifications = true

    init {
        location.ensureExists()
        db = SqliteDatabase(location.databaseFile.path)
        Schema.migrate(db)
    }

    constructor(home: File) : this(LibraryLocation(home))

    override fun close() = db.close()

    // MARK: - Writes

    /**
     * Runs `body` in one write transaction recorded as one batch by `actor`. Nested calls join the outer
     * write. Any error rolls everything back and is rethrown as a [LienzoException].
     */
    /**
     * Runs `body` in one transaction and records its changes as one batch. With `continuing`, the changes join that
     * batch instead (one undo step for e.g. a link card and its preview, filled in later): it must be `applied` or
     * `pending` and not an undo, else `conflict` and nothing is written; an unknown id starts a batch with that id.
     */
    fun <T> write(actor: String, intent: String? = null, body: (Writer) -> T): WriteResult<T> = write(actor, intent, null, body)

    /** [write] whose changes join batch `continuing` (see above). */
    fun <T> write(actor: String, intent: String?, continuing: String?, body: (Writer) -> T): WriteResult<T> =
        write(actor, intent, continuing, false, body)

    /**
     * [write] that may also continue an applied undo batch (a redo: the link preview of a card brought back by undoing
     * its undo lands in that batch, [fillLinkPreview]).
     */
    internal fun <T> write(actor: String, intent: String?, continuing: String?, allowingUndoBatch: Boolean, body: (Writer) -> T): WriteResult<T> = db.lock.withLockKt {
        activeWriter?.let { outer -> return@withLockKt WriteResult(body(outer), null, 0, emptySet()) }
        val writer = Writer(this, actor, intent, continuing)
        activeWriter = writer
        val value: T
        try {
            value = db.writeTransaction {
                if (continuing != null) {
                    batch(continuing)?.let { existing ->
                        if ((existing.status != BatchStatus.APPLIED && existing.status != BatchStatus.PENDING) || (existing.undoOf != null && !allowingUndoBatch)) {
                            throw LienzoException(
                                LienzoErrorCode.CONFLICT, "batch $continuing is ${existing.status.raw}; nothing added to it",
                                hint = "the user undid it while the change was being prepared",
                            )
                        }
                        writer.continuedBatch = existing
                    }
                }
                val v = body(writer)
                writer.finish()
                v
            }
        } catch (t: Throwable) {
            throw LienzoException.wrap(t)
        } finally {
            activeWriter = null
        }
        val result = WriteResult(value, writer.storedBatch, writer.changeCount, writer.touchedBoards.toSet())
        if (writer.didModify && postsNotifications) ChangeNotifier.post(location.path)
        result
    }

    val currentWriter: Writer? get() = db.lock.withLockKt { activeWriter }

    /** Consistent read snapshot. */
    fun <T> read(body: () -> T): T = try {
        db.readTransaction(body)
    } catch (t: Throwable) {
        throw LienzoException.wrap(t)
    }

    // MARK: - Maintenance

    fun integrityCheck(): String = db.integrityCheck()
    fun dataVersion(): Int = db.dataVersion()
    fun latestSeq(): Int = db.scalarInt("SELECT COALESCE(MAX(seq), 0) FROM changes")

    /** Rebuilds the links index and FTS tables from the entities. */
    fun rebuildIndexes() {
        write(Actor.USER, "rebuild indexes") { w ->
            db.run("DELETE FROM links")
            db.run("DELETE FROM items_fts")
            db.run("DELETE FROM boards_fts")
            for (b in boards()) w.reindex(b)
            for (i in allItems()) w.reindex(i, previousTitle = null)
            for (row in db.query("SELECT DISTINCT from_id FROM connections WHERE deleted = 0")) {
                row.string("from_id")?.let { w.reindexConnections(it) }
            }
        }
    }

    // MARK: - Boards

    fun board(id: String, includeDeleted: Boolean = false): Board? =
        db.queryOne("SELECT $BOARD_COLUMNS FROM boards WHERE id = ?" + (if (includeDeleted) "" else " AND deleted = 0"), id)?.let(::boardFromRow)

    fun requireBoard(id: String): Board = board(id) ?: throw LienzoException.notFound("board", id)

    fun boards(includeDeleted: Boolean = false): List<Board> =
        db.query("SELECT $BOARD_COLUMNS FROM boards" + (if (includeDeleted) "" else " WHERE deleted = 0") + " ORDER BY title COLLATE NOCASE, created_at")
            .map(::boardFromRow)

    fun rootBoards(): List<Board> =
        db.query("SELECT $BOARD_COLUMNS FROM boards WHERE deleted = 0 AND parent_id IS NULL ORDER BY title COLLATE NOCASE, created_at").map(::boardFromRow)

    fun children(boardId: String): List<Board> =
        db.query("SELECT $BOARD_COLUMNS FROM boards WHERE deleted = 0 AND parent_id = ? ORDER BY title COLLATE NOCASE, created_at", boardId)
            .map(::boardFromRow)

    /** Ancestors root-first (deleted ones included; cycles cut). */
    fun ancestors(boardId: String): List<Board> {
        val chain = ArrayList<Board>()
        val seen = hashSetOf(boardId)
        var current = board(boardId, includeDeleted = true)?.parentId
        while (current != null && current !in seen) {
            val b = board(current, includeDeleted = true) ?: break
            chain.add(0, b)
            seen.add(current)
            current = b.parentId
        }
        return chain
    }

    fun descendantIds(boardId: String): List<String> {
        val result = ArrayList<String>()
        val queue = ArrayDeque(listOf(boardId))
        val seen = hashSetOf(boardId)
        while (queue.isNotEmpty()) {
            val id = queue.removeFirst()
            for (row in db.query("SELECT id FROM boards WHERE parent_id = ? AND deleted = 0", id)) {
                val c = row.string("id") ?: continue
                if (c in seen) continue
                seen.add(c); result.add(c); queue.add(c)
            }
        }
        return result
    }

    /** `/Root/Child` path of a board ("/" when unknown). */
    fun path(boardId: String): String {
        val b = board(boardId, includeDeleted = true) ?: return "/"
        return "/" + (ancestors(boardId).map { it.title } + b.title).joinToString("/")
    }

    fun itemCount(boardId: String): Int = db.scalarInt("SELECT COUNT(*) FROM items WHERE board_id = ? AND deleted = 0", boardId)

    /** All live boards depth-first (children by title); boards with a missing parent show as roots. */
    fun boardList(): List<BoardListEntry> {
        val all = boards()
        val counts = HashMap<String, Int>()
        for (row in db.query("SELECT board_id, COUNT(*) AS n FROM items WHERE deleted = 0 GROUP BY board_id")) {
            row.string("board_id")?.let { counts[it] = row.int("n") ?: 0 }
        }
        val ids = all.mapTo(HashSet()) { it.id }
        val byParent = HashMap<String?, MutableList<Board>>()
        for (b in all) byParent.getOrPut(b.parentId?.takeIf { it in ids }) { ArrayList() }.add(b)
        val result = ArrayList<BoardListEntry>()
        val visited = HashSet<String>()
        fun visit(parent: String?, depth: Int, prefix: String) {
            for (b in byParent[parent] ?: emptyList<Board>()) {
                if (b.id in visited) continue
                visited.add(b.id)
                val path = prefix + "/" + b.title
                result.add(BoardListEntry(b, path, depth, counts[b.id] ?: 0, byParent[b.id]?.size ?: 0))
                visit(b.id, depth + 1, path)
            }
        }
        visit(null, 0, "")
        return result
    }

    // MARK: - Items

    fun item(id: String, includeDeleted: Boolean = false): Item? =
        db.queryOne("SELECT $ITEM_COLUMNS FROM items WHERE id = ?" + (if (includeDeleted) "" else " AND deleted = 0"), id)?.let(::itemFromRow)

    fun requireItem(id: String): Item = item(id) ?: throw LienzoException.notFound("item", id)

    /** Live cards of a board in paint order (z, creation). */
    fun items(boardId: String): List<Item> =
        db.query("SELECT $ITEM_COLUMNS FROM items WHERE board_id = ? AND deleted = 0 ORDER BY z, created_at, id", boardId).map(::itemFromRow)

    fun previewItems(boardId: String, limit: Int): List<Item> =
        db.query(
            "SELECT $ITEM_COLUMNS FROM items WHERE board_id = ? AND deleted = 0 AND parent_item_id IS NULL\nORDER BY y, x, id LIMIT ?",
            boardId, maxOf(0, limit),
        ).map(::itemFromRow)

    fun columnChildren(columnId: String): List<Item> =
        db.query("SELECT $ITEM_COLUMNS FROM items WHERE parent_item_id = ? AND deleted = 0 ORDER BY sort_index, created_at, id", columnId)
            .map(::itemFromRow)

    internal fun allItems(): List<Item> = db.query("SELECT $ITEM_COLUMNS FROM items WHERE deleted = 0").map(::itemFromRow)

    // MARK: - Connections

    fun connection(id: String, includeDeleted: Boolean = false): Connection? =
        db.queryOne("SELECT $CONNECTION_COLUMNS FROM connections WHERE id = ?" + (if (includeDeleted) "" else " AND deleted = 0"), id)
            ?.let(::connectionFromRow)

    fun connections(boardId: String): List<Connection> =
        db.query("SELECT $CONNECTION_COLUMNS FROM connections WHERE board_id = ? AND deleted = 0 ORDER BY created_at, id", boardId)
            .map(::connectionFromRow)

    fun connectionsOf(itemId: String): List<Connection> =
        db.query(
            "SELECT $CONNECTION_COLUMNS FROM connections WHERE (from_id = ? OR to_id = ?) AND deleted = 0 ORDER BY created_at, id",
            itemId, itemId,
        ).map(::connectionFromRow)

    fun snapshot(boardId: String): BoardSnapshot = read {
        val b = requireBoard(boardId)
        BoardSnapshot(b, path(boardId), items(boardId), connections(boardId))
    }

    // MARK: - Titles

    /** Title shown for a card (board/ref cards show their target's title). Fallbacks are Spanish (user-visible). */
    fun displayTitle(item: Item): String = when (item.kind) {
        ItemKind.BOARD -> {
            val b = item.content.linkedBoardId?.let { board(it, includeDeleted = true) }
            b?.title ?: item.content.title ?: "Tablero"
        }
        ItemKind.REF -> {
            val b = item.content.linkedBoardId?.let { board(it, includeDeleted = true) }
            if (b == null) item.content.title ?: "Referencia"
            else {
                val t = item.content.linkedItemId?.let { this.item(it, includeDeleted = true) }
                if (t != null && t.id != item.id) "${b.title} › ${displayTitle(t)}" else b.title
            }
        }
        ItemKind.IMAGE -> item.content.title?.takeIf { it.isNotEmpty() }
            ?: item.content.assetId?.let { asset(it)?.originalName } ?: "Imagen"
        ItemKind.NOTE -> item.intrinsicTitle ?: "Nota sin título"
        ItemKind.LINK, ItemKind.VIDEO -> item.intrinsicTitle ?: (if (item.kind == ItemKind.VIDEO) "Video" else "Enlace")
        ItemKind.COLUMN -> item.intrinsicTitle ?: "Columna"
    }

    /** True for a `ref` card whose target board (or target card) was deleted or no longer exists. */
    fun refTargetDeleted(item: Item): Boolean {
        if (item.kind != ItemKind.REF) return false
        val boardId = item.content.linkedBoardId ?: return false
        if (board(boardId) == null) return true
        val tid = item.content.linkedItemId
        return tid != null && item(tid) == null
    }

    internal fun targetTitle(boardId: String, itemId: String?): String {
        itemId?.let { id -> item(id, includeDeleted = true)?.let { return displayTitle(it) } }
        return board(boardId, includeDeleted = true)?.title ?: boardId
    }

    // MARK: - Links index

    fun outgoingLinksFromBoard(boardId: String): List<Link> = db.query("SELECT * FROM links WHERE source_board_id = ?", boardId).map(::linkFromRow)

    fun incomingLinksToBoard(boardId: String, includeItems: Boolean = false): List<Link> =
        db.query("SELECT * FROM links WHERE target_board_id = ?" + (if (includeItems) "" else " AND target_item_id IS NULL"), boardId).map(::linkFromRow)

    fun incomingLinksToItem(itemId: String): List<Link> = db.query("SELECT * FROM links WHERE target_item_id = ?", itemId).map(::linkFromRow)

    fun outgoingLinksFromItem(itemId: String): List<Link> = db.query("SELECT * FROM links WHERE source_item_id = ?", itemId).map(::linkFromRow)

    // MARK: - Resolver

    /**
     * Resolves a reference: `/`, deep link, board path (`/A/B`, `/A/B#Card`), exact id, unique id prefix,
     * board title, `<board>#<card>`, or (with `contextBoardId`) a card title on that board.
     */
    fun resolve(ref: String, contextBoardId: String? = null): ResolvedRef {
        val s = ref.trimSwiftWhitespaceAndNewlines()
        if (s.isEmpty()) throw LienzoException.invalid("empty reference")
        if (s == "/") return ResolvedRef.Root
        DeepLink.parse(s)?.let { link ->
            val b = board(link.boardId) ?: throw LienzoException.notFound("board", link.boardId)
            val itemId = link.itemId ?: return ResolvedRef.BoardRef(b)
            val i = item(itemId)
            if (i == null || i.boardId != b.id) throw LienzoException.notFound("card", "$itemId in board '${b.title}'")
            return ResolvedRef.ItemRef(i)
        }
        if (s.startsWith("/")) {
            resolvePathOrNull(s)?.let { return it }
            // `/A/B#Card` with `#` splits, rightmost first.
            for (idx in s.indices.reversed()) {
                if (s[idx] != '#') continue
                val left = s.substring(0, idx)
                val right = s.substring(idx + 1)
                if (right.isEmpty()) continue
                val b = (resolvePathOrNull(left) as? ResolvedRef.BoardRef)?.board ?: continue
                return ResolvedRef.ItemRef(findCard(right, b.id))
            }
            throw LienzoException.notFound("board path", s, hint = "use `lienzo tree` to see board paths")
        }
        exactId(s)?.let { return it }
        if (IdGenerator.isPrefix(s)) {
            val matches = prefixMatches(s)
            if (matches.size == 1) return matches[0]
            if (matches.size > 1) {
                throw LienzoException(
                    LienzoErrorCode.AMBIGUOUS, "id prefix '$s' matches ${matches.size} entities",
                    hint = "use more characters of the id", candidates = matches.map(::candidate),
                )
            }
        }
        val titled = boardsTitled(s)
        if (titled.size == 1) return ResolvedRef.BoardRef(titled[0])
        if (titled.size > 1) {
            throw LienzoException(
                LienzoErrorCode.AMBIGUOUS, "board title '$s' matches ${titled.size} boards",
                hint = "use the board path or id", candidates = titled.map { candidate(ResolvedRef.BoardRef(it)) },
            )
        }
        if (s.contains('#')) {
            var firstError: LienzoException? = null
            for (idx in s.indices) {
                if (s[idx] != '#') continue
                val left = s.substring(0, idx)
                val right = s.substring(idx + 1)
                if (left.isEmpty() || right.isEmpty()) continue
                try {
                    val b = (resolve(left) as? ResolvedRef.BoardRef)?.board ?: continue
                    return ResolvedRef.ItemRef(findCard(right, b.id))
                } catch (e: LienzoException) {
                    if (firstError == null || e.code == LienzoErrorCode.AMBIGUOUS) firstError = e
                }
            }
            firstError?.let { throw it }
        }
        if (contextBoardId != null) {
            try {
                return ResolvedRef.ItemRef(findCard(s, contextBoardId))
            } catch (e: LienzoException) {
                if (e.code == LienzoErrorCode.AMBIGUOUS) throw e
            }
        }
        throw LienzoException.notFound(
            "reference", s, hint = "use a board path (/A/B), an id or id prefix, a board title, or <board>#<card title>",
        )
    }

    fun resolveBoard(ref: String): Board = when (val r = resolve(ref)) {
        is ResolvedRef.BoardRef -> r.board
        ResolvedRef.Root -> throw LienzoException.invalid("'/' is not a board", hint = "use a board path such as /Title")
        is ResolvedRef.ItemRef -> {
            val i = r.item
            if (i.kind != ItemKind.BOARD && i.kind != ItemKind.REF) throw LienzoException.invalid("'$ref' is not a board")
            // A board/ref card stands for its target board.
            i.content.linkedBoardId?.let { board(it) } ?: throw LienzoException.notFound("board", ref)
        }
        else -> throw LienzoException.invalid("'$ref' is not a board")
    }

    /** null for nil/empty/"/" (root). */
    fun resolveParent(ref: String?): Board? {
        if (ref == null) return null
        val t = ref.trimSwiftWhitespace()
        if (t.isEmpty() || t == "/") return null
        return resolveBoard(ref)
    }

    fun resolveItem(ref: String, contextBoardId: String? = null): Item = when (val r = resolve(ref, contextBoardId)) {
        is ResolvedRef.ItemRef -> r.item
        is ResolvedRef.BoardRef -> {
            contextBoardId?.let { ctx -> findCardQuietly(ref, ctx)?.let { return it } }
            throw LienzoException.invalid("'$ref' is a board (${r.board.id}), not a card", hint = "use <board>#<card title> or a card id")
        }
        is ResolvedRef.ConnectionRef -> throw LienzoException.invalid("'$ref' is a connection, not a card")
        ResolvedRef.Root -> throw LienzoException.invalid("'/' is not a card")
    }

    fun resolveConnection(ref: String): Connection =
        (resolve(ref) as? ResolvedRef.ConnectionRef)?.connection ?: throw LienzoException.invalid("'$ref' is not a connection")

    fun resolveBatch(ref: String): Batch {
        val s = ref.trimSwiftWhitespace()
        batch(s)?.let { return it }
        if (!IdGenerator.isPrefix(s)) throw LienzoException.notFound("batch", s)
        val rows = db.query("SELECT * FROM batches WHERE id LIKE ? LIMIT 20", "$s%").map(::batchFromRow)
        if (rows.size == 1) return rows[0]
        if (rows.isEmpty()) throw LienzoException.notFound("batch", s)
        throw LienzoException(
            LienzoErrorCode.AMBIGUOUS, "batch prefix '$s' matches ${rows.size} batches",
            candidates = rows.map { Candidate(it.id, "batch", it.intent ?: "", null) },
        )
    }

    /** A card on a board by id, unique id prefix, or display title (case-insensitive). */
    fun findCard(ref: String, boardId: String): Item {
        val s = ref.trimSwiftWhitespace()
        val items = items(boardId)
        items.firstOrNull { it.id == s }?.let { return it }
        if (IdGenerator.isPrefix(s)) {
            val m = items.filter { it.id.startsWith(s) }
            if (m.size == 1) return m[0]
        }
        val key = titleKey(s)
        val matches = items.filter { titleKey(displayTitle(it)) == key }
        if (matches.size == 1) return matches[0]
        val boardTitle = board(boardId)?.title ?: boardId
        if (matches.size > 1) {
            throw LienzoException(
                LienzoErrorCode.AMBIGUOUS, "card title '$s' matches ${matches.size} cards in '$boardTitle'",
                hint = "use the card id", candidates = matches.map { candidate(ResolvedRef.ItemRef(it)) },
            )
        }
        throw LienzoException.notFound("card", "'$s' in board '$boardTitle'", hint = "use `lienzo ls <board>` to list cards")
    }

    internal fun findCardQuietly(ref: String, boardId: String): Item? = try {
        findCard(ref, boardId)
    } catch (e: LienzoException) {
        if (e.code == LienzoErrorCode.NOT_FOUND || e.code == LienzoErrorCode.AMBIGUOUS) null else throw e
    }

    private fun resolvePathOrNull(path: String): ResolvedRef? {
        val comps = path.split('/').filter { it.isNotEmpty() }.map { titleKey(it.trimSwiftWhitespace()) }
        if (comps.isEmpty()) return ResolvedRef.Root
        val all = boards()
        val ids = all.mapTo(HashSet()) { it.id }
        val byParent = HashMap<String?, MutableList<Board>>()
        for (b in all) byParent.getOrPut(b.parentId?.takeIf { it in ids }) { ArrayList() }.add(b)
        var current = (byParent[null] ?: emptyList<Board>()).filter { titleKey(it.title) == comps[0] }
        for (c in comps.drop(1)) current = current.flatMap { byParent[it.id] ?: emptyList<Board>() }.filter { titleKey(it.title) == c }
        if (current.size == 1) return ResolvedRef.BoardRef(current[0])
        if (current.size > 1) {
            throw LienzoException(
                LienzoErrorCode.AMBIGUOUS, "path '$path' matches ${current.size} boards", hint = "use the board id",
                candidates = current.map { candidate(ResolvedRef.BoardRef(it)) },
            )
        }
        return null
    }

    private fun exactId(s: String): ResolvedRef? {
        board(s)?.let { return ResolvedRef.BoardRef(it) }
        item(s)?.let { return ResolvedRef.ItemRef(it) }
        connection(s)?.let { return ResolvedRef.ConnectionRef(it) }
        return null
    }

    private fun prefixMatches(p: String): List<ResolvedRef> {
        val like = "$p%"
        val r = ArrayList<ResolvedRef>()
        db.query("SELECT $BOARD_COLUMNS FROM boards WHERE deleted = 0 AND id LIKE ? LIMIT 20", like).mapTo(r) { ResolvedRef.BoardRef(boardFromRow(it)) }
        db.query("SELECT $ITEM_COLUMNS FROM items WHERE deleted = 0 AND id LIKE ? LIMIT 20", like).mapTo(r) { ResolvedRef.ItemRef(itemFromRow(it)) }
        db.query("SELECT $CONNECTION_COLUMNS FROM connections WHERE deleted = 0 AND id LIKE ? LIMIT 20", like)
            .mapTo(r) { ResolvedRef.ConnectionRef(connectionFromRow(it)) }
        return r
    }

    private fun boardsTitled(title: String): List<Board> {
        val key = titleKey(title)
        return boards().filter { titleKey(it.title) == key }
    }

    internal fun candidate(r: ResolvedRef): Candidate = when (r) {
        ResolvedRef.Root -> Candidate("/", "root", "/", "/")
        is ResolvedRef.BoardRef -> Candidate(r.board.id, "board", r.board.title, path(r.board.id))
        is ResolvedRef.ItemRef -> Candidate(r.item.id, "item", displayTitle(r.item), path(r.item.boardId))
        is ResolvedRef.ConnectionRef -> Candidate(r.connection.id, "connection", r.connection.label ?: "connection", path(r.connection.boardId))
    }

    // MARK: - Wiki links

    /** Board a `[[ref]]` points to; ambiguous titles prefer the board nearest to `fromBoardId`. */
    fun resolveWikiBoard(ref: String, fromBoardId: String?, preferredBoardIds: Set<String> = emptySet()): Pair<Board?, List<Candidate>?> {
        try {
            return when (val r = resolve(ref)) {
                is ResolvedRef.BoardRef -> Pair(r.board, null)
                else -> Pair(null, null)
            }
        } catch (e: LienzoException) {
            when (e.code) {
                LienzoErrorCode.NOT_FOUND, LienzoErrorCode.INVALID -> return Pair(null, null)
                LienzoErrorCode.AMBIGUOUS -> {
                    val candidates = e.candidates ?: emptyList()
                    val boards = candidates.filter { it.entity == "board" }.mapNotNull { board(it.id) }
                    nearestBoard(boards, fromBoardId, preferredBoardIds)?.let { return Pair(it, null) }
                    return Pair(null, candidates)
                }
                else -> throw e
            }
        }
    }

    fun resolveWikiLink(boardRef: String, card: String?, fromBoardId: String?, preferredBoardIds: Set<String> = emptySet()): WikiLinkResolution {
        val (board, candidates) = resolveWikiBoard(boardRef, fromBoardId, preferredBoardIds)
        if (board == null) return candidates?.let { WikiLinkResolution.Ambiguous(it) } ?: WikiLinkResolution.Unresolved
        if (card == null) return WikiLinkResolution.Resolved(board.id, null)
        return try {
            WikiLinkResolution.Resolved(board.id, findCard(card, board.id).id)
        } catch (e: LienzoException) {
            when (e.code) {
                LienzoErrorCode.NOT_FOUND -> WikiLinkResolution.Unresolved
                LienzoErrorCode.AMBIGUOUS -> WikiLinkResolution.Ambiguous(e.candidates ?: emptyList())
                else -> throw e
            }
        }
    }

    /** Resolves `Board#Card` text as typed in a wiki link. */
    fun resolveWikiTarget(target: String, fromBoardId: String?): WikiLinkResolution {
        var boardPart = target
        var cardPart: String? = null
        val hash = target.indexOf('#')
        if (hash >= 0) {
            boardPart = target.substring(0, hash)
            cardPart = target.substring(hash + 1).trimSwiftWhitespace().ifEmpty { null }
        }
        boardPart = boardPart.trimSwiftWhitespace()
        if (boardPart.isEmpty()) return WikiLinkResolution.Unresolved
        return resolveWikiLink(boardPart, cardPart, fromBoardId)
    }

    fun wikiLinkIssues(note: Item): List<WikiLinkIssue> {
        val text = note.content.text
        if (note.kind != ItemKind.NOTE || text == null || !text.contains("[[")) return emptyList()
        val preferred = currentWikiTargetBoards(note.id)
        val issues = ArrayList<WikiLinkIssue>()
        for (w in MarkdownText.wikiLinks(text)) {
            val raw = text.substring(w.start, w.end)
            when (val r = resolveWikiLink(w.board, w.card, note.boardId, preferred)) {
                is WikiLinkResolution.Resolved -> continue
                WikiLinkResolution.Unresolved -> issues.add(WikiLinkIssue(raw, w.board, w.card, WikiLinkProblem.UNRESOLVED))
                is WikiLinkResolution.Ambiguous -> issues.add(WikiLinkIssue(raw, w.board, w.card, WikiLinkProblem.AMBIGUOUS, r.candidates))
            }
        }
        return issues
    }

    fun wikiLinkIssuesInBoard(boardId: String): Map<String, List<WikiLinkIssue>> = read {
        val result = LinkedHashMap<String, List<WikiLinkIssue>>()
        for (item in items(boardId)) {
            if (item.kind != ItemKind.NOTE) continue
            val issues = wikiLinkIssues(item)
            if (issues.isNotEmpty()) result[item.id] = issues
        }
        result
    }

    internal fun currentWikiTargetBoards(noteId: String): Set<String> =
        db.query("SELECT target_board_id FROM links WHERE kind = 'wiki' AND source_item_id = ?", noteId)
            .mapNotNullTo(LinkedHashSet()) { it.string("target_board_id") }

    private fun nearestBoard(boards: List<Board>, fromBoardId: String?, preferred: Set<String>): Board? {
        if (boards.isEmpty()) return null
        val ranked = ArrayList<Pair<Board, Int>>()
        val from = fromBoardId?.let { board(it) }
        if (from != null) {
            val ancestors = ancestors(from.id).reversed().map { it.id } // parent first
            val liveIds = boards().mapTo(HashSet()) { it.id }
            fun effectiveParent(b: Board) = b.parentId?.takeIf { it in liveIds }
            for (b in boards) {
                val k = ancestors.indexOf(b.id)
                val rank = when {
                    b.id == from.id -> 0
                    effectiveParent(b) == from.id -> 1
                    effectiveParent(b) == effectiveParent(from) -> 2
                    k >= 0 -> 3 + k
                    else -> null
                }
                if (rank != null) ranked.add(Pair(b, rank))
            }
        }
        val best = ranked.minOfOrNull { it.second }
        if (best != null) {
            val tied = ranked.filter { it.second == best }.map { it.first }
            if (tied.size == 1) return tied[0]
            val preferredTied = tied.filter { it.id in preferred }
            return if (preferredTied.size == 1) preferredTied[0] else null
        }
        val preferredAny = boards.filter { it.id in preferred }
        return if (preferredAny.size == 1) preferredAny[0] else null
    }

    // MARK: - Assets

    fun asset(id: String): Asset? = db.queryOne("SELECT * FROM assets WHERE id = ?", id)?.let(::assetFromRow)

    fun assets(): List<Asset> = db.query("SELECT * FROM assets ORDER BY created_at").map(::assetFromRow)

    fun assetFile(id: String): File = location.assetFile(id)

    fun assetData(id: String): ByteArray = try {
        assetFile(id).readBytes()
    } catch (e: IOException) {
        throw LienzoException(LienzoErrorCode.IO, "cannot read asset $id: ${e.message}")
    }

    /** Stores bytes content-addressed (sha256); importing the same bytes again returns the existing asset. */
    fun importAsset(data: ByteArray, originalName: String? = null, mime: String? = null, requireImage: Boolean = false): Asset {
        if (data.isEmpty()) throw LienzoException.invalid("empty file")
        val id = AssetInspector.sha256(data)
        if (requireImage && !AssetInspector.mimeType(data).startsWith("image/")) {
            // The bytes decide (not the name or a declared mime), and BEFORE anything is stored: a failed
            // image insert leaves no orphan asset (assets are never collected).
            val claimed = mime ?: AssetInspector.mimeType(data, originalName)
            val detail = if (claimed.startsWith("image/")) "its content is not image data" else claimed
            throw LienzoException(LienzoErrorCode.INVALID, "${originalName ?: "the content"} is not an image ($detail)",
                hint = "supported: png, jpeg, gif, webp, heic, avif, tiff, bmp, svg")
        }
        if (requireImage) {
            // An image bomb (a few KB declaring billions of pixels) is refused before it is stored.
            AssetInspector.imageSize(data)?.let { (w, h) ->
                if (!AssetInspector.fitsImageBudget(w, h)) {
                    throw LienzoException(LienzoErrorCode.INVALID,
                        "${originalName ?: "the image"} is too large: ${w}×$h pixels (at most ${AssetInspector.MAX_IMAGE_PIXELS / 1_000_000} megapixels)",
                        hint = "scale the image down before adding it")
                }
            }
        }
        val file = assetFile(id)
        if (!file.exists()) {
            try {
                location.assetsDir.mkdirs()
                val tmp = File(location.assetsDir, ".$id.tmp")
                tmp.writeBytes(data)
                if (!tmp.renameTo(file)) {
                    tmp.delete()
                    if (!file.exists()) throw IOException("rename failed")
                }
            } catch (e: IOException) {
                throw LienzoException(LienzoErrorCode.IO, "cannot write asset: ${e.message}")
            }
        }
        asset(id)?.let { return it }
        val detected = mime ?: AssetInspector.mimeType(data, originalName)
        val size = if (detected.startsWith("image/")) AssetInspector.imageSize(data) else null
        val asset = Asset(id, detected, data.size, originalName, size?.first, size?.second)
        db.writeTransaction {
            db.run(
                "INSERT OR IGNORE INTO assets (id, mime, size, original_name, width, height, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
                asset.id, asset.mime, asset.size, asset.originalName, asset.width, asset.height, asset.createdAt,
            )
        }
        return asset(id) ?: asset
    }

    fun importAsset(file: File, requireImage: Boolean = false): Asset {
        val data = try {
            file.readBytes()
        } catch (e: IOException) {
            throw LienzoException(LienzoErrorCode.IO, "cannot read ${file.path}: ${e.message}")
        }
        return importAsset(data, originalName = file.name, requireImage = requireImage)
    }

    /**
     * Stores an asset decoded to a file by [LienzoArchiveReader] (same result as `importAsset(bytes, …)` with
     * those bytes), without loading it: the file moves into the store. Mime and image size are read from its
     * first [STAGED_HEADER_LIMIT] bytes (the whole file for ordinary photos).
     */
    fun importAsset(staged: StagedAssetData, originalName: String? = null, mime: String? = null): Asset {
        if (staged.size <= 0L) throw LienzoException.invalid("empty file")
        if (staged.size > Int.MAX_VALUE) throw LienzoException.invalid("${originalName ?: "asset"} is too large")
        val id = staged.sha256
        val file = assetFile(id)
        try {
            if (file.exists()) {
                staged.file.delete()
            } else {
                location.assetsDir.mkdirs()
                if (!staged.file.renameTo(file)) {
                    // Another file system (the staging dir was elsewhere): copy, then publish atomically.
                    val tmp = File(location.assetsDir, ".$id.tmp")
                    staged.file.inputStream().use { input -> tmp.outputStream().use { input.copyTo(it) } }
                    if (!tmp.renameTo(file)) {
                        tmp.delete()
                        if (!file.exists()) throw IOException("rename failed")
                    }
                    staged.file.delete()
                }
            }
        } catch (e: IOException) {
            throw LienzoException(LienzoErrorCode.IO, "cannot write asset: ${e.message}")
        }
        asset(id)?.let { return it }
        val head = try {
            file.inputStream().use { input -> input.readNBytes(minOf(staged.size, STAGED_HEADER_LIMIT.toLong()).toInt()) }
        } catch (e: IOException) {
            throw LienzoException(LienzoErrorCode.IO, "cannot read asset $id: ${e.message}")
        }
        val detected = mime ?: AssetInspector.mimeType(head, originalName)
        val size = if (detected.startsWith("image/")) AssetInspector.imageSize(head) else null
        val asset = Asset(id, detected, staged.size.toInt(), originalName, size?.first, size?.second)
        db.writeTransaction {
            db.run(
                "INSERT OR IGNORE INTO assets (id, mime, size, original_name, width, height, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
                asset.id, asset.mime, asset.size, asset.originalName, asset.width, asset.height, asset.createdAt,
            )
        }
        return asset(id) ?: asset
    }

    // MARK: - Search

    /** Full-text search over cards (title, body) and board titles; best matches first. */
    fun search(text: String, boardId: String? = null, kind: ItemKind? = null, limit: Int = 50): List<SearchHit> {
        val q = ftsQuery(text) ?: return emptyList()
        return read {
            val hits = ArrayList<SearchHit>()
            val paths = HashMap<String, String>()
            fun pathFor(id: String) = paths.getOrPut(id) { path(id) }
            var sql = """
                SELECT f.item_id AS item_id, f.board_id AS board_id, f.kind AS kind, f.title AS title,
                       snippet(items_fts, 4, ?, ?, '…', 12) AS snip, bm25(items_fts, 0, 0, 0, 5.0, 1.0) AS rank
                FROM items_fts f JOIN boards b ON b.id = f.board_id AND b.deleted = 0
                WHERE items_fts MATCH ?
            """.trimIndent()
            val args = arrayListOf<Any?>(SearchHit.MATCH_START, SearchHit.MATCH_END, q)
            if (boardId != null) { sql += " AND f.board_id = ?"; args.add(boardId) }
            if (kind != null) { sql += " AND f.kind = ?"; args.add(kind.raw) }
            sql += " ORDER BY rank LIMIT ?"
            args.add(maxOf(1, limit))
            for (row in db.queryList(sql, args)) {
                val id = row.string("item_id") ?: continue
                val b = row.string("board_id") ?: continue
                hits.add(
                    SearchHit(
                        EntityType.ITEM, id, b, pathFor(b), ItemKind.from(row.string("kind")), row.string("title") ?: "",
                        row.string("snip")?.ifEmpty { null }, row.double("rank") ?: 0.0,
                    ),
                )
            }
            if (kind == null || kind == ItemKind.BOARD) {
                var bsql = """
                    SELECT f.board_id AS board_id, f.title AS title, bm25(boards_fts) AS rank
                    FROM boards_fts f JOIN boards b ON b.id = f.board_id AND b.deleted = 0
                    WHERE boards_fts MATCH ?
                """.trimIndent()
                val bargs = arrayListOf<Any?>(q)
                if (boardId != null) { bsql += " AND b.parent_id = ?"; bargs.add(boardId) }
                bsql += " ORDER BY rank LIMIT ?"
                bargs.add(maxOf(1, limit))
                for (row in db.queryList(bsql, bargs)) {
                    val id = row.string("board_id") ?: continue
                    // Board title matches rank slightly ahead of equal card matches.
                    hits.add(SearchHit(EntityType.BOARD, id, id, pathFor(id), null, row.string("title") ?: "", null, (row.double("rank") ?: 0.0) - 0.5))
                }
            }
            hits.sortWith(compareBy { it.rank })
            hits.take(maxOf(1, limit))
        }
    }

    companion object {
        /** FTS5 query: every alphanumeric run as a quoted prefix term (null when there is none). */
        fun ftsQuery(text: String): String? {
            val terms = ArrayList<String>()
            val cur = StringBuilder()
            var i = 0
            while (i < text.length) {
                val cp = text.codePointAt(i)
                if (isFoundationAlphanumeric(cp)) cur.appendCodePoint(cp)
                else if (cur.isNotEmpty()) { terms.add(cur.toString()); cur.setLength(0) }
                i += Character.charCount(cp)
            }
            if (cur.isNotEmpty()) terms.add(cur.toString())
            if (terms.isEmpty()) return null
            return terms.joinToString(" ") { "\"" + it.replace("\"", "\"\"") + "\"*" }
        }
    }
}

/** `ReentrantLock.withLock` with a non-local-return-friendly name (avoids importing kotlin.concurrent everywhere). */
internal inline fun <T> java.util.concurrent.locks.ReentrantLock.withLockKt(body: () -> T): T {
    lock()
    try {
        return body()
    } finally {
        unlock()
    }
}
