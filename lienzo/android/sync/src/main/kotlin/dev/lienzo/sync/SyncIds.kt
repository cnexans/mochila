package dev.lienzo.sync

import dev.lienzo.core.LienzoStore
import dev.lienzo.core.syncExecute
import dev.lienzo.core.syncQuery
import dev.lienzo.core.syncTransaction
import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncSql
import dev.mochila.sync.SyncSqlRow
import dev.mochila.sync.SyncSqlValue
import dev.mochila.sync.WireUuid

/**
 * Logical UUIDs of boards, cards and connections (twin of SyncIDs.swift). Created idempotently by [enable], never by a
 * migration. One logical ID per local ID and kind, and the reverse.
 */
class LienzoSyncIds(val store: LienzoStore) {
    enum class Kind(val raw: String) { BOARD("board"), ITEM("item"), CONNECTION("connection") }

    fun enable() {
        store.syncTransaction { for (sql in SCHEMA) store.syncExecute(sql) }
    }

    fun logical(kind: Kind, local: String): WireUuid? =
        (store.syncQuery("SELECT logical FROM lienzo_sync_ids WHERE kind = ? AND local = ?", listOf(kind.raw, local))
            .firstOrNull()?.values?.firstOrNull() as? String)?.let { WireUuid.parse(it) }

    /** The logical ID of [local], allocating a random one on first use. */
    fun logicalOrCreate(kind: Kind, local: String): WireUuid =
        logical(kind, local) ?: WireUuid.random().also { map(kind, local, it) }

    fun local(kind: Kind, logical: WireUuid): String? =
        store.syncQuery("SELECT local FROM lienzo_sync_ids WHERE kind = ? AND logical = ?", listOf(kind.raw, logical.value))
            .firstOrNull()?.values?.firstOrNull() as? String

    fun map(kind: Kind, local: String, logical: WireUuid) {
        store.syncTransaction {
            store.syncExecute("INSERT INTO lienzo_sync_ids (kind, local, logical) VALUES (?, ?, ?)", listOf(kind.raw, local, logical.value))
        }
    }

    // Boards a peer's apply detached (twin of SyncIDs.swift): that peer's board card may adopt them even while they are
    // outside its scope (an interrupted move).

    internal fun markDetached(boards: Collection<String>, peer: Sha256Hex) {
        store.syncExecute(DETACHED_TABLE)
        for (b in boards) store.syncExecute("INSERT OR IGNORE INTO lienzo_sync_detached (board, peer) VALUES (?, ?)", listOf(b, peer.value))
    }

    internal fun detached(peer: Sha256Hex): Set<String> {
        store.syncExecute(DETACHED_TABLE)
        return store.syncQuery("SELECT board FROM lienzo_sync_detached WHERE peer = ?", listOf(peer.value))
            .mapNotNull { it.values.firstOrNull() as? String }.toSet()
    }

    /** Boards placed under a parent since (adopted, moved) or gone no longer wait for adoption. */
    internal fun forgetPlacedDetached() {
        store.syncExecute(DETACHED_TABLE)
        store.syncExecute("DELETE FROM lienzo_sync_detached WHERE board NOT IN (SELECT id FROM boards WHERE parent_id IS NULL AND deleted = 0)")
    }

    // Declared parents of received boards (twin of SyncIDs.swift).

    internal fun setDeclaredParent(board: String, parent: String?) {
        if (parent != null) {
            store.syncExecute("INSERT OR REPLACE INTO lienzo_sync_parents (board, parent) VALUES (?, ?)", listOf(board, parent))
        } else {
            store.syncExecute("DELETE FROM lienzo_sync_parents WHERE board = ?", listOf(board))
        }
    }

    /** Forgets the declared parent [board] of every received board that is detached here and not in [keeping]. */
    internal fun releaseDeclaredChildren(board: String, keeping: Set<String>) {
        val rows = store.syncQuery(
            "SELECT p.board FROM lienzo_sync_parents p JOIN boards x ON x.id = p.board WHERE p.parent = ? AND x.parent_id IS NULL",
            listOf(board),
        )
        for (row in rows) {
            val child = row.values.firstOrNull() as? String ?: continue
            if (child !in keeping) store.syncExecute("DELETE FROM lienzo_sync_parents WHERE board = ?", listOf(child))
        }
    }

    internal fun declaredParent(board: String): String? =
        store.syncQuery("SELECT parent FROM lienzo_sync_parents WHERE board = ?", listOf(board)).firstOrNull()?.values?.firstOrNull() as? String

