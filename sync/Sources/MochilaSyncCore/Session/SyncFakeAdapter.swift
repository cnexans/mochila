import Foundation

/// A small app adapter for engine tests, transcripts and the interop peers (app "fake"). Documents live in `fake_*`
/// tables on the same connection as the engine store, so apply commits atomically with receipts. A document is a
/// root record (`fake.root.v1`: id, library, title) plus notes (`fake.note.v1`: id, text) and images
/// (`fake.image.v1`: id, asset, with the PNG bytes as a separate asset). Payloads are canonical JSON, so Swift and
/// Kotlin export identical manifests. Kotlin twin: `SyncFakeAdapter`.
public final class SyncFakeAdapter: SyncAdapter {
    public static let allTypes = ["fake.image.v1", "fake.note.v1", "fake.root.v1"]

    public let sql: SyncSQL
    public let library: WireUUID
    public let app = "fake"
    public var adapterVersion = 1
    public var supportedTypes: [String]
    /// Throws from inside `apply`, as a crash before commit would.
    public var failApply = false
    /// Tests: write the whole revision, then decline with this outcome instead of `.applied` (the engine must roll back).
    public var declineAfterWriting: SyncApplyOutcome?
    /// Tests: other documents a deletion of the key also affects (a container's subtree).
    public var deleteAffects: [WireUUID: [WireUUID]] = [:]
    /// Tests: leave deleted documents out of `documents(in:)`, as an adapter that lists only live documents does.
    public var hideDeleted = false
    /// Tests: applying the key also changes these documents as a side effect (a Lienzo parent losing a child's card).
    /// The side effect is written as the app's own sync write (dirty = exported), so the adapter's own stale check
    /// cannot see a local edit underneath it; only the engine's side-effect bookkeeping can.
    public var applyTouches: [WireUUID: [WireUUID]] = [:]

    public init(sql: SyncSQL, library: WireUUID, supportedTypes: [String] = SyncFakeAdapter.allTypes) throws {
        self.sql = sql
        self.library = library
        self.supportedTypes = supportedTypes
        try sql.execute("CREATE TABLE IF NOT EXISTS fake_docs (doc TEXT PRIMARY KEY, library TEXT NOT NULL, title TEXT NOT NULL, deleted INTEGER NOT NULL, dirty INTEGER NOT NULL, exported INTEGER NOT NULL)")
        try sql.execute("CREATE TABLE IF NOT EXISTS fake_records (doc TEXT NOT NULL, id TEXT NOT NULL, type TEXT NOT NULL, hash TEXT NOT NULL, payload BLOB NOT NULL, asset TEXT, PRIMARY KEY (doc, id))")
        try sql.execute("CREATE TABLE IF NOT EXISTS fake_assets (hash TEXT PRIMARY KEY, bytes BLOB NOT NULL)")
        try sql.execute("CREATE TABLE IF NOT EXISTS fake_meta (k TEXT PRIMARY KEY, v INTEGER NOT NULL)")
        try sql.execute("CREATE TABLE IF NOT EXISTS fake_applied (doc TEXT NOT NULL, rev TEXT NOT NULL, n INTEGER NOT NULL, PRIMARY KEY (doc, rev))")
        try sql.execute("INSERT OR IGNORE INTO fake_meta (k, v) VALUES ('generation', 0)")
    }

    // MARK: Local edits (tests)

    private func bump() throws -> Int64 {
        try sql.execute("UPDATE fake_meta SET v = v + 1 WHERE k = 'generation'")
        return try generation()
    }

    private func touch(_ doc: WireUUID) throws {
        let g = try bump()
        try sql.execute("UPDATE fake_docs SET dirty = ? WHERE doc = ?", [.int(g), .text(doc.string)])
    }

    static func payload(_ members: [(String, SyncJSON)]) -> Data {
        // Canonical encoding cannot fail for these unique keys.
        (try? CanonicalJSON.encode(.object(members.map { SyncJSONMember($0.0, $0.1) }))) ?? Data()
    }

