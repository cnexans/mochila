import Foundation
@_spi(Lecturas) import LibretaCore

/// One Lecturas library (`LECTURAS_HOME`): the database, the stored books, covers and the notes store.
///
/// Thread-safe: the connection is serialized by LibretaCore's wrapper; writes are `BEGIN IMMEDIATE` transactions,
/// so the app and the CLI can write the same library (WAL, busy timeout). Open one `Library` per process and share it.
public final class Library: @unchecked Sendable {
    public let location: LecturasLocation
    public let clock: LibretaClock
    let db: SQLiteDatabase
    private let notesLock = NSLock()
    private var notes: LibretaStore?

    /// Opens (creating it when missing) the library at `location` and runs the migrations. `maintenance` removes
    /// `tmp/` entries older than a day (what an app launch and every CLI command do).
    public init(location: LecturasLocation = .resolve(), clock: LibretaClock = .system, maintenance: Bool = true) throws {
        self.location = location
        self.clock = clock
        try location.ensureExists()
        db = try SQLiteDatabase(path: location.databaseURL.path)
        try SchemaMigrator.migrate(db, migrations: LecturasSchema.migrations, newer: { v in
            LibretaError(.invalid, "La biblioteca es de una versión más nueva de Lecturas (esquema \(v))", hint: "Actualizá Lecturas")
        })
        if maintenance { cleanTemporaryFiles() }
    }

    public convenience init(home: URL, clock: LibretaClock = .system, maintenance: Bool = true) throws {
        try self.init(location: LecturasLocation(root: home), clock: clock, maintenance: maintenance)
    }

    func now() -> Int64 { clock.now() }

    /// Schema version of the open database.
    public var schemaVersion: Int { db.userVersion }

    /// Runs `body` in one write transaction (`BEGIN IMMEDIATE`; nested calls are savepoints).
    @discardableResult
    func write<T>(_ body: () throws -> T) throws -> T { try db.writeTransaction(body) }

    /// Runs `body` in one read transaction (a consistent snapshot).
    func read<T>(_ body: () throws -> T) throws -> T { try db.readTransaction(body) }

    /// `PRAGMA data_version`: changes when another process commits (apps poll it to reload).
    public func dataVersion() throws -> Int { try db.dataVersion() }

    /// `PRAGMA integrity_check` («ok» when healthy).
    public func integrityCheck() throws -> String { try db.integrityCheck() }

    /// `PRAGMA foreign_key_check` rows as «table → parent».
    public func foreignKeyCheck() throws -> [String] {
        try db.query("PRAGMA foreign_key_check").map { "\($0.string("table") ?? "?") → \($0.string("parent") ?? "?")" }
    }

    /// The notes store (`notes/`, a LibretaCore library), opened on first use with the same clock. Notes/ uses it.
    public func notesStore() throws -> LibretaStore {
        notesLock.lock(); defer { notesLock.unlock() }
        if let notes { return notes }
        let store = try LibretaStore(home: location.notesURL, clock: clock)
        notes = store
        return store
    }

    /// Removes entries of `tmp/` (except `tmp/outbox/` itself, whose files follow the same rule) last modified more
    /// than a day ago. Never fails: leftovers stay for the next launch.
    public func cleanTemporaryFiles(olderThan age: TimeInterval = 86_400) {
        let fm = FileManager.default
        let limit = Date().addingTimeInterval(-age)
        func sweep(_ dir: URL) {
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
            for item in items {
                if item.standardizedFileURL == location.outboxURL.standardizedFileURL { sweep(item); continue }
                let date = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                if date < limit { try? fm.removeItem(at: item) }
            }
        }
        sweep(location.tmpURL)
    }
}
