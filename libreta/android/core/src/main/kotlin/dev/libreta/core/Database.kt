package dev.libreta.core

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
 * True for SQLite errors. androidx.sqlite's `SQLiteException` is a class on the JVM but a typealias of
 * `android.database.SQLException` on Android, so code compiled once for both cannot name the type.
 */
@LibretaInternalApi
fun Throwable.isSqliteError(): Boolean {
    var c: Class<*>? = javaClass
    while (c != null) {
        if (c.name == "androidx.sqlite.SQLiteException" || c.name == "android.database.SQLException") return true
        c = c.superclass
    }
    return false
}

@LibretaInternalApi
sealed class SqlValue {
    object Null : SqlValue()
    data class IntV(val v: Long) : SqlValue()
    data class DoubleV(val v: Double) : SqlValue()
    data class TextV(val v: String) : SqlValue()
    class BlobV(val v: ByteArray) : SqlValue()
}

/** One result row, columns by name (LibretaCore `SQLRow`). */
@LibretaInternalApi
class SqlRow(val columns: Map<String, Int>, val values: List<SqlValue>) {
    operator fun get(name: String): SqlValue = columns[name]?.let { values[it] } ?: SqlValue.Null

    fun string(name: String): String? = when (val v = this[name]) {
        is SqlValue.TextV -> v.v
        is SqlValue.IntV -> v.v.toString()
        is SqlValue.DoubleV -> v.v.toString()
        is SqlValue.BlobV -> String(v.v, Charsets.UTF_8)
        SqlValue.Null -> null
    }

    fun double(name: String): Double? = when (val v = this[name]) {
        is SqlValue.DoubleV -> v.v
        is SqlValue.IntV -> v.v.toDouble()
        is SqlValue.TextV -> v.v.toDoubleOrNull()
        else -> null
    }

    fun long(name: String): Long? = when (val v = this[name]) {
        is SqlValue.IntV -> v.v
        is SqlValue.DoubleV -> clampToLong(v.v)
        is SqlValue.TextV -> v.v.toLongOrNull()
        else -> null
    }

    fun int(name: String): Int? = long(name)?.coerceIn(Int.MIN_VALUE.toLong(), Int.MAX_VALUE.toLong())?.toInt()

    fun bool(name: String): Boolean = (long(name) ?: 0L) != 0L

    fun blob(name: String): ByteArray? = (this[name] as? SqlValue.BlobV)?.v
}

@LibretaInternalApi
fun clampToLong(d: Double): Long = when {
    d.isNaN() -> 0L
    d >= 9.2e18 -> Long.MAX_VALUE
    d <= -9.2e18 -> Long.MIN_VALUE
    else -> d.toLong()
}

/**
 * Thin SQLite wrapper over the androidx.sqlite bundled driver (LibretaCore `SQLiteDatabase`): WAL,
 * `synchronous=FULL` (a committed transaction survives kill -9 and power loss), foreign keys ON, 5 s busy timeout,
 * cached prepared statements, a reentrant lock serializing access, `writeTransaction` (BEGIN IMMEDIATE; nested calls
 * become savepoints).
 */
@LibretaInternalApi
class SqliteDatabase(val path: String, busyTimeoutMs: Int = 5000) : AutoCloseable {
    private val connection: SQLiteConnection
    val lock = ReentrantLock()
    private val statementCache = HashMap<String, SQLiteStatement>()
    var transactionDepth = 0
        private set

    init {
        connection = try {
            BundledSQLiteDriver().open(path, SQLITE_OPEN_READWRITE or SQLITE_OPEN_CREATE or SQLITE_OPEN_FULLMUTEX)
        } catch (e: RuntimeException) {
            if (!e.isSqliteError()) throw e
            throw LibretaException(LibretaErrorCode.IO, "No se puede abrir la base de datos en $path: ${e.message}")
        }
        query("PRAGMA busy_timeout = $busyTimeoutMs")
        query("PRAGMA journal_mode=WAL")
        exec("PRAGMA synchronous=FULL")
        exec("PRAGMA foreign_keys=ON")
    }