    private func putRecord(doc: WireUUID, id: WireUUID, type: String, payload: Data, asset: SHA256Hex?) throws {
        try sql.execute("INSERT OR REPLACE INTO fake_records (doc, id, type, hash, payload, asset) VALUES (?, ?, ?, ?, ?, ?)",
                        [.text(doc.string), .text(id.string), .text(type), .text(SHA256Hex.digest(of: payload).string),
                         .blob(payload), asset.map { .text($0.string) } ?? .null])
    }

    public func createDoc(_ doc: WireUUID, title: String) throws {
        try sql.transaction {
            try sql.execute("INSERT INTO fake_docs (doc, library, title, deleted, dirty, exported) VALUES (?, ?, ?, 0, 0, 0)",
                            [.text(doc.string), .text(library.string), .text(title)])
            try putRecord(doc: doc, id: doc, type: "fake.root.v1",
                          payload: Self.payload([("id", .string(doc.string)), ("library", .string(library.string)),
                                                 ("title", .string(title))]), asset: nil)
            try touch(doc)
        }
    }

    public func setNote(_ doc: WireUUID, note: WireUUID, text: String) throws {
        try sql.transaction {
            try putRecord(doc: doc, id: note, type: "fake.note.v1",
                          payload: Self.payload([("id", .string(note.string)), ("text", .string(text))]), asset: nil)
            try touch(doc)
        }
    }

    public func addImage(_ doc: WireUUID, image: WireUUID, bytes: Data) throws {
        try sql.transaction {
            let hash = SHA256Hex.digest(of: bytes)
            try sql.execute("INSERT OR IGNORE INTO fake_assets (hash, bytes) VALUES (?, ?)", [.text(hash.string), .blob(bytes)])
            try putRecord(doc: doc, id: image, type: "fake.image.v1",
                          payload: Self.payload([("asset", .string(hash.string)), ("id", .string(image.string))]), asset: hash)
            try touch(doc)
        }
    }

    /// A confirmed duplicate link: the document takes the remote logical ID (its root record follows).
    public func relink(doc: WireUUID, to remote: WireUUID) throws {
        try sql.transaction {
            guard let row = try sql.query("SELECT title FROM fake_docs WHERE doc = ? AND deleted = 0", [.text(doc.string)]).first,
                  try sql.query("SELECT doc FROM fake_docs WHERE doc = ?", [.text(remote.string)]).isEmpty else {
                throw SyncAdapterError(.invalidObject, "relink")
            }
            try sql.execute("UPDATE fake_docs SET doc = ? WHERE doc = ?", [.text(remote.string), .text(doc.string)])
            try sql.execute("DELETE FROM fake_records WHERE doc = ? AND id = ?", [.text(doc.string), .text(doc.string)])
            try sql.execute("UPDATE fake_records SET doc = ? WHERE doc = ?", [.text(remote.string), .text(doc.string)])
            try putRecord(doc: remote, id: remote, type: "fake.root.v1",
                          payload: Self.payload([("id", .string(remote.string)), ("library", .string(library.string)),
                                                 ("title", .string(row.text("title") ?? ""))]), asset: nil)
            try touch(remote)
        }
    }

    public func deleteDoc(_ doc: WireUUID) throws {
        try sql.transaction {
            try sql.execute("DELETE FROM fake_records WHERE doc = ?", [.text(doc.string)])
            try sql.execute("UPDATE fake_docs SET deleted = 1 WHERE doc = ?", [.text(doc.string)])
            try touch(doc)
        }
    }

    /// The document's records as "type id payload" lines, sorted; "deleted" for a deletion; nil when unknown.
    public func snapshot(_ doc: WireUUID) throws -> [String]? {
        guard let row = try sql.query("SELECT deleted FROM fake_docs WHERE doc = ?", [.text(doc.string)]).first else { return nil }
        if row.int("deleted") == 1 { return ["deleted"] }
        return try sql.query("SELECT id, type, payload FROM fake_records WHERE doc = ? ORDER BY id", [.text(doc.string)]).map {
            "\($0.text("type") ?? "") \($0.text("id") ?? "") \(String(decoding: $0.blob("payload") ?? Data(), as: UTF8.self))"
        }
    }

