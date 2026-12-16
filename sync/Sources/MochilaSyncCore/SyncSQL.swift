import Foundation
import SQLite3

/// A value bound to or read from SQLite by the engine. The engine schema stores only integers, text and blobs; `real`
/// exists so that a host connection can return any column without failing.
public enum SyncSQLValue: Equatable, Sendable {
    case null
    case int(Int64)
    case real(Double)
    case text(String)
    case blob(Data)
}

/// One result row. Columns are addressed by the name written in the query.
public struct SyncSQLRow: Equatable, Sendable {
    public let columns: [String]
    public let values: [SyncSQLValue]

    public init(columns: [String], values: [SyncSQLValue]) {
        precondition(columns.count == values.count, "column and value counts differ")
        self.columns = columns
        self.values = values
    }

    public subscript(_ name: String) -> SyncSQLValue {
        guard let i = columns.firstIndex(of: name) else { preconditionFailure("no column \(name)") }
        return values[i]
    }

    public func text(_ name: String) -> String? {
        if case .text(let s) = self[name] { return s }
        return nil
    }

    public func int(_ name: String) -> Int64? {
        if case .int(let i) = self[name] { return i }
        return nil
    }

    public func blob(_ name: String) -> Data? {
        if case .blob(let d) = self[name] { return d }
        return nil
    }
}

/// The engine's only access to the host database (RFC «Incremental transfer and recovery»: document data, mappings,
/// history and receipt commit in one SQLite transaction). Each host implements it over its own connection so that
/// engine rows commit or roll back together with the host's rows. Must stay in step with SyncSql.kt.
public protocol SyncSQL: AnyObject {
    /// Runs one statement that returns no rows and returns the number of rows it changed.
    @discardableResult
    func execute(_ sql: String, _ args: [SyncSQLValue]) throws -> Int

    /// Runs one statement and returns all of its rows.
    func query(_ sql: String, _ args: [SyncSQLValue]) throws -> [SyncSQLRow]

    /// Runs `body` atomically: inside an open host transaction it nests as a savepoint (joining that transaction);
    /// otherwise it begins a write transaction. A thrown error rolls back exactly the work done by `body`.
    func transaction<T>(_ body: () throws -> T) throws -> T
}

extension SyncSQL {
    @discardableResult
    public func execute(_ sql: String) throws -> Int { try execute(sql, []) }

    public func query(_ sql: String) throws -> [SyncSQLRow] { try query(sql, []) }
}

/// An error reported by SQLite through `SyncSQLiteConnection`.
public struct SyncSQLiteError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The extended result code.
    public let code: Int32
    public let message: String

    public var description: String { "SQLite error \(code): \(message)" }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// `SyncSQL` over a sqlite3 connection that this object opens and owns: used by the engine tests and the fake-adapter
/// peer. Apps implement `SyncSQL` over their own connections instead. Foreign keys are on, as in Libreta, but the
/// engine never relies on them (Lienzo runs with them off). Access is serialized by a recursive lock.
public final class SyncSQLiteConnection: SyncSQL, @unchecked Sendable {
    public let path: String
    private var handle: OpaquePointer?
    private let lock = NSRecursiveLock()
    private var savepoints = 0

