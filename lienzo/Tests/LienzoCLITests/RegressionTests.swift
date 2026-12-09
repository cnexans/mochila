import Foundation
import LienzoCore
import XCTest

/// CLI / MCP regressions found in review round 1.
final class RegressionTests: CLITestCase {
    // MARK: Text that starts with '-'

    func test_checklistTextStartingWithDash_addAndEdit() {
        makeBoard("Plan")
        let j = ok("add", "note", "Plan", "- [ ] Comprar pan", "--color", "yellow")
        XCTAssertEqual(j["item"]?["content"]?["text"]?.stringValue, "- [ ] Comprar pan")
        XCTAssertEqual(j["item"]?["color"]?.stringValue, "yellow")
        let id = j["item"]?["id"]?.stringValue ?? ""
        XCTAssertEqual(ok("edit", id, "--text", "- [x] hecho")["item"]?["content"]?["text"]?.stringValue, "- [x] hecho")
        XCTAssertEqual(ok("add", "note", "Plan", "-5 grados")["item"]?["content"]?["text"]?.stringValue, "-5 grados")
        XCTAssertEqual(ok("add", "note", "Plan", "--", "- [ ] tarea")["item"]?["content"]?["text"]?.stringValue, "- [ ] tarea")
        let stdin = okArgs(["add", "note", "Plan", "-"], stdin: Data("- [ ] desde stdin\n".utf8))
        XCTAssertEqual(stdin["item"]?["content"]?["text"]?.stringValue, "- [ ] desde stdin")
        let moved = ok("move", id, "--by", "-10,-5")
        XCTAssertNotNil(moved["items"]?.array.first?["x"]?.doubleValue)
    }

    func test_usageHintNamesOnlyTheCommand() {
        let e = fails(["edit", "Plan#hola", "--bogus"], code: "usage", exit: 2)
        XCTAssertEqual(e["hint"]?.stringValue, "see: lienzo edit --help")
        let b = fails(["board", "new"], code: "usage", exit: 2)
        XCTAssertEqual(b["hint"]?.stringValue, "see: lienzo board new --help")
    }

    // MARK: Numbers

    func test_hugeAndNonFiniteNumbers_areInvalid() {
        makeBoard("A")
        let n = makeNote("A", "x")
        fails(["edit", n, "--x", "inf"], code: "invalid", exit: 2)
        fails(["edit", n, "--h", "inf"], code: "invalid", exit: 2)
        fails(["move", n, "--to=1e300,1e300"], code: "invalid", exit: 2)
        fails(["move", n, "--by", "1e308,1e308"], code: "invalid", exit: 2)
        let plan = #"[{"op":"add","text":"x","ref":"a"},{"op":"edit","id":"$a","z":1e30}]"#
        fails(["apply", "A", "-f", "-"], code: "invalid", exit: 2, stdin: Data(plan.utf8))
        // Auto placement still works.
        ok("add", "note", "A", "y")
    }

    func test_showWithHugeDepthReturnsQuickly() {
        makeBoard("A")
        makeBoard("B", parent: "A")
        let start = Date()
        let j = ok("show", "A", "--depth", "2000000000", "--format", "json")
        XCTAssertEqual(j["linked"]?.array.count, 1)
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
    }

    // MARK: Root listing

    func test_lsAndShowOfRootListRootBoards() {
        makeBoard("Uno")
        makeBoard("Dos")
        makeBoard("Hijo", parent: "Uno")
        let ls = ok("ls", "/")
        XCTAssertEqual(Set(ls["boards"]?.strings("title") ?? []), ["Uno", "Dos"])
        let show = ok("show", "/", "--format", "json")
        XCTAssertEqual(show["path"]?.stringValue, "/")
        XCTAssertEqual(show["boards"]?.array.count, 2)
        let md = run(["show", "/", "--format", "md"])
        XCTAssertEqual(md.status, 0)
        XCTAssertTrue(md.stdoutText.contains("**Uno**"))
    }

    // MARK: Permissions

    func test_agentCannotRelaxConfirmBoard_andAcceptHintDoesNotSuggestImpersonation() throws {
        makeBoard("Roadmap")
        ok("board", "permission", "Roadmap", "confirm", "--actor", "user")
        let e = fails(["board", "permission", "Roadmap", "free"], code: "readonly", exit: 5)
        XCTAssertFalse(e["hint"]?.stringValue?.contains("--actor") ?? true)
        let j = ok("add", "note", "Roadmap", "idea")
        XCTAssertEqual(j["status"]?.stringValue, "pending")
        let batch = try XCTUnwrap(j["batch"]?.stringValue)
        let accept = fails(["accept", batch], code: "readonly", exit: 5)
        XCTAssertFalse(accept["hint"]?.stringValue?.contains("--actor") ?? true)
        XCTAssertEqual(ok("board", "permission", "Roadmap", "free", "--actor", "user")["board"]?["permission"]?.stringValue, "free")
    }

    // MARK: Undo integrity

    func test_undoAgentCard_removesConnectionTheUserMadeLater() throws {
        makeBoard("A")
        let mine = makeNote("A", "user card", ["--actor", "user"])
        let r = ok("add", "note", "A", "agent card")
        let agentCard = try XCTUnwrap(r["item"]?["id"]?.stringValue)
        ok("connect", mine, agentCard, "--actor", "user")
        let undo = ok("undo", try XCTUnwrap(r["batch"]?.stringValue), "--actor", "user")
        XCTAssertEqual(undo["cascaded"]?.array.count, 1)
        let rows = items("A")
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?["outConnections"]?.int, 0)
    }

    // MARK: MCP

    func test_mcp_rejectsBadIdsAndSurvivesHugeNumbers() throws {
        makeBoard("A")
        let mcp = try MCPSession(test: self)
        defer { mcp.close() }
        _ = try mcp.initialize()

        mcp.send(raw: #"{"jsonrpc":"2.0","id":null,"method":"ping"}"#)
        let nullId = try mcp.readMessage()
        XCTAssertEqual(nullId["error"]?["code"]?.int, -32600)
        XCTAssertEqual(nullId["id"], .null)

        mcp.send(raw: #"{"jsonrpc":"2.0","id":{"a":1},"method":"ping"}"#)
        let objectId = try mcp.readMessage()
        XCTAssertEqual(objectId["error"]?["code"]?.int, -32600)
        XCTAssertEqual(objectId["id"], .null)

        mcp.send(raw: #"{"jsonrpc":"1.0","id":7,"method":"ping"}"#)
        XCTAssertEqual(try mcp.readMessage()["error"]?["code"]?.int, -32600)

        let big = try mcp.call("read_board", ["board": .string("A"), "depth": .number(1e30)])
        XCTAssertTrue(big.isError)
        XCTAssertTrue(big.text.contains("out of range"), big.text)
        XCTAssertEqual(try mcp.request("ping")["result"], .object([:]), "the server is still alive")

        let roots = try mcp.callJSON("list_items", ["board": .string("/")])
        XCTAssertEqual(roots["boards"]?.strings("title"), ["A"])
    }
}