    public func allDocs() throws -> [WireUUID] {
        try sql.query("SELECT doc FROM fake_docs ORDER BY doc").compactMap { $0.text("doc").flatMap(WireUUID.init) }
    }

    public func applyCount(doc: WireUUID, rev: WireUUID) throws -> Int {
        Int(try sql.query("SELECT n FROM fake_applied WHERE doc = ? AND rev = ?", [.text(doc.string), .text(rev.string)])
            .first?.int("n") ?? 0)
    }

    public func totalApplies() throws -> Int {
        Int(try sql.query("SELECT COALESCE(SUM(n), 0) AS n FROM fake_applied").first?.int("n") ?? 0)
    }

    // MARK: Selection

    /// Sizes the selection reports per document (tests of the space check before approval); 0 when absent.
    public var rootBytes: [WireUUID: Int] = [:]
    /// Documents reported as folders that are documents too (a Lienzo board with sub-boards), for the device page.
    public var containerDocuments: Set<WireUUID> = []

    public func roots() throws -> [SyncRoot] {
        var out = [SyncRoot(id: library, kind: .library, title: "Biblioteca", parent: nil, bytes: 0)]
        for row in try sql.query("SELECT doc, title FROM fake_docs WHERE deleted = 0 ORDER BY doc") {
            guard let id = row.text("doc").flatMap(WireUUID.init) else { continue }
            let container = containerDocuments.contains(id)
            out.append(SyncRoot(id: id, kind: container ? .folder : .document, title: row.text("title") ?? "", parent: library,
                                bytes: rootBytes[id] ?? 0, containerDocument: container))
        }
        return out
    }

    public func documents(in roots: [SyncMessage.SubscribeRoot]) throws -> [WireUUID] {
        let ids = Set(roots.map(\.id))
        let recursive = Set(roots.filter(\.recursive).map(\.id))
        let filter = hideDeleted ? " WHERE deleted = 0" : ""
        return try sql.query("SELECT doc, library FROM fake_docs\(filter) ORDER BY doc").compactMap { row in
            guard let doc = row.text("doc").flatMap(WireUUID.init), let lib = row.text("library").flatMap(WireUUID.init) else {
                return nil
            }
            return ids.contains(doc) || recursive.contains(lib) ? doc : nil
        }
    }

    public func title(doc: WireUUID) throws -> String? {
        try sql.query("SELECT title FROM fake_docs WHERE doc = ?", [.text(doc.string)]).first?.text("title")
    }

    // MARK: Change feed

    public func generation() throws -> Int64 {
        try sql.query("SELECT v FROM fake_meta WHERE k = 'generation'").first?.int("v") ?? 0
    }

    public func changes(since generation: Int64) throws -> SyncChangeFeed {
        let g = try self.generation()
        let docs = try sql.query("SELECT doc FROM fake_docs WHERE dirty > ? ORDER BY doc", [.int(generation)])
            .compactMap { $0.text("doc").flatMap(WireUUID.init) }
        return SyncChangeFeed(generation: g, documents: docs)
    }

    // MARK: Export

