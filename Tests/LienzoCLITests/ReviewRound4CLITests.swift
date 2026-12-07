import Foundation
import LienzoCore
import XCTest

/// CLI / MCP regressions found in review round 4.
final class ReviewRound4CLITests: CLITestCase {
    // MARK: LIENZO_NO_NETWORK also covers image downloads

    func test_addImageFromURLFailsWithoutAnyRequestWhenTheNetworkIsDisabled() {
        makeBoard("A")
        let e = fails(["add", "image", "A", "https://lienzo-no-network.invalid/x.png"], code: "network", exit: 1)
        XCTAssertEqual(e["message"]?.stringValue, "network disabled (LIENZO_NO_NETWORK)", "\(e)")
        XCTAssertTrue(items("A").isEmpty)
    }

    func test_mcpImageURLRespectsTheNetworkSwitch() throws {
        makeBoard("A")
        // Plans only take local image files (`path`) or asset ids, so they never download.
        let plan = #"{"ops":[{"op":"add","kind":"image","url":"https://lienzo-no-network.invalid/x.png"}]}"#
        fails(["apply", "A", "-f", "-"], code: "invalid", exit: 2, stdin: Data(plan.utf8))
        let mcp = try MCPSession(test: self)
        defer { mcp.close() }
        _ = try mcp.initialize(client: "claude-code")
        let add = try mcp.call("add_items", ["board": .string("A"), "items": .array([
            .object(["kind": .string("image"), "url": .string("https://lienzo-no-network.invalid/x.png")]),
        ])])
        XCTAssertTrue(add.isError, add.text)
        XCTAssertTrue(add.text.contains("network disabled"), add.text)
        XCTAssertTrue(items("A").isEmpty)
    }

    // MARK: Crafted .lienzo structure

    /// A board card on the child board pointing back at the imported root, a self-parented column with a card, and a
    /// connection from the root to a card of the child board.
    private func craftedArchive() throws -> URL {
        func board(_ id: String, _ title: String, _ parent: String?) -> String {
            let p = parent.map { "\"parentId\":\"\($0)\"," } ?? ""
            return #"{"id":"\#(id)","title":"\#(title)",\#(p)"permission":"free","createdAt":0,"updatedAt":0,"updatedBy":"user","version":1,"deleted":false}"#
        }
        func item(_ id: String, _ board: String, _ kind: String, _ content: String, parent: String? = nil) -> String {
            let p = parent.map { "\"parentItemId\":\"\($0)\"," } ?? ""
            return #"{"id":"\#(id)","boardId":"\#(board)","kind":"\#(kind)","x":0,"y":0,"w":220,"z":0,\#(p)"sortIndex":0,"content":\#(content),"createdAt":0,"updatedAt":0,"updatedBy":"user","version":1,"deleted":false}"#
        }
        let text = """
        {"format":"lienzo","version":1,"exportedAt":0,"root":"rrrrrrrrrr","boards":[\(board("rrrrrrrrrr", "Raiz", nil)),\(board("ssssssssss", "Sub", "rrrrrrrrrr"))],
         "items":[\(item("selfcolumn", "rrrrrrrrrr", "column", #"{"title":"Auto"}"#, parent: "selfcolumn")),
                  \(item("insidecard", "rrrrrrrrrr", "note", #"{"text":"Dentro"}"#, parent: "selfcolumn")),
                  \(item("subcard222", "rrrrrrrrrr", "board", #"{"linkedBoardId":"ssssssssss"}"#)),
                  \(item("upwardcard", "ssssssssss", "board", #"{"linkedBoardId":"rrrrrrrrrr"}"#)),
                  \(item("targetnote", "ssssssssss", "note", #"{"text":"Destino"}"#))],
         "connections":[{"id":"crossboard","boardId":"rrrrrrrrrr","fromId":"insidecard","toId":"targetnote","createdAt":0,"updatedAt":0,"updatedBy":"user","version":1,"deleted":false}],
         "assets":[]}
        """
        return try writeText("crafted.lienzo", text)
    }

    func test_importOfACraftedArchiveKeepsEveryCardVisibleAndBoardsSafe() throws {
        let file = try craftedArchive()
        let imported = ok("import", file.path)
        XCTAssertEqual(imported["connectionCount"]?.doubleValue, 0, "\(imported)")
        let md = run(["show", "Raiz", "--format", "md"]).stdoutText
        XCTAssertTrue(md.contains("Dentro"), md)
        XCTAssertFalse(md.contains("→"), md)
        let upward = items("Sub").first { $0["title"]?.stringValue == "Raiz" }
        XCTAssertEqual(upward?["kind"]?.stringValue, "ref", "\(items("Sub"))")
        ok("rm", upward?["id"]?.stringValue ?? "", "--with-board")
        let boards = (ok("boards").arrayValue ?? []).compactMap { $0["title"]?.stringValue }
        XCTAssertEqual(Set(boards), ["Raiz", "Sub"])
    }
}
