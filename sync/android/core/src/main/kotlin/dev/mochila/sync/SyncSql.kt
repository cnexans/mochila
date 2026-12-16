package dev.mochila.sync

import androidx.sqlite.SQLITE_DATA_BLOB
import androidx.sqlite.SQLITE_DATA_FLOAT
import androidx.sqlite.SQLITE_DATA_INTEGER
import androidx.sqlite.SQLITE_DATA_TEXT
import androidx.sqlite.SQLiteConnection
import androidx.sqlite.SQLiteStatement
import androidx.sqlite.driver.bundled.BundledSQLiteDriver
import androidx.sqlite.driver.bundled.SQLITE_OPEN_CREATE
import androidx.sqlite.driver.bundled.SQLITE_OPEN_FULLMUTEX
import androidx.sqlite.driver.bundled.SQLITE_OPEN_READWRITE
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/**
 * A value bound to or read from SQLite by the engine. The engine schema stores only integers, text and blobs; [Real]
 * exists so that a host connection can return any column without failing.
 */
sealed interface SyncSqlValue {
    data object Null : SyncSqlValue
    data class Integer(val value: Long) : SyncSqlValue
    data class Real(val value: Double) : SyncSqlValue
    data class Text(val value: String) : SyncSqlValue

    class Blob(val value: ByteArray) : SyncSqlValue {
        override fun equals(other: Any?) = other is Blob && value.contentEquals(other.value)
        override fun hashCode() = value.contentHashCode()
        override fun toString() = "Blob(${value.size} bytes)"
    }
}

/** One result row. Columns are addressed by the name written in the query. */
data class SyncSqlRow(val columns: List<String>, val values: List<SyncSqlValue>) {
    init {
        require(columns.size == values.size) { "column and value counts differ" }
    }

    operator fun get(name: String): SyncSqlValue {
        val i = columns.indexOf(name)
        require(i >= 0) { "no column $name" }
        return values[i]
    }

    fun text(name: String): String? = (get(name) as? SyncSqlValue.Text)?.value
    fun long(name: String): Long? = (get(name) as? SyncSqlValue.Integer)?.value
    fun blob(name: String): ByteArray? = (get(name) as? SyncSqlValue.Blob)?.value
}

/**
 * The engine's only access to the host database (RFC «Incremental transfer and recovery»: document data, mappings,
 * history and receipt commit in one SQLite transaction). Each host implements it over its own connection so that engine
 * rows commit or roll back together with the host's rows. Must stay in step with SyncSQL.swift.
 */
interface SyncSql {
    /** Runs one statement that returns no rows and returns the number of rows it changed. */
    fun execute(sql: String, args: List<SyncSqlValue> = emptyList()): Int

    /** Runs one statement and returns all of its rows. */
    fun query(sql: String, args: List<SyncSqlValue> = emptyList()): List<SyncSqlRow>

    /**
     * Runs [body] atomically: inside an open host transaction it nests as a savepoint (joining that transaction);
     * otherwise it begins a write transaction. A thrown exception rolls back exactly the work done by [body].
     */
    fun <T> transaction(body: () -> T): T
}

/**
 * [SyncSql] over an androidx.sqlite connection (the bundled driver both app cores use). It must be the only writer of
 * transaction control on [connection]: unlike sqlite3, the androidx API cannot tell whether someone else opened a
 * transaction, so this class counts its own. Apps implement [SyncSql] over their own database wrappers instead. The
 * engine never relies on foreign keys (Lienzo runs with them off).
 */
class SyncSqlConnection(private val connection: SQLiteConnection) : SyncSql, AutoCloseable {
    private val lock = ReentrantLock()
    private var depth = 0

    companion object {
        /**
         * Opens (creating if needed) the database at [path] with the bundled driver, as the engine tests and the
         * fake-adapter peer do; ":memory:" gives a private in-memory database. Same pragmas as the Swift twin.
         */
        fun open(path: String): SyncSqlConnection {
            val connection = BundledSQLiteDriver().open(path, SQLITE_OPEN_READWRITE or SQLITE_OPEN_CREATE or SQLITE_OPEN_FULLMUTEX)
            return SyncSqlConnection(connection).apply {
                query("PRAGMA busy_timeout = 5000")
                if (path != ":memory:") query("PRAGMA journal_mode=WAL")
                execute("PRAGMA synchronous=FULL")
                execute("PRAGMA foreign_keys=ON")
            }
        }
    }

    /** True while a transaction opened through [transaction] is in progress. */
    val inTransaction: Boolean get() = lock.withLock { depth > 0 }

    override fun close() = lock.withLock { connection.close() }

    private fun <T> withStatement(sql: String, args: List<SyncSqlValue>, body: (SQLiteStatement) -> T): T =
        lock.withLock {
            connection.prepare(sql).use { s ->
                args.forEachIndexed { i, arg ->
                    val index = i + 1
                    when (arg) {
                        SyncSqlValue.Null -> s.bindNull(index)
                        is SyncSqlValue.Integer -> s.bindLong(index, arg.value)
                        is SyncSqlValue.Real -> s.bindDouble(index, arg.value)
                        is SyncSqlValue.Text -> s.bindText(index, arg.value)
                        is SyncSqlValue.Blob -> s.bindBlob(index, arg.value)
                    }
                }
                body(s)
            }
        }

    override fun execute(sql: String, args: List<SyncSqlValue>): Int = lock.withLock {
        withStatement(sql, args) { s -> while (s.step()) { /* drain */ } }
        withStatement("SELECT changes()", emptyList()) { s -> if (s.step()) s.getLong(0).toInt() else 0 }
    }

    override fun query(sql: String, args: List<SyncSqlValue>): List<SyncSqlRow> = withStatement(sql, args) { s ->
        val columns = (0 until s.getColumnCount()).map { s.getColumnName(it) }
        val rows = ArrayList<SyncSqlRow>()
        while (s.step()) {
            rows += SyncSqlRow(
                columns,
                columns.indices.map { c ->
                    when (s.getColumnType(c)) {
                        SQLITE_DATA_INTEGER -> SyncSqlValue.Integer(s.getLong(c))
                        SQLITE_DATA_FLOAT -> SyncSqlValue.Real(s.getDouble(c))
                        SQLITE_DATA_TEXT -> SyncSqlValue.Text(s.getText(c))
                        SQLITE_DATA_BLOB -> SyncSqlValue.Blob(s.getBlob(c))
                        else -> SyncSqlValue.Null
                    }
                },
            )
        }
        rows
    }

    /** The outermost call begins with BEGIN IMMEDIATE (a concurrent writer waits up front); nested calls are savepoints. */
    override fun <T> transaction(body: () -> T): T = lock.withLock {
        if (depth > 0) {
            depth += 1
            val name = "mochila_sync_${depth - 1}"
            try {
                execute("SAVEPOINT $name")
                val result = body()
                execute("RELEASE $name")
                result
            } catch (e: Throwable) {
                runCatching { execute("ROLLBACK TO $name") }
                runCatching { execute("RELEASE $name") }
                throw e
            } finally {
                depth -= 1
            }
        } else {
            execute("BEGIN IMMEDIATE")
            depth = 1
            try {
                val result = body()
                execute("COMMIT")
                result
            } catch (e: Throwable) {
                runCatching { execute("ROLLBACK") }
                throw e
            } finally {
                depth = 0
            }
        }
    }
}