    /**
     * Boards under [board] in a recursive selection: live descendants, trashed descendants that already have a logical
     * ID (their deletion must still reach the peer, which keeps advertising them), detached boards that declared it (or one of those)
     * as their parent and wait for adoption, and children its board cards own that have not arrived yet (mapped, no
     * row), with their own descendants.
     */
    fun scopeDescendants(board: String): List<String> {
        val out = ArrayList<String>()
        val seen = hashSetOf(board)
        val queue = ArrayDeque(listOf(board))
        while (queue.isNotEmpty()) {
            val b = queue.removeFirst()
            val next = ArrayList(store.descendantIds(b))
            next += trashedMappedChildren(b)
            next += store.syncQuery(
                "SELECT p.board FROM lienzo_sync_parents p JOIN boards x ON x.id = p.board\n" +
                    "WHERE p.parent = ? AND x.parent_id IS NULL ORDER BY p.board",
                listOf(b),
            ).mapNotNull { it.values.firstOrNull() as? String }
            next += store.syncQuery(
                "SELECT DISTINCT json_extract(i.content, '$.linkedBoardId') FROM items i JOIN lienzo_sync_ids m\n" +
                    "  ON m.kind = 'board' AND m.local = json_extract(i.content, '$.linkedBoardId')\n" +
                    "WHERE i.board_id = ? AND i.kind = 'board' AND i.deleted = 0\n" +
                    "  AND NOT EXISTS (SELECT 1 FROM boards x WHERE x.id = m.local)\n" +
                    "ORDER BY 1",
                listOf(b),
            ).mapNotNull { it.values.firstOrNull() as? String }
            for (c in next) if (seen.add(c)) {
                out += c
                queue += c
            }
        }
        return out
    }

    /** Trashed boards with a logical ID whose parent is [board] (null: every trashed board with one), by id. */
    internal fun trashedMappedChildren(board: String?): List<String> =
        store.syncQuery(
            "SELECT b.id FROM boards b JOIN lienzo_sync_ids m ON m.kind = 'board' AND m.local = b.id\n" +
                "WHERE b.deleted = 1 AND (? IS NULL OR b.parent_id = ?) ORDER BY b.id",
            listOf(board, board),
        ).mapNotNull { it.values.firstOrNull() as? String }

    internal fun saveObject(hash: Sha256Hex, data: ByteArray) {
        store.syncExecute("INSERT OR IGNORE INTO lienzo_sync_objects (hash, data) VALUES (?, ?)", listOf(hash.value, data))
    }

    internal fun obj(hash: Sha256Hex): ByteArray? =
        store.syncQuery("SELECT data FROM lienzo_sync_objects WHERE hash = ?", listOf(hash.value)).firstOrNull()?.values?.firstOrNull() as? ByteArray

    companion object {
        internal const val DETACHED_TABLE =
            "CREATE TABLE IF NOT EXISTS lienzo_sync_detached (\n    board TEXT NOT NULL,\n    peer TEXT NOT NULL,\n    PRIMARY KEY (board, peer)\n)"
        val SCHEMA = listOf(
            "CREATE TABLE IF NOT EXISTS lienzo_sync_ids (\n    kind TEXT NOT NULL,\n    local TEXT NOT NULL,\n    logical TEXT NOT NULL,\n    PRIMARY KEY (kind, local)\n)",
            "CREATE UNIQUE INDEX IF NOT EXISTS lienzo_sync_ids_logical ON lienzo_sync_ids(kind, logical)",
            "CREATE TABLE IF NOT EXISTS lienzo_sync_parents (\n    board TEXT PRIMARY KEY,\n    parent TEXT NOT NULL\n)",
            DETACHED_TABLE,
            "CREATE TABLE IF NOT EXISTS lienzo_sync_objects (\n    hash TEXT PRIMARY KEY,\n    data BLOB NOT NULL\n)",
        )
    }
}

/** [SyncSql] over the library connection, so engine rows commit with the board rows the adapter writes. */
class LienzoSyncSql(val store: LienzoStore) : SyncSql {
    init {
        // Acknowledged sync commits must survive power loss: synchronous=FULL on this connection (Swift twin documents it).
        runCatching { store.syncExecute("PRAGMA synchronous=FULL") }
    }

    override fun execute(sql: String, args: List<SyncSqlValue>): Int = store.syncExecute(sql, args.map(::lienzo))

    override fun query(sql: String, args: List<SyncSqlValue>): List<SyncSqlRow> =
        store.syncQuery(sql, args.map(::lienzo)).map { row -> SyncSqlRow(row.columns, row.values.map(::sync)) }

    override fun <T> transaction(body: () -> T): T = store.syncTransaction(body)

    private fun lienzo(v: SyncSqlValue): Any? = when (v) {
        SyncSqlValue.Null -> null
        is SyncSqlValue.Integer -> v.value
        is SyncSqlValue.Real -> v.value
        is SyncSqlValue.Text -> v.value
        is SyncSqlValue.Blob -> v.value
    }

    private fun sync(v: Any?): SyncSqlValue = when (v) {
        null -> SyncSqlValue.Null
        is Long -> SyncSqlValue.Integer(v)
        is Double -> SyncSqlValue.Real(v)
        is String -> SyncSqlValue.Text(v)
        is ByteArray -> SyncSqlValue.Blob(v)
        else -> SyncSqlValue.Text(v.toString())
    }
}