    override fun close() = lock.withLock {
        for (s in statementCache.values) runCatching { s.close() }
        statementCache.clear()
        connection.close()
    }

    private fun error(e: RuntimeException, sql: String): LibretaException {
        val msg = e.message ?: "SQLite error"
        if (msg.contains("SQLITE_BUSY") || msg.contains("database is locked") || msg.contains("SQLITE_LOCKED")) {
            return LibretaException(
                LibretaErrorCode.DATABASE, "La base de datos está ocupada (otro proceso está escribiendo)",
                hint = "Vuelve a intentarlo",
            )
        }
        return LibretaException(LibretaErrorCode.DATABASE, "$msg in: $sql")
    }

    /** Executes one statement without arguments (not cached). */
    fun exec(sql: String) = lock.withLock {
        try {
            connection.prepare(sql).use { s -> while (s.step()) { /* drain */ } }
        } catch (e: RuntimeException) {
            if (!e.isSqliteError()) throw e
            throw error(e, sql)
        }
    }

    /** Executes a script of several statements (`CREATE TRIGGER … END;` bodies kept whole). */
    fun execScript(script: String) {
        for (s in splitStatements(script)) exec(s)
    }

    private fun prepared(sql: String): SQLiteStatement {
        statementCache[sql]?.let {
            it.reset()
            it.clearBindings()
            return it
        }
        val s = connection.prepare(sql)
        statementCache[sql] = s
        return s
    }

    private fun bind(s: SQLiteStatement, args: List<Any?>) {
        args.forEachIndexed { i, a ->
            val idx = i + 1
            when (a) {
                null -> s.bindNull(idx)
                is String -> s.bindText(idx, a)
                is Int -> s.bindLong(idx, a.toLong())
                is Long -> s.bindLong(idx, a)
                is Double -> s.bindDouble(idx, a)
                is Boolean -> s.bindLong(idx, if (a) 1L else 0L)
                is ByteArray -> s.bindBlob(idx, a)
                is RawEnum -> s.bindText(idx, a.raw)
                else -> throw IllegalArgumentException("cannot bind ${a::class}")
            }
        }
    }

    /** Runs a statement; returns the number of changed rows. */
    fun run(sql: String, vararg args: Any?): Int = lock.withLock {
        try {
            val s = prepared(sql)
            try {
                bind(s, args.toList())
                while (s.step()) { /* drain */ }
            } finally {
                s.reset()
            }
            changes()
        } catch (e: RuntimeException) {
            if (!e.isSqliteError()) throw e
            throw error(e, sql)
        }
    }

    private fun changes(): Int {
        val s = prepared("SELECT changes()")
        try {
            return if (s.step()) s.getLong(0).toInt() else 0
        } finally {
            s.reset()
        }
    }

    fun query(sql: String, vararg args: Any?): List<SqlRow> = queryList(sql, args.toList())

    fun queryList(sql: String, args: List<Any?>): List<SqlRow> = lock.withLock {
        try {
            val s = prepared(sql)
            try {
                bind(s, args)
                val count = s.getColumnCount()
                val columns = HashMap<String, Int>()
                for (c in 0 until count) columns[s.getColumnName(c)] = c
                val rows = ArrayList<SqlRow>()
                while (s.step()) {
                    val values = ArrayList<SqlValue>(count)
                    for (c in 0 until count) {
                        values.add(
                            when (s.getColumnType(c)) {
                                SQLITE_DATA_INTEGER -> SqlValue.IntV(s.getLong(c))
                                SQLITE_DATA_FLOAT -> SqlValue.DoubleV(s.getDouble(c))
                                SQLITE_DATA_TEXT -> SqlValue.TextV(s.getText(c))
                                SQLITE_DATA_BLOB -> SqlValue.BlobV(s.getBlob(c))
                                else -> SqlValue.Null
                            },
                        )
                    }
                    rows.add(SqlRow(columns, values))
                }
                rows
            } finally {
                s.reset()
            }
        } catch (e: RuntimeException) {
            if (!e.isSqliteError()) throw e
            throw error(e, sql)
        }
    }

