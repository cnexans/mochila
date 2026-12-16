import Foundation
import XCTest
@testable import MochilaSyncCore

/// The SyncSQL bridge over sqlite3 (twin of SyncSqlTest.kt).
final class SyncSQLTests: XCTestCase {
    private struct Boom: Error {}

    private func open() throws -> SyncSQLiteConnection {
        let sql = try SyncSQLiteConnection(path: ":memory:")
        try sql.execute("CREATE TABLE t (k INTEGER PRIMARY KEY, v)")
        return sql
    }

    private func keys(_ sql: SyncSQLiteConnection) throws -> [Int64] {
        try sql.query("SELECT k FROM t ORDER BY k").compactMap { $0.int("k") }
    }

    func testValuesRoundTrip() throws {
        let sql = try open()
        let values: [SyncSQLValue] = [
            .null, .int(Int64.min), .int(Int64.max), .real(1.5), .text(""), .text("año\u{0}é"),
            .blob(Data()), .blob(Data([0, 1, 255])),
        ]
        for (i, value) in values.enumerated() {
            XCTAssertEqual(try sql.execute("INSERT INTO t (k, v) VALUES (?, ?)", [.int(Int64(i)), value]), 1)
        }
        let rows = try sql.query("SELECT v, typeof(v) AS type FROM t ORDER BY k")
        XCTAssertEqual(rows.map { $0["v"] }, values)
        XCTAssertEqual(rows[6].text("type"), "blob", "an empty blob stays a blob")
        XCTAssertEqual(try sql.execute("UPDATE t SET v = NULL WHERE k > ?", [.int(3)]), 4)
    }

    func testNestedTransactionRollsBackOnlyItsOwnWork() throws {
        let sql = try open()
        try sql.transaction {
            try sql.execute("INSERT INTO t (k) VALUES (1)")
            XCTAssertThrowsError(try sql.transaction {
                try sql.execute("INSERT INTO t (k) VALUES (2)")
                throw Boom()
            } as Void)
            try sql.execute("INSERT INTO t (k) VALUES (3)")
        }
        XCTAssertEqual(try keys(sql), [1, 3])
        XCTAssertFalse(sql.inTransaction)
    }

    func testOuterRollbackDiscardsNestedWork() throws {
        let sql = try open()
        XCTAssertThrowsError(try sql.transaction {
            try sql.transaction { try sql.execute("INSERT INTO t (k) VALUES (1)") }
            throw Boom()
        } as Void)
        XCTAssertEqual(try keys(sql), [])
        XCTAssertFalse(sql.inTransaction)
    }

    func testJoinsATransactionTheHostOpened() throws {
        let sql = try open()
        try sql.execute("BEGIN")
        try sql.transaction { try sql.execute("INSERT INTO t (k) VALUES (1)") }
        XCTAssertTrue(sql.inTransaction, "the savepoint must not commit the host transaction")
        try sql.execute("ROLLBACK")
        XCTAssertEqual(try keys(sql), [])
    }

    func testErrorsCarryTheExtendedCode() throws {
        let sql = try open()
        try sql.execute("INSERT INTO t (k) VALUES (1)")
        XCTAssertThrowsError(try sql.execute("INSERT INTO t (k) VALUES (1)")) { error in
            XCTAssertEqual((error as? SyncSQLiteError)?.code, 1555, "SQLITE_CONSTRAINT_PRIMARYKEY")
        }
        XCTAssertThrowsError(try sql.query("SELECT nope FROM t"))
    }
}
