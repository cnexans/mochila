package dev.mochila.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Test

/** The SyncSql bridge over the androidx.sqlite bundled driver (twin of SyncSQLTests.swift). */
class SyncSqlTest {
    private class Boom : RuntimeException()

    private fun open() = SyncSqlConnection.open(":memory:").apply { execute("CREATE TABLE t (k INTEGER PRIMARY KEY, v)") }

    private fun keys(sql: SyncSql) = sql.query("SELECT k FROM t ORDER BY k").map { it.long("k") }

    @Test
    fun valuesRoundTrip() = open().use { sql ->
        val values = listOf(
            SyncSqlValue.Null, SyncSqlValue.Integer(Long.MIN_VALUE), SyncSqlValue.Integer(Long.MAX_VALUE),
            SyncSqlValue.Real(1.5), SyncSqlValue.Text(""), SyncSqlValue.Text("año\u0000é"),
            SyncSqlValue.Blob(ByteArray(0)), SyncSqlValue.Blob(byteArrayOf(0, 1, -1)),
        )
        values.forEachIndexed { i, v ->
            assertEquals(1, sql.execute("INSERT INTO t (k, v) VALUES (?, ?)", listOf(SyncSqlValue.Integer(i.toLong()), v)))
        }
        val rows = sql.query("SELECT v, typeof(v) AS type FROM t ORDER BY k")
        assertEquals(values, rows.map { it["v"] })
        assertEquals("an empty blob stays a blob", "blob", rows[6].text("type"))
        assertEquals(4, sql.execute("UPDATE t SET v = NULL WHERE k > ?", listOf(SyncSqlValue.Integer(3))))
    }

    @Test
    fun nestedTransactionRollsBackOnlyItsOwnWork() = open().use { sql ->
        sql.transaction {
            sql.execute("INSERT INTO t (k) VALUES (1)")
            assertThrows(Boom::class.java) {
                sql.transaction {
                    sql.execute("INSERT INTO t (k) VALUES (2)")
                    throw Boom()
                }
            }
            sql.execute("INSERT INTO t (k) VALUES (3)")
        }
        assertEquals(listOf(1L, 3L), keys(sql))
        assertFalse(sql.inTransaction)
    }

    @Test
    fun outerRollbackDiscardsNestedWork() = open().use { sql ->
        assertThrows(Boom::class.java) {
            sql.transaction {
                sql.transaction { sql.execute("INSERT INTO t (k) VALUES (1)") }
                throw Boom()
            }
        }
        assertEquals(emptyList<Long>(), keys(sql))
        assertFalse(sql.inTransaction)
    }

    @Test
    fun errorsAreSqliteErrors() = open().use { sql ->
        sql.execute("INSERT INTO t (k) VALUES (1)")
        val e = assertThrows(RuntimeException::class.java) { sql.execute("INSERT INTO t (k) VALUES (1)") }
        assert(e.message.orEmpty().contains("UNIQUE")) { e.message.orEmpty() }
        assertThrows(RuntimeException::class.java) { sql.query("SELECT nope FROM t") }
        Unit
    }
}
