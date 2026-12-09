import Foundation
import LibretaCore
import XCTest

/// Locates the built `libreta` executable: `$LIBRETA_BIN`; next to the test bundle (SwiftPM puts `libreta` and
/// `*.xctest` in the same products dir); `<package>/.build/*/debug/libreta`.
enum LibretaBinary {
    static let url: URL? = locate()

    static var packageRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private static func locate() -> URL? {
        let fm = FileManager.default
        if let env = ProcessInfo.processInfo.environment["LIBRETA_BIN"], fm.isExecutableFile(atPath: env) {
            return URL(fileURLWithPath: env)
        }
        var candidates: [URL] = []
        for bundle in Bundle.allBundles where bundle.bundlePath.hasSuffix(".xctest") {
            candidates.append(bundle.bundleURL.deletingLastPathComponent().appendingPathComponent("libreta"))
        }
        candidates.append(packageRoot.appendingPathComponent(".build/debug/libreta"))
        if let products = try? fm.contentsOfDirectory(at: packageRoot.appendingPathComponent(".build"), includingPropertiesForKeys: nil) {
            for p in products { candidates.append(p.appendingPathComponent("debug/libreta")) }
        }
        return candidates.first { fm.isExecutableFile(atPath: $0.path) }
    }
}

/// One CLI invocation.
struct CLIResult {
    var status: Int32
    var stdout: Data
    var stderr: String
    var args: [String]

    var text: String { String(decoding: stdout, as: UTF8.self) }

    var json: JSONValue { (try? JSONValue.parse(stdout)) ?? .null }

    /// `{"error":{...}}` of the last stderr line.
    var error: JSONValue? {
        guard let last = stderr.split(separator: "\n").last, let v = try? JSONValue.parse(Data(last.utf8)) else { return nil }
        return v["error"]
    }
}

/// Each test gets a fresh temporary library (`LIBRETA_HOME`) and runs the real binary.
class CLITestCase: XCTestCase {
    var home: URL!
    var scratch: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        guard LibretaBinary.url != nil else { throw XCTSkip("libreta binary not found; run `swift build` or set LIBRETA_BIN") }
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("libreta-cli-tests-\(UUID().uuidString)")
        home = base.appendingPathComponent("library")
        scratch = base.appendingPathComponent("scratch")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let home { try? FileManager.default.removeItem(at: home.deletingLastPathComponent()) }
        try super.tearDownWithError()
    }

    @discardableResult
    func run(_ args: [String], env: [String: String] = [:]) -> CLIResult {
        let p = Process()
        p.executableURL = LibretaBinary.url!
        p.arguments = args
        var environment = ProcessInfo.processInfo.environment
        environment["LIBRETA_HOME"] = home.path
        for (k, v) in env { environment[k] = v }
        p.environment = environment
        p.currentDirectoryURL = scratch
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        var errData = Data()
        let done = DispatchSemaphore(value: 0)
        do { try p.run() } catch {
            XCTFail("cannot run libreta: \(error)")
            return CLIResult(status: -1, stdout: Data(), stderr: "", args: args)
        }
        DispatchQueue.global().async { errData = err.fileHandleForReading.readDataToEndOfFile(); done.signal() }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        done.wait()
        p.waitUntilExit()
        return CLIResult(status: p.terminationStatus, stdout: outData, stderr: String(decoding: errData, as: UTF8.self), args: args)
    }

    /// Runs with `--json`, asserts exit 0 and returns stdout as JSON.
    @discardableResult
    func ok(_ args: String..., file: StaticString = #filePath, line: UInt = #line) -> JSONValue {
        let r = run(args + ["--json"])
        XCTAssertEqual(r.status, 0, "libreta \(args.joined(separator: " ")): \(r.stderr)", file: file, line: line)
        return r.json
    }

    /// Runs with `--json`, asserts the exit status and error code, returns the error object.
    @discardableResult
    func fails(_ args: [String], code: String, exit: Int32, file: StaticString = #filePath, line: UInt = #line) -> JSONValue {
        let r = run(args + ["--json"])
        XCTAssertEqual(r.status, exit, "libreta \(args.joined(separator: " ")): \(r.stderr)", file: file, line: line)
        XCTAssertEqual(r.error?["code"]?.stringValue, code, r.stderr, file: file, line: line)
        XCTAssertTrue(r.stdout.isEmpty, "nothing on stdout on errors", file: file, line: line)
        return r.error ?? .null
    }
}
