import XCTest
import Foundation
@_spi(Lecturas) @testable import LibretaCore

/// Runs the shared conformance corpus (`conformance/`, see conformance/README.md) against LibretaCore.
///
/// The Kotlin core runs the same corpus with its own runner, so every behavior pinned here must stay identical on
/// both platforms. Inputs are hand-written (`*.json`); expected outputs live next to them (`*.expected.json`) and are
/// recorded from LibretaCore with `LIBRETA_CONFORMANCE_RECORD=1 swift test --filter ConformanceTests` (review the
/// diff before committing). Recording also (re)creates the generated fixtures (`archives/basic.libreta`) and the
/// asset files when they are missing.
///
/// Pure functions dispatch by name prefix to `StoragePure` (this file's owner), `InkConformance` and
/// `RenderConformance`, `HandwritingConformance` (one file per part of the core, so parts never edit the same file).
final class ConformanceTests: XCTestCase {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("conformance", isDirectory: true)

    static var recording: Bool { ProcessInfo.processInfo.environment["LIBRETA_CONFORMANCE_RECORD"] == "1" }

    override class func setUp() {
        super.setUp()
        if recording { try? ConformanceFixtures.generateIfMissing(root: root) }
    }

    // MARK: Tests

    func testPureFunctions() throws {
        let files = try fixtures(in: "pure")
        XCTAssertFalse(files.isEmpty, "no pure fixtures in \(Self.root.path)")
        for file in files {
            let input = try load(file)
            guard let cases = input["cases"]?.arrayValue else { XCTFail("\(file.lastPathComponent): no cases"); continue }
            var outputs: [JSONValue] = []
            for (index, c) in cases.enumerated() {
                let fn = c["fn"]?.stringValue ?? ""
                let out: JSONValue
                do {
                    out = try Self.runPure(fn, c["in"] ?? .null)
                } catch let e as LibretaError {
                    out = Self.errorJSON(e)
                } catch {
                    XCTFail("\(file.lastPathComponent) case #\(index) (\(fn)): \(error)")
                    out = .null
                }
                outputs.append(.object(["fn": .string(fn), "out": out]))
            }
            try check(file: file, actual: .object(["results": .array(outputs)]))
        }
    }

    static func runPure(_ fn: String, _ input: JSONValue) throws -> JSONValue {
        if let v = try StoragePure.run(fn, input, root: root) { return v }
        if let v = try InkConformance.run(fn, input, root: root) { return v }
        if let v = try RenderConformance.run(fn, input, root: root) { return v }
        if let v = try HandwritingConformance.run(fn, input, root: root) { return v }
        throw LibretaError(.invalid, "conformance: unknown fn \(fn)")
    }

