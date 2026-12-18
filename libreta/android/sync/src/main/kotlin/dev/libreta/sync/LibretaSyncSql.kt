package dev.libreta.sync

import dev.libreta.core.LibretaStore
import dev.libreta.core.SqlValue
import dev.mochila.sync.SyncSql
import dev.mochila.sync.SyncSqlRow
import dev.mochila.sync.SyncSqlValue

/**
 * [SyncSql] over the library's own connection: [transaction] is a [LibretaStore.write], so engine rows commit or roll
 * back with the adapter's rows (Swift `LibretaSyncSQL`).
 */
class LibretaSyncSql(val store: LibretaStore) : SyncSql {
    private fun bind(args: List<SyncSqlValue>): Array<Any?> = args.map {
        when (it) {
            SyncSqlValue.Null -> null
            is SyncSqlValue.Integer -> it.value
            is SyncSqlValue.Real -> it.value
            is SyncSqlValue.Text -> it.value
            is SyncSqlValue.Blob -> it.value
        }
    }.toTypedArray()

    override fun execute(sql: String, args: List<SyncSqlValue>): Int = store.db.run(sql, *bind(args))

    override fun query(sql: String, args: List<SyncSqlValue>): List<SyncSqlRow> = store.db.query(sql, *bind(args)).map { row ->
        val ordered = row.columns.entries.sortedBy { it.value }
        SyncSqlRow(
            ordered.map { it.key },
            ordered.map { (_, i) ->
                when (val v = row.values[i]) {
                    SqlValue.Null -> SyncSqlValue.Null
                    is SqlValue.IntV -> SyncSqlValue.Integer(v.v)
                    is SqlValue.DoubleV -> SyncSqlValue.Real(v.v)
                    is SqlValue.TextV -> SyncSqlValue.Text(v.v)
                    is SqlValue.BlobV -> SyncSqlValue.Blob(v.v)
                }
            },
        )
    }

    override fun <T> transaction(body: () -> T): T {
        var original: Throwable? = null
        try {
            return store.write {
                try {
                    body()
                } catch (t: Throwable) {
                    original = t
                    throw t
                }
            }
        } catch (t: Throwable) {
            throw original ?: t
        }
    }
}
