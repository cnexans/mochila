import XCTest
@_spi(Lecturas) import LibretaCore
@testable import LecturasCore

/// CA12: the `--json` output of every command is stable. A fixed session (synthetic inputs from
/// `conformance/scenarios/files/`, `LECTURAS_CLOCK` fixed) runs through the CLI and each step's exit code, stdout and
/// stderr are compared with `Golden/commands.json`, normalized as in conformance: ids → `@idN` in order of first
/// appearance, times → `@t`, paths → file names. `LECTURAS_RECORD=1 swift test --filter CLIGoldenTests` records.
final class CLIGoldenTests: XCTestCase {
    static let golden = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Golden/commands.json")
    static let scenarioFiles = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("conformance/scenarios/files")
    var root: URL!
    var home: URL!
    var inputs: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("lecturas-golden-\(UUID().uuidString)")
        home = root.appendingPathComponent("home")
        inputs = root.appendingPathComponent("inputs")
        try FileManager.default.createDirectory(at: inputs, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func run(_ args: [String], env: [String: String]) throws -> (code: Int32, text: String, err: String) {
        let p = Process()
        p.executableURL = CLITests.binary
        p.arguments = args + ["--json"]
        var e = ProcessInfo.processInfo.environment
        e["LECTURAS_HOME"] = home.path
        e["LIBRETA_HOME"] = root.appendingPathComponent("libreta").path
        for (k, v) in env { e[k] = v }
        p.environment = e
        let o = Pipe(), er = Pipe()
        p.standardOutput = o; p.standardError = er
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let od = o.fileHandleForReading.readDataToEndOfFile(), ed = er.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: od, as: UTF8.self), String(decoding: ed, as: UTF8.self))
    }

    func testCommandsGolden() throws {
        for name in ["contexto.pdf", "Carla Gómez - Montañas (1999).pdf", "sintexto.pdf"] {
            try FileManager.default.copyItem(at: Self.scenarioFiles.appendingPathComponent(name), to: inputs.appendingPathComponent(name))
        }
        let i = inputs.path
        let session: [[String]] = [
            ["add", "\(i)/contexto.pdf", "\(i)/Carla Gómez - Montañas (1999).pdf", "\(i)/sintexto.pdf", "--index", "later"],
            ["add", "\(i)/contexto.pdf"],
            ["list"], ["list", "--sort", "titulo", "--reverse", "--limit", "2"],
            ["index", "--all"],
            ["show", "Historia del agua"], ["show", "agua", "--toc"], ["show", "nada"],
            ["search", "agua"], ["search", "\"hola mundo\""], ["search", "Gómez", "--category", "libros"],
            ["edit", "Historia del agua", "--year", "1990", "--add-tag", "Física", "--add-tag", "Química"],
            ["edit", "Montañas", "--title", "Montañas altas", "--isbn", "123"],
            ["category"], ["category", "create", "Ciencias"], ["category", "rename", "Ciencias", "Física y química"],
            ["edit", "agua", "--category", "Física y química"], ["category", "delete", "Física y química", "--yes"],
            ["tag"], ["tag", "rename", "química", "Física", "--merge"], ["tag", "create", "Para leer"], ["tag", "delete", "Para leer", "--yes"],
            ["cover", "Historia del agua", "--generated", "--color", "verde", "--no-author"],
            ["cover", "Historia del agua", "--layout"],
            ["annotate", "bookmark", "Historia del agua", "--page", "1", "--name", "Inicio"],
            ["annotate", "Historia del agua", "highlight", "--page", "1", "--text", "Hola mundo", "--color", "blue"],
            ["annotate", "sheet", "Historia del agua", "--page", "1", "--text", "Resumen"],
            ["annotate", "progress", "Historia del agua", "--page", "2"],
            ["show", "Historia del agua"],
            ["export", "Historia del agua", "-o", "\(i)/h.lecturas"],
            ["export", "Historia del agua", "--notes", "-o", "\(i)/h.libreta"],
            ["import", "\(i)/h.lecturas"],
            ["check"],
            ["remove", "Escaneo de prueba", "--yes"],
            ["list"],
        ]
        var ids: [String: String] = [:]
        var steps: [JSONValue] = []
        for args in session {
            let r = try run(args, env: ["LECTURAS_CLOCK": "1800000000000"])
            func parse(_ s: String) -> JSONValue {
                let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if t.isEmpty { return .null }
                return (try? JSONValue.parse(Data(t.utf8))) ?? .string(t)
            }
            let display = args.map { $0.hasPrefix(i) ? ($0 as NSString).lastPathComponent : $0 }
            steps.append(.object(["args": .array(display.map(JSONValue.string)), "code": .int(Int(r.code)),
                                  "out": Self.normalize(parse(r.text), ids: &ids), "err": Self.normalize(parse(r.err), ids: &ids)]))
        }
        let got = "{\"steps\": [\n" + steps.map { "  " + CanonicalJSON.string($0) }.joined(separator: ",\n") + "\n]}\n"
        if ProcessInfo.processInfo.environment["LECTURAS_RECORD"] == "1" {
            try Data(got.utf8).write(to: Self.golden)
            return
        }
        let want = (try? String(contentsOf: Self.golden, encoding: .utf8)) ?? ""
        guard Array(want.utf8) != Array(got.utf8) else { return }
        let w = want.components(separatedBy: "\n"), g = got.components(separatedBy: "\n")
        for k in 0..<max(w.count, g.count) where (k < w.count ? w[k] : "") != (k < g.count ? g[k] : "") {
            return XCTFail("Golden/commands.json línea \(k + 1):\nesperado \(k < w.count ? w[k] : "—")\nobtenido \(k < g.count ? g[k] : "—")")
        }
        XCTFail("Golden/commands.json difiere (normalización Unicode)")
    }

    static func normalize(_ v: JSONValue, ids: inout [String: String]) -> JSONValue {
        switch v {
        case .object(let o):
            var out: [String: JSONValue] = [:]
            for k in o.keys.sorted() {
                let value = o[k]!
                if (k.hasSuffix("At") || k == "at"), value.intValue != nil { out[k] = .string("@t") }
                // An exported archive holds random ids: its hash changes on every run.
                else if k == "sha256", o["format"] != nil { out[k] = .string("@sha256") }
                else if ["path", "out", "file"].contains(k), let s = value.stringValue, s.hasPrefix("/") {
                    out[k] = .string((s as NSString).lastPathComponent.precomposedStringWithCanonicalMapping)
                } else { out[k] = normalize(value, ids: &ids) }
            }
            return .object(out)
        case .array(let a):
            return .array(a.map { normalize($0, ids: &ids) })
        case .string(let s):
            if s.count == 16, s.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) || ("0"..."9").contains($0) }) {
                if let n = ids[s] { return .string(n) }
                let n = "@id\(ids.count + 1)"
                ids[s] = n
                return .string(n)
            }
            // Ids inside messages and hints («id · título»).
            var t = s
            for (id, n) in ids where t.contains(id) { t = t.replacingOccurrences(of: id, with: n) }
            return .string(t.precomposedStringWithCanonicalMapping)
        default:
            return v
        }
    }
}