    fun queryOne(sql: String, vararg args: Any?): SqlRow? = queryList(sql, args.toList()).firstOrNull()

    fun scalarInt(sql: String, vararg args: Any?): Int = scalarLong(sql, *args).coerceIn(Int.MIN_VALUE.toLong(), Int.MAX_VALUE.toLong()).toInt()

    fun scalarLong(sql: String, vararg args: Any?): Long {
        val v = queryList(sql, args.toList()).firstOrNull()?.values?.firstOrNull() ?: return 0
        return when (v) {
            is SqlValue.IntV -> v.v
            is SqlValue.DoubleV -> clampToLong(v.v)
            is SqlValue.TextV -> v.v.toLongOrNull() ?: 0
            else -> 0
        }
    }

    val isInTransaction: Boolean get() = lock.withLock { transactionDepth > 0 }

    /** Write transaction (BEGIN IMMEDIATE); nested calls use savepoints. */
    fun <T> writeTransaction(body: () -> T): T = lock.withLock {
        if (transactionDepth > 0) {
            val name = "sp$transactionDepth"
            exec("SAVEPOINT $name")
            transactionDepth++
            try {
                val result = body()
                transactionDepth--
                exec("RELEASE $name")
                return result
            } catch (t: Throwable) {
                transactionDepth--
                runCatching { exec("ROLLBACK TO $name") }
                runCatching { exec("RELEASE $name") }
                throw t
            }
        }
        exec("BEGIN IMMEDIATE")
        transactionDepth = 1
        try {
            val result = body()
            exec("COMMIT")
            transactionDepth = 0
            result
        } catch (t: Throwable) {
            transactionDepth = 0
            runCatching { exec("ROLLBACK") }
            throw t
        }
    }

    /** Consistent read snapshot (BEGIN DEFERRED), or the enclosing transaction. */
    fun <T> readTransaction(body: () -> T): T = lock.withLock {
        if (transactionDepth > 0) return body()
        exec("BEGIN DEFERRED")
        transactionDepth = 1
        try {
            body()
        } finally {
            transactionDepth = 0
            runCatching { exec("COMMIT") }
        }
    }

    val userVersion: Int get() = runCatching { scalarInt("PRAGMA user_version") }.getOrDefault(0)

    fun setUserVersion(v: Int) = exec("PRAGMA user_version = $v")

    fun dataVersion(): Int = scalarInt("PRAGMA data_version")

    fun integrityCheck(): String = queryOne("PRAGMA integrity_check")?.string("integrity_check") ?: "unknown"

    companion object {
        /**
         * Single statements of a script, trimmed, without their `;`. Semicolons inside quotes and inside
         * `CREATE TRIGGER … BEGIN … END` bodies do not split.
         */
        fun splitStatements(script: String): List<String> {
            val out = ArrayList<String>()
            val cur = StringBuilder()
            var quote: Char? = null
            for (c in script) {
                if (quote != null) {
                    cur.append(c)
                    if (c == quote) quote = null
                    continue
                }
                if (c == '\'' || c == '"') { quote = c; cur.append(c); continue }
                if (c == ';') {
                    val stmt = cur.toString().trim()
                    val upper = stmt.uppercase()
                    if (upper.startsWith("CREATE TRIGGER") && !upper.endsWith("END")) {
                        cur.append(c)
                        continue
                    }
                    if (stmt.isNotEmpty()) out.add(stmt)
                    cur.setLength(0)
                    continue
                }
                cur.append(c)
            }
            val last = cur.toString().trim()
            if (last.isNotEmpty()) out.add(last)
            return out
        }
    }
}