    func testSchema() throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let store = try LibretaStore(home: home)
        try check(file: Self.root.appendingPathComponent("schema.json"), actual: try Self.schemaDump(store), expectedOnly: true)
    }

    func testScenarios() throws {
        let files = try fixtures(in: "scenarios")
        XCTAssertFalse(files.isEmpty, "no scenarios")
        for file in files {
            let input = try load(file)
            let home = try tempHome()
            defer { try? FileManager.default.removeItem(at: home) }
            let run = try ScenarioRun(home: home, root: Self.root)
            var outputs: [JSONValue] = []
            for (index, step) in (input["steps"]?.arrayValue ?? []).enumerated() {
                let out = run.step(step)
                outputs.append(.object(["step": .int(index), "do": step["do"] ?? .null, "out": out]))
            }
            XCTAssertEqual(try run.store.integrityCheck(), "ok", file.lastPathComponent)
            XCTAssertEqual(try run.store.foreignKeyCheck(), [], file.lastPathComponent)
            try check(file: file, actual: run.normalize(.object(["steps": .array(outputs)])))
        }
    }

    // MARK: Harness

    static func errorJSON(_ e: LibretaError) -> JSONValue {
        var o: [String: JSONValue] = ["code": .string(e.code.rawValue), "message": .string(e.message)]
        if let h = e.hint { o["hint"] = .string(h) }
        return .object(["error": .object(o)])
    }

    /// `schema.json`: user_version, the schema objects (shadow tables of FTS5 excluded: they belong to SQLite) and
    /// every table's columns.
    static func schemaDump(_ store: LibretaStore) throws -> JSONValue {
        let objects = try store.db.query("""
            SELECT type, name, tbl_name, sql FROM sqlite_master
            WHERE name NOT LIKE 'sqlite_%' AND name NOT LIKE 'search_fts_%' ORDER BY name
            """).map { r -> JSONValue in
            .object(["type": .string(r.string("type") ?? ""), "name": .string(r.string("name") ?? ""),
                     "table": .string(r.string("tbl_name") ?? ""), "sql": r.string("sql").map(JSONValue.string) ?? .null])
        }
        var columns: [String: JSONValue] = [:]
        for t in ["folders", "notebooks", "pages", "elements", "assets", "operations", "search_docs"] {
            columns[t] = .array(try store.db.query("PRAGMA table_info(\(t))").map { r in
                .object(["name": .string(r.string("name") ?? ""), "type": .string(r.string("type") ?? ""),
                         "notnull": .int(r.int("notnull") ?? 0), "pk": .int(r.int("pk") ?? 0),
                         "default": r.string("dflt_value").map(JSONValue.string) ?? .null])
            })
        }
        return .object(["userVersion": .int(store.schemaVersion), "objects": .array(objects), "columns": .object(columns)])
    }

    func fixtures(in dir: String) throws -> [URL] {
        let url = Self.root.appendingPathComponent(dir, isDirectory: true)
        return try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasSuffix(".expected.json") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func load(_ url: URL) throws -> JSONValue { try JSONValue.parse(Data(contentsOf: url)) }

    func tempHome() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("libreta-conformance-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Compares `actual` with `<file>.expected.json` (or `file` itself when `expectedOnly`), or writes it when recording.
    func check(file: URL, actual: JSONValue, expectedOnly: Bool = false) throws {
        let expectedURL = expectedOnly ? file : file.deletingPathExtension().appendingPathExtension("expected.json")
        if Self.recording {
            try (PrettyJSON.string(actual) + "\n").write(to: expectedURL, atomically: true, encoding: .utf8)
            return
        }
        guard FileManager.default.fileExists(atPath: expectedURL.path) else {
            XCTFail("missing \(expectedURL.lastPathComponent): run LIBRETA_CONFORMANCE_RECORD=1 swift test --filter ConformanceTests")
            return
        }
        var failures: [String] = []
        JSONDiff.compare(try load(expectedURL), actual, path: "$", into: &failures)
        for f in failures.prefix(20) { XCTFail("\(file.lastPathComponent): \(f)") }
    }
}

/// Exact structural comparison (numbers compare exactly: both cores must compute the same doubles).
enum JSONDiff {
    static func compare(_ e: JSONValue, _ a: JSONValue, path: String, into out: inout [String]) {
        switch (e, a) {
        case (.object(let eo), .object(let ao)):
            for k in Set(eo.keys).union(ao.keys).sorted() {
                guard let ev = eo[k] else { out.append("\(path).\(k): unexpected key"); continue }
                guard let av = ao[k] else { out.append("\(path).\(k): missing"); continue }
                compare(ev, av, path: "\(path).\(k)", into: &out)
            }
        case (.array(let ea), .array(let aa)):
            if ea.count != aa.count { out.append("\(path): \(ea.count) items expected, got \(aa.count)") }
            for i in 0..<min(ea.count, aa.count) { compare(ea[i], aa[i], path: "\(path)[\(i)]", into: &out) }
        default:
            if e != a { out.append("\(path): expected \(e), got \(a)") }
        }
    }
}

/// Readable, deterministic JSON for expected files: canonical scalars, sorted keys, 2-space indentation.
enum PrettyJSON {
    static func string(_ v: JSONValue, indent: String = "") -> String {
        let inner = indent + "  "
        switch v {
        case .array(let a):
            if a.isEmpty { return "[]" }
            if a.allSatisfy({ if case .object = $0 { return false }; if case .array = $0 { return false }; return true }),
               a.count <= 12 {
                return "[" + a.map { CanonicalJSON.string($0) }.joined(separator: ", ") + "]"
            }
            return "[\n" + a.map { inner + string($0, indent: inner) }.joined(separator: ",\n") + "\n" + indent + "]"
        case .object(let o):
            if o.isEmpty { return "{}" }
            return "{\n" + CanonicalJSON.sortedKeys(o).map { k in
                inner + CanonicalJSON.string(.string(k)) + ": " + string(o[k]!, indent: inner)
            }.joined(separator: ",\n") + "\n" + indent + "}"
        default:
            return CanonicalJSON.string(v)
        }
    }
}