    public func export(doc: WireUUID, rev: WireUUID, parents: [WireUUID], author: WireUUID,
                       visibility: SyncVisibility) throws -> SyncExportedRevision {
        guard let row = try sql.query("SELECT deleted FROM fake_docs WHERE doc = ?", [.text(doc.string)]).first else {
            throw SyncAdapterError(.invalidObject, "doc")
        }
        try sql.execute("UPDATE fake_docs SET exported = dirty WHERE doc = ?", [.text(doc.string)])
        let manifest: SyncManifest
        var payloads: [SHA256Hex: Data] = [:]
        if row.int("deleted") == 1 {
            manifest = SyncManifest(adapter: adapterVersion, app: app, doc: doc, rev: rev, author: author, parents: parents,
                                    kind: .delete, root: nil, records: [], affected: Array(Set([doc] + (deleteAffects[doc] ?? []))).sorted(),
                                    group: nil)
        } else {
            var records: [SyncRecordDescriptor] = []
            for r in try sql.query("SELECT id, type, hash, payload, asset FROM fake_records WHERE doc = ? ORDER BY id",
                                   [.text(doc.string)]) {
                guard let id = r.text("id").flatMap(WireUUID.init), let type = r.text("type"),
                      let hash = r.text("hash").flatMap(SHA256Hex.init), let payload = r.blob("payload") else { continue }
                var assets: [SyncAssetRef] = []
                if let a = r.text("asset").flatMap(SHA256Hex.init),
                   let bytes = try sql.query("SELECT length(bytes) AS n FROM fake_assets WHERE hash = ?", [.text(a.string)])
                    .first?.int("n") {
                    assets.append(SyncAssetRef(hash: a, bytes: Int(bytes), mime: "image/png"))
                }
                records.append(SyncRecordDescriptor(id: id, type: type, hash: hash, bytes: payload.count, refs: [], assets: assets))
                payloads[hash] = payload
            }
            records.sort { $0.id < $1.id }
            manifest = SyncManifest(adapter: adapterVersion, app: app, doc: doc, rev: rev, author: author, parents: parents,
                                    kind: .update, root: doc, records: records, affected: [], group: nil)
        }
        return SyncExportedRevision(manifest: manifest, manifestBytes: try SyncManifestCodec.encode(manifest), records: payloads)
    }

    private func held(_ hash: SHA256Hex) throws -> Data? {
        if let p = try sql.query("SELECT payload FROM fake_records WHERE hash = ? LIMIT 1", [.text(hash.string)]).first?.blob("payload") {
            return p
        }
        return try sql.query("SELECT bytes FROM fake_assets WHERE hash = ?", [.text(hash.string)]).first?.blob("bytes")
    }

    public func readObject(_ hash: SHA256Hex, offset: Int, length: Int) throws -> Data {
        guard let data = try held(hash), offset <= data.count else { throw SyncAdapterError(.invalidObject, "object") }
        return data.subdata(in: offset..<min(data.count, offset + length))
    }

    public func holds(_ hash: SHA256Hex) throws -> Bool { try held(hash) != nil }

    // MARK: Apply

    public func estimateApply(_ manifest: SyncManifest) throws -> SyncApplyCost { .zero }

    private func object(_ hash: SHA256Hex, _ staging: SyncStaging) throws -> Data {
        if staging.contains(hash) { return try staging.data(hash) }
        guard let d = try held(hash) else { throw SyncAdapterError(.invalidObject, "object") }
        return d
    }

    public func validate(_ revision: SyncStagedRevision) throws {
        let m = revision.manifest
        guard m.kind == .update || m.kind == .delete else { throw SyncAdapterError(.unsupportedType, "manifest.kind") }
        for (i, record) in m.records.enumerated() {
            guard supportedTypes.contains(record.type) else { throw SyncAdapterError(.unsupportedType, "records[\(i)].type") }
            let data = try object(record.hash, revision.staging)
            guard case .object(let members) = try StrictJSON.parse(data),
                  members.first(where: { $0.key == "id" })?.value == .string(record.id.string) else {
                throw SyncAdapterError(.invalidObject, "records[\(i)]")
            }
            if record.type == "fake.root.v1" && record.id != m.doc { throw SyncAdapterError(.invalidObject, "records[\(i)].id") }
            for asset in record.assets { _ = try object(asset.hash, revision.staging) }
        }
    }

