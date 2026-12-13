import Foundation
import SQLite3

// Thin SQLite wrapper (adapted from the sibling project Lienzo). One connection per `SQLiteDatabase`, serialized by a
// recursive lock; WAL + synchronous=FULL (a committed transaction survives kill -9 and power loss), foreign keys ON.

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// A value bound to or read from SQLite. Public (not SPI) because public types (`String`, `Int`…) conform to
/// `SQLBindable`, which SPI protocols cannot have; the database itself is SPI (A0).
public enum SQLValue: Equatable {
    case null
    case int(Int64)
    case double(Double)
    case text(String)
    case blob(Data)
}

/// Types that can be bound as statement parameters.
public protocol SQLBindable {
    var sqlValue: SQLValue { get }
}

extension String: SQLBindable { public var sqlValue: SQLValue { .text(self) } }
extension Int: SQLBindable { public var sqlValue: SQLValue { .int(Int64(self)) } }
extension Int64: SQLBindable { public var sqlValue: SQLValue { .int(self) } }
extension Double: SQLBindable { public var sqlValue: SQLValue { .double(self) } }
extension Bool: SQLBindable { public var sqlValue: SQLValue { .int(self ? 1 : 0) } }
extension Data: SQLBindable { public var sqlValue: SQLValue { .blob(self) } }
extension SQLValue: SQLBindable { public var sqlValue: SQLValue { self } }
extension Optional: SQLBindable where Wrapped: SQLBindable {
    public var sqlValue: SQLValue { self?.sqlValue ?? .null }
}

/// One result row. Columns are addressable by name (case-sensitive, as written in the query).
@_spi(Lecturas) public struct SQLRow {
    @_spi(Lecturas) public let columns: [String: Int]
    @_spi(Lecturas) public let values: [SQLValue]

    @_spi(Lecturas) public subscript(_ name: String) -> SQLValue {
        guard let i = columns[name] else { return .null }
        return values[i]
    }

    @_spi(Lecturas) public func string(_ name: String) -> String? {
        switch self[name] {
        case .text(let s): return s
        case .int(let i): return String(i)
        case .double(let d): return String(d)
        case .blob(let d): return String(data: d, encoding: .utf8)
        case .null: return nil
        }
    }

    @_spi(Lecturas) public func double(_ name: String) -> Double? {
        switch self[name] {
        case .double(let d): return d
        case .int(let i): return Double(i)
        case .text(let s): return Double(s)
        default: return nil
        }
    }

    @_spi(Lecturas) public func int(_ name: String) -> Int? {
        switch self[name] {
        case .int(let i): return Int(i)
        case .double(let d): return Int(clamping: d)
        case .text(let s): return Int(s)
        default: return nil
        }
    }

    @_spi(Lecturas) public func bool(_ name: String) -> Bool { (int(name) ?? 0) != 0 }

    @_spi(Lecturas) public func int64(_ name: String) -> Int64? {
        switch self[name] {
        case .int(let i): return i
        case .double(let d): return Int64(Int(clamping: d))
        case .text(let s): return Int64(s)
        default: return nil
        }
    }

    @_spi(Lecturas) public func blob(_ name: String) -> Data? {
        if case .blob(let d) = self[name] { return d }
        return nil
    }

    @_spi(Lecturas) public func date(_ name: String) -> Date {
        Date(timeIntervalSince1970: double(name) ?? 0)
    }
}

/// Thin SQLite connection wrapper. Exposed to Lecturas as SPI (docs/SPEC.md «Core additions for Lecturas», A0):
/// `@_spi(Lecturas) import LibretaCore`.
///
/// One instance owns one connection. All access is serialized by a recursive lock so a
/// connection can be shared between threads, and so a transaction body may issue nested
/// queries on the same thread. Separate processes (app + CLI) coordinate through WAL mode,
/// `busy_timeout` and `BEGIN IMMEDIATE` write transactions.
@_spi(Lecturas) public final class SQLiteDatabase: @unchecked Sendable {
    @_spi(Lecturas) public let path: String
    private var handle: OpaquePointer?
    let lock = NSRecursiveLock()
    private var statementCache: [String: OpaquePointer] = [:]
    private(set) var transactionDepth = 0

