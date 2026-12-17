package dev.lienzo.core

/** One row read through [LienzoStore.syncQuery], columns in query order. Values are null, Long, Double, String or ByteArray. */
class LienzoSqlRow(val columns: List<String>, val values: List<Any?>)

/*
 * Sync change capture (schema v2) and the raw SQL bridge used only by the `sync` module (twin of SyncCapture.swift).
 *
 * `Writer.finish` records the boards each outer write changed in `sync_dirty` under one new `sync_generation`, but only
 * while `sync_tracking.enabled` is set (turned on when the user enables sync). Accepting or discarding a pending agent
 * batch (`Writer.setStatus`) marks that batch's boards too. Derived state (links, FTS, column-child x/y) never does.
 */

/** Whether `Writer.finish` records dirty boards. */
fun LienzoStore.syncTrackingEnabled(): Boolean = db.scalarInt("SELECT enabled FROM sync_tracking WHERE id = 1") != 0

/** Turns change capture on or off (idempotent). */
fun LienzoStore.setSyncTracking(enabled: Boolean) {
    if (enabled) db.requireFullSync()
    db.writeTransaction { db.run("UPDATE sync_tracking SET enabled = ? WHERE id = 1", enabled) }
}

/** The current sync generation (0 before the first tracked write). */
fun LienzoStore.syncGeneration(): Long =
    db.queryOne("SELECT generation FROM sync_generation WHERE id = 1")?.long("generation") ?: 0L

/** Boards marked dirty after [generation], ascending by id. */
fun LienzoStore.syncDirtyBoards(generation: Long): List<String> =
    db.query("SELECT board_id FROM sync_dirty WHERE generation > ? ORDER BY board_id", generation).mapNotNull { it.string("board_id") }

/** Runs one statement on the library connection; joins an open write. Returns the changed row count. */
fun LienzoStore.syncExecute(sql: String, args: List<Any?> = emptyList()): Int = db.run(sql, *args.toTypedArray())

fun LienzoStore.syncQuery(sql: String, args: List<Any?> = emptyList()): List<LienzoSqlRow> =
    db.queryList(sql, args).map { row ->
        LienzoSqlRow(
            row.columnNames,
            row.values.map {
                when (it) {
                    SqlValue.Null -> null
                    is SqlValue.IntV -> it.v
                    is SqlValue.DoubleV -> it.v
                    is SqlValue.TextV -> it.v
                    is SqlValue.BlobV -> it.v
                }
            },
        )
    }

/**
 * Runs [body] atomically on the library connection: a savepoint inside an open transaction, else BEGIN IMMEDIATE. The
 * connection moves to `synchronous=FULL` first, so the engine replies COMMITTED/STORED only after a durable commit.
 */
fun <T> LienzoStore.syncTransaction(body: () -> T): T {
    db.requireFullSync()
    return db.writeTransaction(body)
}

/** A board's approved state for sync export: what it would be without any `pending` agent batch (twin of Swift). */
data class SyncBoardState(
    /** The board row (deleted rows included); null when it only exists through a pending batch. */
    val board: Board?,
    /** Live cards of the board, ascending by id. */
    val items: List<Item>,
    /** Live connections of the board whose endpoints are live cards of it, ascending by id. */
    val connections: List<Connection>,
    /** True when a pending batch touches this board (the change feed defers it). */
    val hasPending: Boolean,
)

/**
 * The approved state of [boardId] (RFC «Adapter obligations», Lienzo: exclude unapproved agent batches). Every entity
 * touched by a pending batch is taken as the `before` of its FIRST pending change (absent when that change created it),
 * so pending work never leaves the device until the user accepts it.
 */
fun LienzoStore.syncApprovedState(boardId: String): SyncBoardState = read {
    val first = HashMap<String, String?>()
    val pendingItemIds = HashSet<String>()
    val pendingConnectionIds = HashSet<String>()
    var hasPending = false
    val rows = db.query(
        "SELECT c.entity AS entity, c.entity_id AS id, c.board_id AS board, c.\"before\" AS before\n" +
            "FROM changes c JOIN batches b ON b.id = c.batch_id WHERE b.status = 'pending' ORDER BY c.seq",
    )
    for (row in rows) {
        val entity = row.string("entity") ?: ""
        val id = row.string("id") ?: ""
        val key = "$entity:$id"
        if (!first.containsKey(key)) first[key] = row.string("before")
        val beforeBoard = row.string("before")?.let { runCatching { Json.parse(it)["boardId"]?.stringValue }.getOrNull() }
        val touches = row.string("board") == boardId || beforeBoard == boardId || (entity == "board" && id == boardId)
        if (touches) hasPending = true
        if (entity == "item" && touches) pendingItemIds.add(id)
        if (entity == "connection" && touches) pendingConnectionIds.add(id)
    }
    fun <T> approved(entity: String, id: String, decode: (JsonValue) -> T, current: () -> T?): T? {
        val key = "$entity:$id"
        if (!first.containsKey(key)) return current()
        val json = first[key] ?: return null
        return decode(Json.parse(json))
    }
    val board = approved("board", boardId, Board::fromJson) { board(boardId, includeDeleted = true) }
    val itemIds = java.util.TreeSet<String>()
    db.query("SELECT id FROM items WHERE board_id = ?", boardId).mapNotNullTo(itemIds) { it.string("id") }
    itemIds.addAll(pendingItemIds)
    val items = itemIds.mapNotNull { id ->
        approved("item", id, Item::fromJson) { item(id, includeDeleted = true) }?.takeIf { it.boardId == boardId && !it.deleted }
    }
    val live = items.map { it.id }.toSet()
    val connectionIds = java.util.TreeSet<String>()
    db.query("SELECT id FROM connections WHERE board_id = ?", boardId).mapNotNullTo(connectionIds) { it.string("id") }
    connectionIds.addAll(pendingConnectionIds)
    val connections = connectionIds.mapNotNull { id ->
        approved("connection", id, Connection::fromJson) {
            db.queryOne("SELECT $CONNECTION_COLUMNS FROM connections WHERE id = ?", id)?.let(::connectionFromRow)
        }?.takeIf { it.boardId == boardId && !it.deleted && it.fromId in live && it.toId in live }
    }
    SyncBoardState(board, items, connections, hasPending)
}

/** Boards a pending agent batch touches (deferred by the sync change feed until accepted or discarded). */
fun LienzoStore.syncPendingBoards(): Set<String> {
    val out = HashSet<String>()
    for (row in db.query(
        "SELECT c.board_id AS b, json_extract(c.\"before\", '$.boardId') AS pb, c.entity AS e, c.entity_id AS id\n" +
            "FROM changes c JOIN batches b ON b.id = c.batch_id WHERE b.status = 'pending'",
    )) {
        row.string("b")?.let { out.add(it) }
        row.string("pb")?.let { out.add(it) }
        if (row.string("e") == "board") row.string("id")?.let { out.add(it) }
    }
    return out
}
