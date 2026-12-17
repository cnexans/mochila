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

/** Runs [body] atomically on the library connection: a savepoint inside an open transaction, else BEGIN IMMEDIATE. */
fun <T> LienzoStore.syncTransaction(body: () -> T): T = db.writeTransaction(body)
