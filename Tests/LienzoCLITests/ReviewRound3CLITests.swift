import Foundation
import LienzoCore
import XCTest

/// CLI / MCP regressions found in review round 3.
final class ReviewRound3CLITests: CLITestCase {
    // MARK: An agent cannot switch the user's confirmation off by undoing it

    func test_agentUndoOfTheUsersConfirmPermissionIsRejected() {
        makeBoard("Conf")
        let batch = ok("board", "permission", "Conf", "confirm", "--actor", "user")["batch"]?.stringValue ?? ""
        let e = fails(["undo", batch], code: "readonly", exit: 5)
        XCTAssertTrue(e["message"]?.stringValue?.contains("only the user can relax") == true, "\(e)")
        let boards = ok("boards").arrayValue ?? []
        XCTAssertEqual(boards.first { $0["title"]?.stringValue == "Conf" }?["permission"]?.stringValue, "confirm")
        XCTAssertEqual(ok("add", "note", "Conf", "libre")["status"]?.stringValue, "pending")
        // The user still can.
        ok("undo", batch, "--actor", "user")
    }

    func test_agentDiscardThatWouldRelaxTheBoardIsRejected() {
        makeBoard("Conf")
        ok("board", "permission", "Conf", "confirm", "--actor", "user")
        let pending = ok("board", "permission", "Conf", "readonly")
        XCTAssertEqual(pending["status"]?.stringValue, "pending", "\(pending)")
        let batch = pending["batch"]?.stringValue ?? ""
        fails(["discard", batch], code: "readonly", exit: 5)
        ok("discard", batch, "--actor", "user")
    }

    func test_mcpUndoBatchOfTheUsersConfirmPermissionIsRejected() throws {
        makeBoard("Conf")
        let batch = ok("board", "permission", "Conf", "confirm", "--actor", "user")["batch"]?.stringValue ?? ""
        let mcp = try MCPSession(test: self)
        defer { mcp.close() }
        _ = try mcp.initialize(client: "claude-code")
        let undo = try mcp.call("undo_batch", ["batch": .string(batch)])
        XCTAssertTrue(undo.isError, undo.text)
        XCTAssertTrue(undo.text.contains("readonly"), undo.text)
        let boards = try mcp.callJSON("list_boards", [:])
        let conf = (boards.arrayValue ?? []).first { $0["title"]?.stringValue == "Conf" }
        XCTAssertEqual(conf?["permission"]?.stringValue, "confirm", "\(boards)")
        let add = try mcp.callJSON("add_items", ["board": .string("Conf"), "items": .array([.object(["kind": .string("note"), "text": .string("x")])])])
        XCTAssertEqual(add["status"]?.stringValue, "pending", "\(add)")
    }

    // MARK: Wiki links follow `mv` and `move --board`

    func test_mvRewritesPathLinksAndUndoRestoresThem() {
        makeBoard("A")
        makeBoard("Roadmap", parent: "A")
        let note = makeNote("A", "ver [[/A/Roadmap]]")
        let batch = ok("mv", "Roadmap", "--parent", "/")["batch"]?.stringValue ?? ""
        XCTAssertEqual(ok("cat", note)["item"]?["content"]?["text"]?.stringValue, "ver [[/Roadmap]]")
        let md = run(["show", "A", "--format", "md"]).stdoutText
        XCTAssertFalse(md.contains("unresolved"), md)
        ok("undo", batch, "--actor", "user")
        XCTAssertEqual(ok("cat", note)["item"]?["content"]?["text"]?.stringValue, "ver [[/A/Roadmap]]")
    }

    func test_moveCardToAnotherBoardRewritesBoardCardLinks() {
        makeBoard("A")
        makeBoard("B")
        makeNote("A", "Card1")
        let note = makeNote("A", "ver [[A#Card1]]")
        ok("move", "A#Card1", "--board", "B")
        XCTAssertEqual(ok("cat", note)["item"]?["content"]?["text"]?.stringValue, "ver [[B#Card1]]")
        let md = run(["show", "A", "--format", "md"]).stdoutText
        XCTAssertFalse(md.contains("unresolved"), md)
        XCTAssertEqual(ok("backlinks", "B#Card1").arrayValue?.filter { $0["kind"]?.stringValue == "wiki" }.count, 1)
    }

    func test_mcpMoveBoardRewritesPathLinks() throws {
        makeBoard("A")
        makeBoard("B")
        makeBoard("Roadmap", parent: "A")
        let note = makeNote("B", "[[/A/Roadmap]]")
        let mcp = try MCPSession(test: self)
        defer { mcp.close() }
        _ = try mcp.initialize(client: "claude-code")
        _ = try mcp.callJSON("move_board", ["board": .string("/A/Roadmap"), "parent": .string("B")])
        XCTAssertEqual(ok("cat", note)["item"]?["content"]?["text"]?.stringValue, "[[/B/Roadmap]]")
    }

    // MARK: CRLF text

    func test_crlfNoteIsAddressableByItsFirstLine() {
        makeBoard("Notas")
        let id = makeNote("Notas", "Lista de compras\r\nleche\r\npan")
        XCTAssertEqual(items("Notas").first { $0["id"]?.stringValue == id }?["title"]?.stringValue, "Lista de compras")
        XCTAssertEqual(ok("cat", "Notas#Lista de compras")["item"]?["id"]?.stringValue, id)
    }

    func test_importCRLFMarkdownTitlesTheBoardWithItsHeading() throws {
        let doc = try writeText("doc.md", "# Plan\r\n\r\n## Fase 1\r\n- tarea a\r\n- tarea b\r\n")
        let r = ok("import", doc.path, "--as", "mindmap")
        XCTAssertEqual(r["path"]?.stringValue, "/Plan", "\(r)")
        let boards = ok("boards").arrayValue ?? []
        let title = boards.first { $0["id"] == r["boardId"] }?["title"]?.stringValue
        XCTAssertEqual(title, "Plan", "\(boards)")
    }
}