    /// Opens (creating if needed) the database at `path`; ":memory:" gives a private in-memory database.
    public init(path: String) throws {
        self.path = path
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open"
            sqlite3_close_v2(handle)
            handle = nil
            throw SyncSQLiteError(code: rc, message: message)
        }
        sqlite3_extended_result_codes(handle, 1)
        sqlite3_busy_timeout(handle, 5000)
        if path != ":memory:" { _ = try query("PRAGMA journal_mode=WAL") }
        try execute("PRAGMA synchronous=FULL")
        try execute("PRAGMA foreign_keys=ON")
    }

    deinit { sqlite3_close_v2(handle) }

    /// True while a transaction is open on this connection, whoever opened it.
    public var inTransaction: Bool {
        lock.lock(); defer { lock.unlock() }
        return sqlite3_get_autocommit(handle) == 0
    }

    private func failure(_ rc: Int32) -> SyncSQLiteError {
        SyncSQLiteError(code: rc, message: handle.map { String(cString: sqlite3_errmsg($0)) } ?? "closed")
    }

    private func withStatement<T>(_ sql: String, _ args: [SyncSQLValue], _ body: (OpaquePointer) throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        var tail: UnsafePointer<CChar>?
        let rc = sql.withCString { sqlite3_prepare_v2(handle, $0, -1, &stmt, &tail) }
        guard rc == SQLITE_OK, let stmt else { throw failure(rc) }
        defer { sqlite3_finalize(stmt) }
        for (i, arg) in args.enumerated() {
            let index = Int32(i + 1)
            let bound: Int32
            switch arg {
            case .null: bound = sqlite3_bind_null(stmt, index)
            case .int(let v): bound = sqlite3_bind_int64(stmt, index, v)
            case .real(let v): bound = sqlite3_bind_double(stmt, index, v)
            case .text(let v):
                // Bound by byte length so that an embedded NUL does not truncate the text.
                let utf8 = Array(v.utf8) + [0]
                bound = utf8.withUnsafeBufferPointer { buf in
                    buf.withMemoryRebound(to: CChar.self) {
                        sqlite3_bind_text(stmt, index, $0.baseAddress, Int32(buf.count - 1), SQLITE_TRANSIENT)
                    }
                }
            case .blob(let v):
                bound = v.withUnsafeBytes { buf in
                    // A zero-length blob must still bind as a blob, not as NULL.
                    sqlite3_bind_blob(stmt, index, buf.baseAddress ?? UnsafeRawPointer(bitPattern: 1), Int32(buf.count),
                                      SQLITE_TRANSIENT)
                }
            }
            guard bound == SQLITE_OK else { throw failure(bound) }
        }
        return try body(stmt)
    }

    @discardableResult
    public func execute(_ sql: String, _ args: [SyncSQLValue]) throws -> Int {
        try withStatement(sql, args) { stmt in
            var rc = sqlite3_step(stmt)
            while rc == SQLITE_ROW { rc = sqlite3_step(stmt) }
            guard rc == SQLITE_DONE else { throw failure(rc) }
            return Int(sqlite3_changes(handle))
        }
    }

    public func query(_ sql: String, _ args: [SyncSQLValue]) throws -> [SyncSQLRow] {
        try withStatement(sql, args) { stmt in
            let count = sqlite3_column_count(stmt)
            let columns = (0..<count).map { String(cString: sqlite3_column_name(stmt, $0)) }
            var rows: [SyncSQLRow] = []
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_DONE { break }
                guard rc == SQLITE_ROW else { throw failure(rc) }
                var values: [SyncSQLValue] = []
                values.reserveCapacity(Int(count))
                for c in 0..<count {
                    switch sqlite3_column_type(stmt, c) {
                    case SQLITE_INTEGER: values.append(.int(sqlite3_column_int64(stmt, c)))
                    case SQLITE_FLOAT: values.append(.real(sqlite3_column_double(stmt, c)))
                    case SQLITE_TEXT:
                        let n = Int(sqlite3_column_bytes(stmt, c))
                        let p = sqlite3_column_text(stmt, c)
                        values.append(.text(p.map { String(decoding: UnsafeBufferPointer(start: $0, count: n), as: UTF8.self) } ?? ""))
                    case SQLITE_BLOB:
                        let n = Int(sqlite3_column_bytes(stmt, c))
                        if n > 0, let p = sqlite3_column_blob(stmt, c) {
                            values.append(.blob(Data(bytes: p, count: n)))
                        } else {
                            values.append(.blob(Data()))
                        }
                    default: values.append(.null)
                    }
                }
                rows.append(SyncSQLRow(columns: columns, values: values))
            }
            return rows
        }
    }

    /// Outside a transaction this begins one with BEGIN IMMEDIATE (so a concurrent writer waits up front); inside any
    /// transaction, including one the caller opened with plain SQL, it nests as a savepoint.
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        if sqlite3_get_autocommit(handle) == 0 {
            savepoints += 1
            let name = "mochila_sync_\(savepoints)"
            defer { savepoints -= 1 }
            try execute("SAVEPOINT \(name)")
            do {
                let result = try body()
                try execute("RELEASE \(name)")
                return result
            } catch {
                _ = try? execute("ROLLBACK TO \(name)")
                _ = try? execute("RELEASE \(name)")
                throw error
            }
        }
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            if sqlite3_get_autocommit(handle) == 0 { _ = try? execute("ROLLBACK") }
            throw error
        }
    }
}
