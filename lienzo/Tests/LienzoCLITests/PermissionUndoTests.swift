import Foundation
import LienzoCore
import XCTest

/// Board permissions (readonly / confirm), accept/discard, undo.
final class PermissionUndoTests: CLITestCase {
    func test_readonlyBoard_rejectsAgentWrites_exit5() {
        makeBoard("Locked")
        let note = makeNote("Locked", "User content")
        ok("board", "permission", "Locked", "readonly")
        let e = fails(["add", "note", "Locked", "agent idea"], code: "readonly", exit: 5)
        XCTAssertNotNil(e["message"]?.stringValue)
        fails(["edit", note, "--text", "changed"], code: "readonly", exit: 5)
        fails(["rm", note], code: "readonly", exit: 5)
        fails(["board", "rename", "Locked", "Mine now"], code: "readonly", exit: 5)
        fails(["board", "permission", "Locked", "free"], code: "readonly", exit: 5, env: [:])
        fails(["apply", "Locked", "-f", "-"], code: "readonly", exit: 5, stdin: Data(#"[{"op":"add","text":"x"}]"#.utf8))
        XCTAssertEqual(items("Locked").count, 1)
        XCTAssertEqual(items("Locked").first?["title"]?.stringValue, "User content")

        // The user is never blocked and can unlock the board.
        ok("add", "note", "Locked", "user note", "--actor", "user")
        ok("board", "permission", "Locked", "free", "--actor", "user")
        ok("add", "note", "Locked", "agent again")
        XCTAssertEqual(items("Locked").count, 3)
    }

    func test_confirmBoard_pendingBatch_acceptedOnlyByUser() throws {
        makeBoard("Review")
        ok("board", "permission", "Review", "confirm")
        let j = ok("add", "note", "Review", "Proposal", "--intent", "propuesta")
        XCTAssertEqual(j["status"]?.stringValue, "pending")
        let batch = try XCTUnwrap(j["batch"]?.stringValue)
        XCTAssertEqual(items("Review").count, 1, "changes are written while pending")

        let pending = ok("batches", "--status", "pending").array
        XCTAssertEqual(pending.compactMap { $0["id"]?.stringValue }, [batch])
        XCTAssertEqual(pending.first?["intent"]?.stringValue, "propuesta")

        let e = fails(["accept", batch], code: "readonly", exit: 5)
        XCTAssertNotNil(e["hint"]?.stringValue)
        let accepted = ok("accept", String(batch.prefix(5)), "--actor", "user")
        XCTAssertEqual(accepted["status"]?.stringValue, "applied")
        XCTAssertEqual(ok("batches", "--status", "pending").array.count, 0)
        fails(["accept", batch, "--actor", "user"], code: "invalid", exit: 2) // no longer pending
    }

    func test_confirmBoard_discardUndoesPendingBatch() throws {
        makeBoard("Review")
        makeNote("Review", "kept")
        ok("board", "permission", "Review", "confirm")
        let plan = #"[{"op":"add","text":"a","ref":"a"},{"op":"add","text":"b","ref":"b"},{"op":"connect","from":"$a","to":"$b"}]"#
        let j = okArgs(["apply", "Review", "-f", "-"], stdin: Data(plan.utf8))
        XCTAssertEqual(j["status"]?.stringValue, "pending")
        let batch = try XCTUnwrap(j["batch"]?.stringValue)
        XCTAssertEqual(items("Review").count, 3)

        let d = ok("discard", batch)
        XCTAssertEqual(d["undoneBatchId"]?.stringValue, batch)
        XCTAssertEqual(d["undoneStatus"]?.stringValue, "discarded")
        XCTAssertEqual(items("Review").map { $0["title"]?.stringValue ?? "" }, ["kept"])
        XCTAssertEqual(ok("batches", "--status", "discarded").array.first?["id"]?.stringValue, batch)
    }

    func test_CA4_undoTwentyChangeBatch() throws {
        makeBoard("Big")
        makeNote("Big", "User note", ["--actor", "user"])
        var ops: [String] = []
        for i in 0..<10 { ops.append(#"{"op":"add","text":"Idea \#(i)","ref":"n\#(i)"}"#) }
        for i in 0..<9 { ops.append(#"{"op":"connect","from":"$n\#(i)","to":"$n\#(i + 1)"}"#) }
        ops.append(#"{"op":"edit","id":"$n0","color":"yellow"}"#)
        let j = okArgs(["apply", "Big", "-f", "-", "--intent", "twenty"], stdin: Data("[\(ops.joined(separator: ","))]".utf8))
        XCTAssertEqual(j["changes"]?.int, 20)
        let batch = try XCTUnwrap(j["batch"]?.stringValue)
        XCTAssertEqual(items("Big").count, 11)
        XCTAssertEqual(ok("show", "Big")["connections"]?.array.count, 9)

        let undo = ok("undo", batch)
        XCTAssertEqual(undo["undoneBatchId"]?.stringValue, batch)
        XCTAssertEqual(undo["undoneStatus"]?.stringValue, "undone")
        XCTAssertEqual(undo["conflicts"]?.array.count, 0)
        XCTAssertEqual(undo["restored"]?.array.count, 19) // 10 cards + 9 connections (edit collapsed into n0)
        XCTAssertNotNil(undo["undoBatchId"]?.stringValue)
        XCTAssertEqual(undo["batch"]?.stringValue, undo["undoBatchId"]?.stringValue)

        let left = items("Big")
        XCTAssertEqual(left.map { $0["title"]?.stringValue ?? "" }, ["User note"], "the user's card survives")
        XCTAssertEqual(ok("show", "Big")["connections"]?.array.count, 0)
        XCTAssertEqual(ok("batches", "--status", "undone").array.first?["id"]?.stringValue, batch)
        fails(["undo", batch], code: "invalid", exit: 2)

        // Undo of the undo re-applies the batch.
        ok("undo", try XCTUnwrap(undo["undoBatchId"]?.stringValue))
        XCTAssertEqual(items("Big").count, 11)
    }

    func test_undo_reportsConflictsForLaterUserEdits() throws {
        makeBoard("C")
        let j = okArgs(["apply", "C", "-f", "-"], stdin: Data(#"[{"op":"add","text":"a","ref":"a"},{"op":"add","text":"b","ref":"b"}]"#.utf8))
        let batch = try XCTUnwrap(j["batch"]?.stringValue)
        let a = try XCTUnwrap(j["refs"]?["a"]?.stringValue)
        ok("edit", a, "--text", "a (edited by the user)", "--actor", "user")
        let undo = ok("undo", batch)
        XCTAssertEqual(undo["conflicts"]?.array.count, 1)
        XCTAssertEqual(undo["conflicts"]?.array.first?["entityId"]?.stringValue, a)
        XCTAssertEqual(items("C").map { $0["id"]?.stringValue ?? "" }, [a])
        fails(["undo", "nonexistent"], code: "not_found", exit: 3)
    }

    /// Nothing undone because every entity conflicts → `conflict` error, exit 7, batch keeps its status.
    func test_undo_everythingConflicts_failsWithConflictExit7() throws {
        makeBoard("C")
        let a = makeNote("C", "agent note")
        let batch = try XCTUnwrap(ok("batches").array.first?["id"]?.stringValue)
        ok("edit", a, "--text", "rewritten by the user", "--actor", "user")
        let e = fails(["undo", batch], code: "conflict", exit: 7)
        XCTAssertTrue(e["message"]?.stringValue?.contains(a) == true, "\(e)")
        XCTAssertNotNil(e["hint"]?.stringValue)
        XCTAssertEqual(ok("batches").array.first { $0["id"]?.stringValue == batch }?["status"]?.stringValue, "applied")
        XCTAssertEqual(items("C").first?["title"]?.stringValue, "rewritten by the user")
    }

    /// An agent discarding its own pending batch on a confirm board leaves no new pending batch.
    func test_confirmBoard_agentDiscard_leavesNoPendingBatch() throws {
        makeBoard("Review")
        ok("board", "permission", "Review", "confirm")
        let batch = try XCTUnwrap(ok("add", "note", "Review", "Proposal")["batch"]?.stringValue)
        let d = ok("discard", batch)
        XCTAssertEqual(d["status"]?.stringValue, "applied")
        XCTAssertEqual(ok("batches", "--status", "pending").array.count, 0)
        XCTAssertEqual(items("Review").count, 0)
    }
}