    public func apply(_ revision: SyncStagedRevision, expectedHead: WireUUID?) throws -> SyncApplyOutcome {
        let m = revision.manifest
        let d = SyncSQLValue.text(m.doc.string)
        if let row = try sql.query("SELECT dirty, exported FROM fake_docs WHERE doc = ?", [d]).first,
           (row.int("dirty") ?? 0) > (row.int("exported") ?? 0) {
            return .staleBase
        }
        var payloads: [(SyncRecordDescriptor, Data)] = []
        for record in m.records { payloads.append((record, try object(record.hash, revision.staging))) }
        var assets: [(SHA256Hex, Data)] = []
        for record in m.records { for a in record.assets { assets.append((a.hash, try object(a.hash, revision.staging))) } }
        if failApply { throw SyncAdapterError(.invalidObject, "simulated crash") }
        try sql.execute("DELETE FROM fake_records WHERE doc = ?", [d])
        var title = "", lib = library.string
        for (record, data) in payloads {
            try putRecord(doc: m.doc, id: record.id, type: record.type, payload: data, asset: record.assets.first?.hash)
            if record.type == "fake.root.v1", case .object(let members) = try StrictJSON.parse(data) {
                if case .string(let t)? = members.first(where: { $0.key == "title" })?.value { title = t }
                if case .string(let l)? = members.first(where: { $0.key == "library" })?.value { lib = l }
            }
        }
        for (hash, bytes) in assets {
            try sql.execute("INSERT OR IGNORE INTO fake_assets (hash, bytes) VALUES (?, ?)", [.text(hash.string), .blob(bytes)])
        }
        let g = try bump()
        let deleted: Int64 = m.kind == .delete ? 1 : 0
        if try sql.query("SELECT 1 AS x FROM fake_docs WHERE doc = ?", [d]).isEmpty {
            try sql.execute("INSERT INTO fake_docs (doc, library, title, deleted, dirty, exported) VALUES (?, ?, ?, ?, ?, ?)",
                            [d, .text(lib), .text(title), .int(deleted), .int(g), .int(g)])
        } else if deleted == 1 {
            try sql.execute("UPDATE fake_docs SET deleted = 1, dirty = ?, exported = ? WHERE doc = ?", [.int(g), .int(g), d])
        } else {
            try sql.execute("UPDATE fake_docs SET title = ?, library = ?, deleted = 0, dirty = ?, exported = ? WHERE doc = ?",
                            [.text(title), .text(lib), .int(g), .int(g), d])
        }
        try sql.execute("INSERT INTO fake_applied (doc, rev, n) VALUES (?, ?, 1) ON CONFLICT (doc, rev) DO UPDATE SET n = n + 1",
                        [d, .text(m.rev.string)])
        for other in applyTouches[m.doc] ?? [] {
            let g = try bump()
            try sql.execute("UPDATE fake_docs SET dirty = ?, exported = ? WHERE doc = ?", [.int(g), .int(g), .text(other.string)])
        }
        return declineAfterWriting ?? .applied
    }

    // MARK: Review and trash (M25 and later)

    /// The fake keeps no review payloads: the ledger's manifest and revision are its whole review input.
    public func storeReviewInput(_ revision: SyncStagedRevision, review: SyncReviewRecord) throws {}

    public func reviewPreview(_ review: SyncReviewRecord) throws -> SyncReviewPreview {
        SyncReviewPreview(title: try title(doc: review.doc) ?? "", localSummary: "", remoteSummary: "")
    }

    /// Keeps the local document as it is (the fake stores no review inputs).
    public func resolve(_ review: SyncReviewRecord, choice: SyncReviewChoice, fork: WireUUID?) throws {}

    /// Brings a deleted document back to the library with its root record (title and library are kept in
    /// `fake_docs`; the fake keeps no note payloads after a deletion).
    public func restore(doc: WireUUID) throws {
        guard let row = try sql.query("SELECT title, library FROM fake_docs WHERE doc = ?", [.text(doc.string)]).first else {
            throw SyncAdapterError(.invalidObject, "restore.doc")
        }
        try sql.execute("UPDATE fake_docs SET deleted = 0 WHERE doc = ?", [.text(doc.string)])
        try putRecord(doc: doc, id: doc, type: "fake.root.v1",
                      payload: Self.payload([("id", .string(doc.string)), ("library", .string(row.text("library") ?? "")),
                                             ("title", .string(row.text("title") ?? ""))]), asset: nil)
        try touch(doc)
    }
    public func purge(doc: WireUUID) throws {}
}
