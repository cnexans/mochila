import Foundation
import LienzoCore
import XCTest

/// Locates the built `lienzo` executable.
///
/// Order: `$LIENZO_BIN`; next to the test bundle (SwiftPM puts `lienzo` and `*.xctest` in the same products dir);
/// `<package>/.build/debug/lienzo` derived from this file's path.
enum LienzoBinary {
    static let url: URL? = locate()

    private static func locate() -> URL? {
        let fm = FileManager.default
        if let env = ProcessInfo.processInfo.environment["LIENZO_BIN"], fm.isExecutableFile(atPath: env) {
            return URL(fileURLWithPath: env)
        }
        var candidates: [URL] = []
        for bundle in Bundle.allBundles where bundle.bundlePath.hasSuffix(".xctest") {
            candidates.append(bundle.bundleURL.deletingLastPathComponent().appendingPathComponent("lienzo"))
        }
        candidates.append(Bundle(for: BundleToken.self).bundleURL.deletingLastPathComponent().appendingPathComponent("lienzo"))
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        candidates.append(packageRoot.appendingPathComponent(".build/debug/lienzo"))
        if let products = try? fm.contentsOfDirectory(at: packageRoot.appendingPathComponent(".build"), includingPropertiesForKeys: nil) {
            for p in products { candidates.append(p.appendingPathComponent("debug/lienzo")) }
        }
        return candidates.first { fm.isExecutableFile(atPath: $0.path) }
    }

    private final class BundleToken {}

    /// Root of the package (for reading skill/ files).
    static var packageRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }
}

/// Result of one CLI invocation.
struct CLIResult {
    var status: Int32
    var stdout: Data
    var stderr: String
    var args: [String]

    var stdoutText: String { String(decoding: stdout, as: UTF8.self) }

    /// stdout parsed as JSON (fails the test when it is not JSON).
    func json(file: StaticString = #filePath, line: UInt = #line) -> JSONValue {
        do {
            return try LienzoJSON.decoder.decode(JSONValue.self, from: stdout)
        } catch {
            XCTFail("stdout of `lienzo \(args.joined(separator: " "))` is not JSON: \(stdoutText)\nstderr: \(stderr)", file: file, line: line)
            return .null
        }
    }

    /// stderr parsed as `{"error":{...}}`; returns the inner object.
    var error: JSONValue? {
        let lines = stderr.split(separator: "\n")
        guard let last = lines.last,
              let v = try? LienzoJSON.decoder.decode(JSONValue.self, from: Data(last.utf8)) else { return nil }
        return v["error"]
    }
}

