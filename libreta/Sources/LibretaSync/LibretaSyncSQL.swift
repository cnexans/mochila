import Foundation
@_spi(Lecturas) @_spi(Sync) import LibretaCore
import MochilaSyncCore

/// `SyncSQL` over the library's own connection (RFC «Incremental transfer and recovery»): `transaction` is a
/// `LibretaStore.write`, so it nests as a savepoint inside an open write and the engine's mappings, history and receipt
/// commit or roll back with the adapter's rows. Kotlin twin: `LibretaSyncSql`.
public final class LibretaSyncSQL: SyncSQL {
    public let store: LibretaStore
    private var db: SQLiteDatabase { store.syncDatabase }

    public init(store: LibretaStore) { self.store = store }

    private static func bind(_ args: [SyncSQLValue]) -> [SQLBindable] {
        args.map { v -> SQLValue in
            switch v {
            case .null: return .null
            case .int(let i): return .int(i)
            case .real(let d): return .double(d)
            case .text(let s): return .text(s)
            case .blob(let b): return .blob(b)
            }
        }
    }

    @discardableResult
    public func execute(_ sql: String, _ args: [SyncSQLValue]) throws -> Int {
        try db.run(sql, Self.bind(args))
    }

    public func query(_ sql: String, _ args: [SyncSQLValue]) throws -> [SyncSQLRow] {
        try db.query(sql, Self.bind(args)).map { row in
            let ordered = row.columns.sorted { $0.value < $1.value }
            return SyncSQLRow(columns: ordered.map(\.key), values: ordered.map { _, i in
                switch row.values[i] {
                case .null: return .null
                case .int(let v): return .int(v)
                case .double(let v): return .real(v)
                case .text(let v): return .text(v)
                case .blob(let v): return .blob(v)
                }
            })
        }
    }

    public func transaction<T>(_ body: () throws -> T) throws -> T {
        var original: Error?
        do {
            return try store.write {
                do { return try body() } catch {
                    original = error
                    throw error
                }
            }
        } catch {
            throw original ?? error
        }
    }
}
