import Foundation
import LienzoCore
import XCTest

/// The CLI and MCP write funnels mark the boards they change dirty once sync tracking is on (schema v2 capture).
final class SyncCaptureCLITests: CLITestCase {
    func testCLIAndMCPWritesMarkBoardsDirty() throws {
        let board = makeBoard("Sync")
        let store = try LienzoStore(home: home)
        store.postsNotifications = false
        try store.setSyncTracking(true)
        var g = try store.syncGeneration()
        makeNote(board, "desde la CLI")
        XCTAssertEqual(try store.syncDirtyBoards(since: g), [board])
        XCTAssertEqual(try store.syncGeneration(), g + 1)

        g = try store.syncGeneration()
        let mcp = try MCPSession(test: self)
        defer { mcp.close() }
        _ = try mcp.initialize()
        let added = try mcp.callJSON("add_items", ["board": .string("Sync"), "items": .array([.object(["text": .string("desde MCP")])])])
        XCTAssertEqual(added["status"]?.stringValue, "applied")
        XCTAssertEqual(try store.syncDirtyBoards(since: g), [board])
    }
}
