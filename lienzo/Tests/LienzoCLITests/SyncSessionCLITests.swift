import Foundation
import LienzoCore
import XCTest

/// `lienzo sync identity|trust|propose|serve|connect|revoke|status` between two libraries over TLS 1.3 on 127.0.0.1
/// (M20 vertical slice, Swift ↔ Swift; the Kotlin side drives the same commands in SyncInteropTest).
final class SyncSessionCLITests: CLITestCase {
    var other: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        other = home.deletingLastPathComponent().appendingPathComponent("other-library")
    }

    func on(_ lib: URL, _ args: String...) -> JSONValue { okArgs(args, env: ["LIENZO_HOME": lib.path]) }

    func pin(_ lib: URL) -> String { on(lib, "sync", "identity")["pin"]!.stringValue! }

    /// Starts `sync serve` on `lib`; returns the process, its line reader and port.
    func serve(_ lib: URL) throws -> (Process, LineReader, Int) {
        let p = process(["sync", "serve", "--count", "1"], env: ["LIENZO_HOME": lib.path])
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        let reader = LineReader(out.fileHandleForReading)
        try p.run()
        let first = try XCTUnwrap(reader.next(timeout: 30))
        let port = try XCTUnwrap(try LienzoJSON.decoder.decode(JSONValue.self, from: Data(first.utf8))["port"]?.doubleValue.map { Int($0) })
        return (p, reader, port)
    }

    func session(server: URL, client: URL, serverPin: String) throws -> (client: JSONValue, server: JSONValue) {
        let (p, reader, port) = try serve(server)
        defer { if p.isRunning { p.terminate() } }
        let r = run(["sync", "connect", "--endpoint", "127.0.0.1:\(port)", "--pin", serverPin], env: ["LIENZO_HOME": client.path])
        let line = try XCTUnwrap(reader.next(timeout: 30))
        p.waitUntilExit()
        return (r.json(), try LienzoJSON.decoder.decode(JSONValue.self, from: Data(line.utf8)))
    }

    func testServeAndConnectSyncABoardThenRevokeKeepsEditsLocal() throws {
        let board = makeBoard("Proyecto")
        makeNote(board, "primera")
        let pa = pin(home), pb = pin(other)
        XCTAssertNotEqual(pa, pb)
        _ = on(home, "sync", "trust", "--pin", pb, "--name", "b")
        _ = on(other, "sync", "trust", "--pin", pa, "--name", "a")
        let doc = on(home, "sync", "propose", "--peer", pb, "--board", "Proyecto")["roots"]!.arrayValue!.first!.stringValue!

        // A connects to B's listener: the proposal is approved and Proyecto arrives.
        let first = try session(server: other, client: home, serverPin: pb)
        XCTAssertEqual(first.client["end"]?.stringValue, "done")
        XCTAssertEqual(first.server["received"]?[doc]?.stringValue, "committed")
        let mine = on(home, "sync", "export-doc", "--doc", doc, "--rev", "11111111-1111-4111-8111-111111111111")
        let theirs = on(other, "sync", "export-doc", "--doc", doc, "--rev", "11111111-1111-4111-8111-111111111111")
        XCTAssertEqual(mine["digest"], theirs["digest"])

        // B edits and serves; A pulls the edit. A repeat moves nothing.
        let store = try LienzoStore(home: other)
        store.postsNotifications = false
        let local = try XCTUnwrap(store.boards().first { $0.title == "Proyecto" }).id
        _ = try store.write(actor: Actor.user) { try $0.addNote(to: local, text: "desde B") }
        let second = try session(server: other, client: home, serverPin: pb)
        XCTAssertEqual(second.client["received"]?[doc]?.stringValue, "committed")
        XCTAssertTrue(items(board).contains { $0["title"]?.stringValue == "desde B" })
        let third = try session(server: other, client: home, serverPin: pb)
        XCTAssertEqual(third.client["bytesIn"]?.doubleValue, 0)
        XCTAssertEqual(third.client["bytesOut"]?.doubleValue, 0)

        // Revoke: A's later edits stay local.
        _ = on(home, "sync", "revoke", "--peer", pb)
        makeNote(board, "solo aquí")
        _ = try session(server: other, client: home, serverPin: pb)
        XCTAssertFalse(try store.items(in: local).contains { $0.content.text == "solo aquí" })
        let status = on(other, "sync", "status")
        XCTAssertFalse(status["peers"]!.arrayValue!.flatMap { $0["grants"]!.arrayValue! }.contains { $0["state"]?.stringValue == "active" })
    }

    /// Paths of the live boards of `lib`, sorted.
    func paths(_ lib: URL) -> [String] {
        on(lib, "boards").arrayValue!.compactMap { $0["path"]?.stringValue }.sorted()
    }

    /// Review round 2: a child board deleted or moved between two shared parents converges in one round and later rounds
    /// stay clean (the parent's card change applied on the receiver is a side effect, not a concurrent edit; before,
    /// rounds ended UNAUTHORIZED or the child stayed in STALE_BASE/conflict forever).
    func testDeletingOrMovingAChildBoardConvergesWithoutConflicts() throws {
        _ = on(home, "board", "new", "P")
        _ = on(home, "board", "new", "Q")
        _ = on(home, "board", "new", "C", "--parent", "P")
        _ = on(home, "board", "new", "D", "--parent", "P")
        let pa = pin(home), pb = pin(other)
        _ = on(home, "sync", "trust", "--pin", pb, "--name", "b")
        _ = on(other, "sync", "trust", "--pin", pa, "--name", "a")
        _ = on(home, "sync", "propose", "--peer", pb, "--library")
        _ = try session(server: other, client: home, serverPin: pb)
        XCTAssertEqual(paths(other), ["/P", "/P/C", "/P/D", "/Q"])

        _ = on(home, "board", "rm", "C")
        _ = on(home, "mv", "D", "--parent", "Q")
        for round in 1...3 {
            let r = try session(server: other, client: home, serverPin: pb)
            XCTAssertEqual(r.client["end"]?.stringValue, "done", "round \(round)")
            XCTAssertEqual(r.server["end"]?.stringValue, "done", "round \(round)")
            XCTAssertEqual(r.server["errors"]?.arrayValue?.count, 0, "round \(round): \(r.server)")
            let outcomes = (r.server["received"]?.objectValue ?? [:]).values.compactMap(\.stringValue)
            XCTAssertTrue(outcomes.allSatisfy { $0 == "committed" }, "round \(round): \(outcomes)")
            if round > 1 { XCTAssertEqual(r.server["bytesIn"]?.doubleValue, 0, "round \(round) moves nothing") }
        }
        XCTAssertEqual(paths(home), ["/P", "/Q", "/Q/D"])
        XCTAssertEqual(paths(other), ["/P", "/Q", "/Q/D"])
    }

    func testUntrustedPeerIsRefused() throws {
        _ = pin(home)
        let pb = pin(other)
        _ = on(home, "sync", "trust", "--pin", pb)
        // B never trusted A: the TLS handshake is refused and nothing runs.
        let (p, _, port) = try serve(other)
        defer { if p.isRunning { p.terminate() } }
        let started = Date()
        let r = run(["sync", "connect", "--endpoint", "127.0.0.1:\(port)", "--pin", pb], timeout: 30)
        // Refused promptly (exit 1 with the transport outcome), not left hanging until the idle timeout.
        XCTAssertEqual(r.status, 1)
        XCTAssertLessThan(Date().timeIntervalSince(started), 15)
        XCTAssertEqual(r.json()["end"]?.stringValue, "transport:untrustedPeer")
    }
}
