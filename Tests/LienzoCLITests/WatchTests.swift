import Foundation
import LienzoCore
import XCTest

/// `lienzo watch` streams changes written by other processes.
final class WatchTests: CLITestCase {
    func test_watch_emitsJSONLineAfterWriteFromAnotherProcess() throws {
        let board = makeBoard("Live")
        let since = ok("activity", "--limit", "1").array.first?["lastSeq"]?.int ?? 0

        let p = process(["watch", "Live", "--since", "\(since)"])
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        let reader = LineReader(out.fileHandleForReading)
        try p.run()
        defer { if p.isRunning { p.terminate(); p.waitUntilExit() } }

        // Another process writes.
        let note = makeNote("Live", "Written elsewhere")
        let line = try XCTUnwrap(reader.next(timeout: 10), "watch printed nothing")
        let change = try LienzoJSON.decoder.decode(Change.self, from: Data(line.utf8))
        XCTAssertEqual(change.entity, .item)
        XCTAssertEqual(change.op, .create)
        XCTAssertEqual(change.entityId, note)
        XCTAssertEqual(change.boardId, board)
        XCTAssertEqual(change.actor, "agent:cli")
        XCTAssertGreaterThan(change.seq, since)

        // Changes on other boards are filtered out; later changes on the board keep coming.
        makeBoard("Elsewhere")
        makeNote("Elsewhere", "not for this watcher")
        ok("edit", note, "--text", "Edited")
        let next = try XCTUnwrap(reader.next(timeout: 10))
        let edit = try LienzoJSON.decoder.decode(Change.self, from: Data(next.utf8))
        XCTAssertEqual(edit.op, .update)
        XCTAssertEqual(edit.entityId, note)
        XCTAssertEqual(edit.after?["content"]?["text"]?.stringValue, "Edited")
    }

    func test_watch_countExitsAndReplaysFromSince() throws {
        makeBoard("R")
        makeNote("R", "one")
        makeNote("R", "two")
        let r = run(["watch", "--since", "0", "--count", "3"], timeout: 20)
        XCTAssertEqual(r.status, 0)
        let lines = r.stdoutText.split(separator: "\n")
        XCTAssertEqual(lines.count, 3)
        let seqs = try lines.map { try LienzoJSON.decoder.decode(Change.self, from: Data($0.utf8)).seq }
        XCTAssertEqual(seqs, seqs.sorted())
    }
}
