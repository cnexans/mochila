import Foundation
import LibretaCore
import XCTest

/// `libreta sync …` between two CLI libraries over 127.0.0.1 TLS (the Kotlin `SyncInteropTest` drives the same
/// commands against the Kotlin service).
final class SyncCLITests: XCTestCase {
    var base: URL!

    override func setUpWithError() throws {
        guard LibretaBinary.url != nil else { throw XCTSkip("libreta binary not found; run `swift build` or set LIBRETA_BIN") }
        base = FileManager.default.temporaryDirectory.appendingPathComponent("libreta-sync-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { if let base { try? FileManager.default.removeItem(at: base) } }

    func home(_ name: String) -> String { base.appendingPathComponent(name).path }

    @discardableResult
    func cli(_ args: [String], status expected: Int32 = 0, file: StaticString = #filePath, line: UInt = #line) throws -> [String: String] {
        let p = Process()
        p.executableURL = LibretaBinary.url
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertEqual(p.terminationStatus, expected, "\(args.joined(separator: " "))\n\(text)", file: file, line: line)
        return Self.values(text)
    }

    static func values(_ text: String) -> [String: String] {
        var v: [String: String] = [:]
        for line in text.split(separator: "\n") {
            for part in line.split(separator: " ") {
                guard let eq = part.firstIndex(of: "=") else { continue }
                v[String(part[..<eq])] = String(part[part.index(after: eq)...])
            }
            if line.hasPrefix("session ") { v["session"] = String(line) }
        }
        return v
    }

    /// Starts a long-running command and waits for `key=` on stdout.
    final class Background {
        let process = Process()
        let pipe = Pipe()
        private var buffer = ""
        private let lock = NSLock()

        init(_ args: [String]) throws {
            process.executableURL = LibretaBinary.url
            process.arguments = args
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
                let d = h.availableData
                guard let self, !d.isEmpty else { return }
                self.lock.withLock { self.buffer += String(decoding: d, as: UTF8.self) }
            }
            try process.run()
        }

        var output: String { lock.withLock { buffer } }

        func value(_ key: String, timeout: TimeInterval = 20) -> String? {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if let v = SyncCLITests.values(output)[key] { return v }
                Thread.sleep(forTimeInterval: 0.05)
            }
            return nil
        }

        func wait() -> Int32 {
            process.waitUntilExit()
            pipe.fileHandleForReading.readabilityHandler = nil
            return process.terminationStatus
        }
    }

    func testPairGrantSessionStatusAndRevoke() throws {
        let a = home("a"), b = home("b")
        let pa = try cli(["sync", "enable", "--home", a])["pin"]!
        let pb = try cli(["sync", "enable", "--home", b])["pin"]!
        let key = base.appendingPathComponent("a/sync-identity/libreta.p256").path
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: key)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        try cli(["new", "notebook", "Apuntes", "--home", a])
        try cli(["new", "notebook", "Privada", "--home", a])

        let show = try Background(["sync", "pair", "--show-qr", "--home", a, "--timeout", "30"])
        let uri = try XCTUnwrap(show.value("uri"))
        XCTAssertEqual(try cli(["sync", "pair", "--qr", uri, "--home", b])["paired"], pa)
        XCTAssertEqual(show.wait(), 0)
        XCTAssertEqual(SyncCLITests.values(show.output)["paired"], pb)

        try cli(["sync", "grant", "--home", a, "--peer", pb, "--notebook", "Apuntes"])
        try cli(["sync", "approve", "--home", b, "--peer", pa])
        let serve = try Background(["sync", "serve", "--home", b, "--timeout", "30"])
        let endpoint = try XCTUnwrap(serve.value("endpoint"))
        let session = try cli(["sync", "connect", "--home", a, "--endpoint", endpoint, "--peer", pb])
        XCTAssertEqual(session["end"], "done")
        XCTAssertEqual(session["sent"], "1/1")
        XCTAssertEqual(serve.wait(), 0)

        let status = try JSONValue.parse(Data(contentsOf: try runJSON(["sync", "status", "--json", "--home", b])))
        XCTAssertEqual(status["documents"]?.intValue, 1)
        XCTAssertEqual(status["peers"]?.arrayValue?.first?["grants"]?.arrayValue?.first?["state"]?.stringValue, "active")

        // Repeat: nothing moves.
        let again = try Background(["sync", "serve", "--home", b, "--timeout", "30"])
        let ep2 = try XCTUnwrap(again.value("endpoint"))
        let repeatRound = try cli(["sync", "connect", "--home", a, "--endpoint", ep2, "--peer", pb])
        XCTAssertEqual(repeatRound["bytes_out"], "0")
        XCTAssertEqual(again.wait(), 0)

        try cli(["sync", "revoke", "--home", a, "--peer", pb])
        try cli(["sync", "forget", "--home", b, "--peer", pa])
        let gone = try Background(["sync", "serve", "--home", b, "--timeout", "10"])
        let ep3 = try XCTUnwrap(gone.value("endpoint"))
        // B forgot A: its listener refuses A's key (TLS 1.3 reports it after the client's Finished, so the session
        // fails rather than the handshake).
        let refused = try cli(["sync", "connect", "--home", a, "--endpoint", ep3, "--peer", pb, "--timeout", "10"], status: 1)
        XCTAssertNotEqual(refused["end"], "done")
        gone.process.terminate()
        _ = gone.wait()
    }

    /// Writes stdout of a command to a file and returns it (JSON output).
    func runJSON(_ args: [String]) throws -> URL {
        let url = base.appendingPathComponent("out-\(UUID().uuidString).json")
        let p = Process()
        p.executableURL = LibretaBinary.url
        p.arguments = args
        FileManager.default.createFile(atPath: url.path, contents: nil)
        p.standardOutput = try FileHandle(forWritingTo: url)
        try p.run()
        p.waitUntilExit()
        return url
    }
}