/// Base class: each test gets a fresh temporary library (`LIENZO_HOME`) and runs the real binary.
class CLITestCase: XCTestCase {
    var home: URL!
    var scratch: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        guard LienzoBinary.url != nil else {
            throw XCTSkip("lienzo binary not found; run `swift build` first or set LIENZO_BIN")
        }
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("lienzo-cli-tests-\(UUID().uuidString)")
        home = base.appendingPathComponent("library")
        scratch = base.appendingPathComponent("scratch")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let home { try? FileManager.default.removeItem(at: home.deletingLastPathComponent()) }
        try super.tearDownWithError()
    }

    /// Environment for child processes: temp library, no network, never launch the app.
    func environment(_ extra: [String: String] = [:]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["LIENZO_HOME"] = home.path
        env["LIENZO_NO_NETWORK"] = "1"
        env["LIENZO_NO_OPEN"] = "1"
        env.removeValue(forKey: "LIENZO_ACTOR")
        for (k, v) in extra { env[k] = v }
        return env
    }

    func process(_ args: [String], env: [String: String] = [:]) -> Process {
        let p = Process()
        p.executableURL = LienzoBinary.url!
        p.arguments = args
        p.environment = environment(env)
        p.currentDirectoryURL = scratch
        return p
    }

    /// Runs `lienzo <args>` to completion (stdout is a pipe, so output defaults to JSON).
    @discardableResult
    func run(_ args: [String], stdin: Data? = nil, env: [String: String] = [:], timeout: TimeInterval = 60) -> CLIResult {
        let p = process(args, env: env)
        let out = Pipe(), err = Pipe(), input = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = input
        var errData = Data()
        let errDone = DispatchSemaphore(value: 0)
        do { try p.run() } catch {
            XCTFail("cannot launch lienzo: \(error)")
            return CLIResult(status: -1, stdout: Data(), stderr: "", args: args)
        }
        DispatchQueue.global().async {
            errData = err.fileHandleForReading.readDataToEndOfFile()
            errDone.signal()
        }
        if let stdin { input.fileHandleForWriting.write(stdin) }
        try? input.fileHandleForWriting.close()
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        killer.cancel()
        errDone.wait()
        return CLIResult(status: p.terminationStatus, stdout: outData, stderr: String(decoding: errData, as: UTF8.self), args: args)
    }

    /// Runs and asserts success; returns stdout JSON.
    @discardableResult
    func ok(_ args: String..., stdin: Data? = nil, env: [String: String] = [:], file: StaticString = #filePath, line: UInt = #line) -> JSONValue {
        okArgs(args, stdin: stdin, env: env, file: file, line: line)
    }

    @discardableResult
    func okArgs(_ args: [String], stdin: Data? = nil, env: [String: String] = [:], file: StaticString = #filePath, line: UInt = #line) -> JSONValue {
        let r = run(args, stdin: stdin, env: env)
        XCTAssertEqual(r.status, 0, "`lienzo \(args.joined(separator: " "))` failed: \(r.stderr)", file: file, line: line)
        return r.json(file: file, line: line)
    }

    /// Runs and asserts failure with the given error code and exit status; returns the error object.
    @discardableResult
    func fails(_ args: [String], code: String, exit: Int32, stdin: Data? = nil, env: [String: String] = [:],
               file: StaticString = #filePath, line: UInt = #line) -> JSONValue {
        let r = run(args, stdin: stdin, env: env)
        XCTAssertEqual(r.status, exit, "`lienzo \(args.joined(separator: " "))` exit status (stderr: \(r.stderr))", file: file, line: line)
        guard let e = r.error else {
            XCTFail("no JSON error on stderr: \(r.stderr)", file: file, line: line)
            return .null
        }
        XCTAssertEqual(e["code"]?.stringValue, code, "error: \(r.stderr)", file: file, line: line)
        XCTAssertNotNil(e["message"]?.stringValue, file: file, line: line)
        XCTAssertTrue(r.stdout.isEmpty, "stdout should be empty on error", file: file, line: line)
        return e
    }

    // MARK: Fixtures

    /// Creates a board and returns its id.
    @discardableResult
    func makeBoard(_ title: String, parent: String? = nil, file: StaticString = #filePath, line: UInt = #line) -> String {
        var args = ["board", "new", title]
        if let parent { args += ["--parent", parent] }
        let j = okArgs(args, file: file, line: line)
        return j["board"]?["id"]?.stringValue ?? ""
    }

    /// Adds a note and returns its id.
    @discardableResult
    func makeNote(_ board: String, _ text: String, _ extra: [String] = [], file: StaticString = #filePath, line: UInt = #line) -> String {
        let j = okArgs(["add", "note", board, text] + extra, file: file, line: line)
        return j["item"]?["id"]?.stringValue ?? ""
    }

    /// `ls` items of a board.
    func items(_ board: String, file: StaticString = #filePath, line: UInt = #line) -> [JSONValue] {
        okArgs(["ls", board], file: file, line: line)["items"]?.arrayValue ?? []
    }

    /// A 2×3 PNG.
    static let pngData = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAADCAIAAAA2iEnWAAAAEklEQVR4nGP4z8DAwMDAwMAAAA4AAf8ZqRkAAAAASUVORK5CYII=")!

    func writeFile(_ name: String, _ data: Data) throws -> URL {
        let url = scratch.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    func writeText(_ name: String, _ text: String) throws -> URL {
        try writeFile(name, Data(text.utf8))
    }
}

extension JSONValue {
    static func integer(_ v: Int) -> JSONValue { .number(Double(v)) }
    var int: Int? { doubleValue.map { Int($0) } }
    var array: [JSONValue] { arrayValue ?? [] }
    func strings(_ key: String) -> [String] { array.compactMap { $0[key]?.stringValue } }
}