    @_spi(Lecturas) public init(path: String, busyTimeoutMs: Int32 = 5000) throws {
        self.path = path
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "code \(rc)"
            sqlite3_close_v2(handle)
            handle = nil
            throw LibretaError(.io, "No se puede abrir la base de datos en \(path): \(msg)")
        }
        sqlite3_busy_timeout(handle, busyTimeoutMs)
        sqlite3_extended_result_codes(handle, 1)
        try exec("PRAGMA journal_mode=WAL")
        try exec("PRAGMA synchronous=FULL")
        // On Apple platforms fsync does not flush the drive cache; F_FULLFSYNC does (no-ops elsewhere).
        try exec("PRAGMA fullfsync=ON")
        try exec("PRAGMA checkpoint_fullfsync=ON")
        try exec("PRAGMA foreign_keys=ON")
        // Apple's SQLite keeps up to 20 000 dirty pages (80 MB) of a transaction in memory before spilling them to
        // the WAL; a large import (one transaction) would grow by that much. Spill once the 8 MB cache is full.
        try exec("PRAGMA cache_spill=2000")
    }

    deinit {
        for (_, stmt) in statementCache { sqlite3_finalize(stmt) }
        sqlite3_close_v2(handle)
    }

    private var lastError: String { handle.map { String(cString: sqlite3_errmsg($0)) } ?? "closed" }

    private func error(_ rc: Int32, _ sql: String) -> LibretaError {
        let primary = rc & 0xff
        if primary == SQLITE_BUSY || primary == SQLITE_LOCKED {
            return LibretaError(.database, "La base de datos está ocupada (otro proceso está escribiendo)",
                               hint: "Vuelve a intentarlo")
        }
        return LibretaError(.database, "\(lastError) (code \(rc)) in: \(sql)")
    }

    /// Executes one or more statements without parameters.
    @_spi(Lecturas) public func exec(_ sql: String) throws {
        lock.lock(); defer { lock.unlock() }
        var err: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &err)
        if rc != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? lastError
            sqlite3_free(err)
            if (rc & 0xff) == SQLITE_BUSY {
                throw LibretaError(.database, "La base de datos está ocupada (otro proceso está escribiendo)",
                                  hint: "Vuelve a intentarlo")
            }
            throw LibretaError(.database, "\(msg) in: \(sql)")
        }
    }

    private func prepared(_ sql: String) throws -> OpaquePointer {
        if let stmt = statementCache[sql] {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            return stmt
        }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else { throw error(rc, sql) }
        statementCache[sql] = stmt
        return stmt
    }

    private func bind(_ stmt: OpaquePointer, _ args: [SQLBindable]) {
        for (i, arg) in args.enumerated() {
            let idx = Int32(i + 1)
            switch arg.sqlValue {
            case .null: sqlite3_bind_null(stmt, idx)
            case .int(let v): sqlite3_bind_int64(stmt, idx, v)
            case .double(let v): sqlite3_bind_double(stmt, idx, v)
            case .text(let v): sqlite3_bind_text(stmt, idx, v, -1, SQLITE_TRANSIENT)
            case .blob(let v):
                _ = v.withUnsafeBytes { buf in
                    sqlite3_bind_blob(stmt, idx, buf.baseAddress, Int32(buf.count), SQLITE_TRANSIENT)
                }
            }
        }
    }

    /// Runs a statement that returns no rows. Returns the number of changed rows.
    @discardableResult
    @_spi(Lecturas) public func run(_ sql: String, _ args: [SQLBindable] = []) throws -> Int {
        lock.lock(); defer { lock.unlock() }
        let stmt = try prepared(sql)
        defer { sqlite3_reset(stmt) }
        bind(stmt, args)
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW { rc = sqlite3_step(stmt) }
        guard rc == SQLITE_DONE else { throw error(rc, sql) }
        return Int(sqlite3_changes(handle))
    }

    /// Runs a query and returns all rows.
    @_spi(Lecturas) public func query(_ sql: String, _ args: [SQLBindable] = []) throws -> [SQLRow] {
        lock.lock(); defer { lock.unlock() }
        let stmt = try prepared(sql)
        defer { sqlite3_reset(stmt) }
        bind(stmt, args)
        var rows: [SQLRow] = []
        let count = sqlite3_column_count(stmt)
        var columns: [String: Int] = [:]
        for c in 0..<count {
            columns[String(cString: sqlite3_column_name(stmt, c))] = Int(c)
        }
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw error(rc, sql) }
            var values: [SQLValue] = []
            values.reserveCapacity(Int(count))
            for c in 0..<count {
                switch sqlite3_column_type(stmt, c) {
                case SQLITE_INTEGER: values.append(.int(sqlite3_column_int64(stmt, c)))
                case SQLITE_FLOAT: values.append(.double(sqlite3_column_double(stmt, c)))
                case SQLITE_TEXT: values.append(.text(String(cString: sqlite3_column_text(stmt, c))))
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
            rows.append(SQLRow(columns: columns, values: values))
        }
        return rows
    }

    @_spi(Lecturas) public func queryOne(_ sql: String, _ args: [SQLBindable] = []) throws -> SQLRow? {
        try query(sql, args).first
    }

    @_spi(Lecturas) public func scalarInt(_ sql: String, _ args: [SQLBindable] = []) throws -> Int {
        guard let row = try query(sql, args).first, let v = row.values.first else { return 0 }
        switch v {
        case .int(let i): return Int(i)
        case .double(let d): return Int(clamping: d)
        case .text(let s): return Int(s) ?? 0
        default: return 0
        }
    }

    @_spi(Lecturas) public var isInTransaction: Bool {
        lock.lock(); defer { lock.unlock() }
        return transactionDepth > 0
    }

    /// Runs `body` inside a write transaction. The outermost call uses `BEGIN IMMEDIATE` so
    /// that concurrent writers (other processes) wait on the busy timeout up front instead of
    /// failing mid-transaction; nested calls use savepoints.
    @discardableResult
    @_spi(Lecturas) public func writeTransaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        if transactionDepth > 0 {
            let name = "sp\(transactionDepth)"
            try exec("SAVEPOINT \(name)")
            transactionDepth += 1
            do {
                let result = try body()
                transactionDepth -= 1
                try exec("RELEASE \(name)")
                return result
            } catch {
                transactionDepth -= 1
                try? exec("ROLLBACK TO \(name)")
                try? exec("RELEASE \(name)")
                throw error
            }
        }
        try exec("BEGIN IMMEDIATE")
        transactionDepth = 1
        do {
            let result = try body()
            try exec("COMMIT")
            transactionDepth = 0
            return result
        } catch {
            transactionDepth = 0
            try? exec("ROLLBACK")
            throw error
        }
    }

    /// Runs `body` inside a read transaction for a consistent snapshot across queries.
    @_spi(Lecturas) public func readTransaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        if transactionDepth > 0 { return try body() }
        try exec("BEGIN DEFERRED")
        transactionDepth = 1
        defer {
            transactionDepth = 0
            try? exec("COMMIT")
        }
        return try body()
    }

    @_spi(Lecturas) public var userVersion: Int {
        get { (try? scalarInt("PRAGMA user_version")) ?? 0 }
    }

    @_spi(Lecturas) public func setUserVersion(_ v: Int) throws { try exec("PRAGMA user_version = \(v)") }

    /// `PRAGMA data_version`: changes whenever another connection commits.
    @_spi(Lecturas) public func dataVersion() throws -> Int { try scalarInt("PRAGMA data_version") }

    @_spi(Lecturas) public func integrityCheck() throws -> String {
        try query("PRAGMA integrity_check").first?.string("integrity_check") ?? "unknown"
    }
}

extension Int {
    /// Converts a double without trapping: NaN -> 0, values beyond the Int range are clamped.
    init(clamping d: Double) {
        if d.isNaN { self = 0 } else if d >= 9.2e18 { self = .max } else if d <= -9.2e18 { self = .min } else { self = Int(d) }
    }
}
