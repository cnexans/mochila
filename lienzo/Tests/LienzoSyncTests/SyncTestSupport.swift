import Foundation
import LienzoCore
import LienzoSync
import MochilaSyncCore
import XCTest

/// Shared fixtures in lienzo/conformance/sync (also loaded by the Kotlin `sync` module tests).
enum SyncFixtures {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("conformance/sync")

    static var recording: Bool { ProcessInfo.processInfo.environment["LIENZO_SYNC_RECORD"] == "1" }

    static func load(_ name: String) throws -> JSONValue {
        try LienzoJSON.decoder.decode(JSONValue.self, from: Data(contentsOf: root.appendingPathComponent(name)))
    }

    static func sql(_ v: JSONValue) -> LienzoSQLValue {
        switch v {
        case .null: return .null
        case .bool(let b): return .int(b ? 1 : 0)
        case .number(let n): return .double(n)
        case .string(let s): return .text(s)
        default: return .text(v.description)
        }
    }

    /// Inserts the fixture's native rows, asset files and ID map into an enabled library, exactly as stored.
    static func seed(_ fixture: JSONValue, into store: LienzoStore, ids: LienzoSyncIDs) throws {
        try store.syncTransaction {
            for (table, key) in [("boards", "boards"), ("items", "items"), ("connections", "connections")] {
                for row in fixture[key]?.arrayValue ?? [] {
                    let o = row.objectValue ?? [:]
                    let cols = o.keys.sorted()
                    try store.syncExecute("INSERT INTO \(table) (\(cols.joined(separator: ", "))) VALUES (\(cols.map { _ in "?" }.joined(separator: ", ")))",
                                          cols.map { sql(o[$0]!) })
                }
            }
            for a in fixture["assets"]?.arrayValue ?? [] {
                var o = a.objectValue ?? [:]
                let data = Data(base64Encoded: o.removeValue(forKey: "base64")?.stringValue ?? "")!
                try FileManager.default.createDirectory(at: store.assetURL("x").deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: store.assetURL(o["id"]!.stringValue!))
                let cols = o.keys.sorted()
                try store.syncExecute("INSERT INTO assets (\(cols.joined(separator: ", "))) VALUES (\(cols.map { _ in "?" }.joined(separator: ", ")))",
                                      cols.map { sql(o[$0]!) })
            }
            for m in fixture["ids"]?.arrayValue ?? [] {
                try ids.map(LienzoSyncIDs.Kind(rawValue: m["kind"]!.stringValue!)!, local: m["local"]!.stringValue!,
                            logical: WireUUID(m["logical"]!.stringValue!)!)
            }
        }
    }

    /// The export described by the fixture's `export` block.
    static func export(_ fixture: JSONValue, adapter: LienzoSyncAdapter) throws -> SyncExportedRevision {
        let e = fixture["export"]!
        func u(_ v: JSONValue?) -> WireUUID { WireUUID(v!.stringValue!)! }
        return try adapter.export(doc: u(e["doc"]), rev: u(e["rev"]), parents: (e["parents"]?.arrayValue ?? []).map { u($0) },
                                  author: u(e["author"]), visibility: SyncVisibility(documents: Set((e["visible"]?.arrayValue ?? []).map { u($0) })))
    }

    /// `{digest, manifest, records:[{hash, id, payload, type}]}` with payloads as UTF-8 strings.
    static func summary(_ r: SyncExportedRevision) -> JSONValue {
        let records = r.manifest.records.map { d -> JSONValue in
            .object(["id": .string(d.id.string), "type": .string(d.type), "hash": .string(d.hash.string),
                     "payload": .string(String(decoding: r.records[d.hash] ?? Data(), as: UTF8.self))])
        }
        return .object(["digest": .string(r.digest.string), "manifest": .string(String(decoding: r.manifestBytes, as: UTF8.self)),
                        "records": .array(records)])
    }

    static func check(_ actual: JSONValue, against name: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let url = root.appendingPathComponent(name)
        if recording {
            let data = try LienzoJSON.prettyEncoder.encode(actual)
            try (data + Data("\n".utf8)).write(to: url)
            return
        }
        let expected = try LienzoJSON.decoder.decode(JSONValue.self, from: Data(contentsOf: url))
        XCTAssertEqual(actual, expected, "\(name) differs (LIENZO_SYNC_RECORD=1 re-records; review the diff)", file: file, line: line)
    }
}

class LienzoSyncTestCase: XCTestCase {
    var home: URL!
    var store: LienzoStore!
    var adapter: LienzoSyncAdapter!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("lienzo-sync-\(UUID().uuidString)")
        store = try LienzoStore(home: home)
        store.postsNotifications = false
        adapter = LienzoSyncAdapter(store: store)
        try adapter.enable()
    }

    override func tearDownWithError() throws {
        store = nil
        adapter = nil
        try? FileManager.default.removeItem(at: home)
    }
}
