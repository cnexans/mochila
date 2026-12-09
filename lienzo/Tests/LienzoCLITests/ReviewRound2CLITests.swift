import Foundation
import LienzoCore
import XCTest

/// CLI / MCP regressions found in review round 2.
final class ReviewRound2CLITests: CLITestCase {
    // MARK: Undo the later batches first, then the earlier one

    func test_undoingEachBatchNewestFirstOnTheSameCardSucceeds() {
        makeBoard("P")
        let b1 = ok("add", "note", "P", "uno", "--actor", "user")["batch"]?.stringValue ?? ""
        let b2 = ok("edit", "P#uno", "--text", "dos", "--actor", "user")["batch"]?.stringValue ?? ""
        let b3 = ok("move", "P#dos", "--by", "10,10", "--actor", "user")["batch"]?.stringValue ?? ""
        for batch in [b3, b2, b1] {
            let report = ok("undo", batch)
            XCTAssertEqual(report["conflicts"]?.array.count, 0, "undo \(batch): \(report)")
        }
        XCTAssertEqual(items("P").count, 0)
    }

    // MARK: Layout with a card named twice

    func test_layoutWithACardNamedTwiceDoesNotCrash() {
        makeBoard("Tab")
        let a = makeNote("Tab", "uno")
        let b = makeNote("Tab", "dos")
        ok("connect", a, b)
        let tree = ok("layout", "Tab", "--mode", "tree", "--items", a, "--items", String(a.prefix(6)), "--items", b)
        XCTAssertLessThanOrEqual(Int(tree["moved"]?.doubleValue ?? 99), 2, "\(tree)")
        let grid = ok("layout", "Tab", "--mode", "grid", "--items", a, "--items", "Tab#uno")
        XCTAssertLessThanOrEqual(Int(grid["moved"]?.doubleValue ?? 99), 1, "\(grid)")
        let plan = #"[{"op":"layout","mode":"tree","items":["\#(a)","\#(a)","uno"]}]"#
        ok("apply", "Tab", "-f", "-", stdin: Data(plan.utf8))
    }

    func test_mcpAutoLayoutWithACardNamedTwiceKeepsTheServerAlive() throws {
        makeBoard("Tab")
        let a = makeNote("Tab", "uno")
        let mcp = try MCPSession(test: self)
        defer { mcp.close() }
        _ = try mcp.initialize(client: "claude-code")
        let result = try mcp.call("auto_layout", ["board": .string("Tab"), "mode": .string("tree"), "items": .array([.string(a), .string(a)])])
        XCTAssertFalse(result.isError, result.text)
        // The server is still there for the next call.
        XCTAssertEqual(try mcp.request("ping")["result"], .object([:]))
        XCTAssertFalse(try mcp.call("list_items", ["board": .string("Tab")]).isError)
    }

    // MARK: Auto-placed column with cards added in the same plan

    func test_applyColumnWithCardsDoesNotCoverTheCardsBelow() {
        makeBoard("T")
        ok("add", "note", "T", "A", "--at", "0,0")
        ok("add", "note", "T", "B", "--at", "300,200")
        let plan = #"{"ops":[{"op":"add","kind":"column","title":"Col","ref":"c"},{"op":"add","in":"$c","text":"uno"},{"op":"add","in":"$c","text":"dos"},{"op":"add","in":"$c","text":"tres"},{"op":"add","in":"$c","text":"cuatro"}]}"#
        ok("apply", "T", "-f", "-", stdin: Data(plan.utf8))
        let list = items("T")
        let b = list.first { $0["title"]?.stringValue == "B" }
        for card in list where card["columnTitle"]?.stringValue == "Col" {
            let x = card["x"]?.doubleValue ?? 0, y = card["y"]?.doubleValue ?? 0
            let bx = b?["x"]?.doubleValue ?? 0, by = b?["y"]?.doubleValue ?? 0
            XCTAssertFalse(abs(x - bx) < 220 && abs(y - by) < 40, "\(card["title"]?.stringValue ?? "") at (\(x), \(y)) covers B")
        }
    }

    // MARK: Moving several cards to another board

    func test_moveSeveralCardsToAnotherBoardGivesEachItsOwnSlot() {
        makeBoard("P")
        makeBoard("Q")
        makeNote("P", "a")
        makeNote("P", "b")
        ok("link", "Q", "--to", "P")
        ok("move", "P#a", "P#b", "--board", "Q")
        let positions = items("Q").map { "\($0["x"]?.doubleValue ?? -1),\($0["y"]?.doubleValue ?? -1)" }
        XCTAssertEqual(Set(positions).count, 3, "\(positions)")
    }

    // MARK: Ref cards whose target was deleted

    func test_lsAndShowMarkRefsToADeletedBoard() {
        makeBoard("P")
        makeBoard("Q")
        ok("link", "Q", "--to", "P")
        XCTAssertNil(items("Q").first?["targetDeleted"])
        ok("board", "rm", "P")
        XCTAssertEqual(items("Q").first?["targetDeleted"]?.boolValue, true)
        let text = run(["ls", "Q", "--format", "text"]).stdout
        XCTAssertTrue(String(decoding: text, as: UTF8.self).contains("↗ /P (deleted)"), String(decoding: text, as: UTF8.self))
        let md = String(decoding: run(["show", "Q", "--format", "md"]).stdout, as: UTF8.self)
        XCTAssertTrue(md.contains("— ↗ /P (deleted)"), md)
        let ref = items("Q").first?["id"]?.stringValue ?? ""
        let cat = String(decoding: run(["cat", ref, "--format", "text"]).stdout, as: UTF8.self)
        XCTAssertTrue(cat.contains("(deleted)"), cat)
    }
}
