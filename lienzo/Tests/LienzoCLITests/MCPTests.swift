import Foundation
import LienzoCore
import XCTest

/// A JSON-RPC client talking to a `lienzo mcp` subprocess.
final class MCPSession {
    let process: Process
    private let input: FileHandle
    private let reader: LineReader
    private var nextId = 1

    init(test: CLITestCase, args: [String] = [], env: [String: String] = [:]) throws {
        process = test.process(["mcp"] + args, env: env)
        let inPipe = Pipe(), outPipe = Pipe()
        process.standardInput = inPipe
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice
        input = inPipe.fileHandleForWriting
        reader = LineReader(outPipe.fileHandleForReading)
        try process.run()
    }

    func close() {
        try? input.close()
        process.waitUntilExit()
    }

    func send(raw line: String) {
        input.write(Data((line + "\n").utf8))
    }

    func readMessage(timeout: TimeInterval = 20) throws -> JSONValue {
        guard let line = reader.next(timeout: timeout) else { throw LienzoError(.io, "no response from lienzo mcp") }
        return try LienzoJSON.decoder.decode(JSONValue.self, from: Data(line.utf8))
    }

    /// Sends a request and returns the whole response message.
    func request(_ method: String, _ params: JSONValue? = nil) throws -> JSONValue {
        let id = nextId
        nextId += 1
        var msg: [String: JSONValue] = ["jsonrpc": .string("2.0"), "id": .integer(id), "method": .string(method)]
        if let params { msg["params"] = params }
        send(raw: JSONValue.object(msg).description)
        let response = try readMessage()
        XCTAssertEqual(response["id"]?.int, id)
        XCTAssertEqual(response["jsonrpc"]?.stringValue, "2.0")
        return response
    }

    func notify(_ method: String) {
        send(raw: JSONValue.object(["jsonrpc": .string("2.0"), "method": .string(method)]).description)
    }

    /// `tools/call`; returns (text content, isError).
    func call(_ tool: String, _ arguments: [String: JSONValue]) throws -> (text: String, isError: Bool) {
        let r = try request("tools/call", .object(["name": .string(tool), "arguments": .object(arguments)]))
        let result = try XCTUnwrap(r["result"], "tools/call \(tool) returned \(r)")
        let text = result["content"]?.array.first?["text"]?.stringValue ?? ""
        XCTAssertEqual(result["content"]?.array.first?["type"]?.stringValue, "text")
        return (text, result["isError"]?.boolValue ?? false)
    }

    /// `tools/call` expecting success with a JSON text payload.
    func callJSON(_ tool: String, _ arguments: [String: JSONValue], file: StaticString = #filePath, line: UInt = #line) throws -> JSONValue {
        let r = try call(tool, arguments)
        XCTAssertFalse(r.isError, "\(tool) failed: \(r.text)", file: file, line: line)
        return try LienzoJSON.decoder.decode(JSONValue.self, from: Data(r.text.utf8))
    }

    func initialize(client: String = "test-agent", version: String = "2025-06-18") throws -> JSONValue {
        let r = try request("initialize", .object([
            "protocolVersion": .string(version),
            "capabilities": .object([:]),
            "clientInfo": .object(["name": .string(client), "version": .string("1.0")]),
        ]))
        notify("notifications/initialized")
        return r
    }
}

final class MCPTests: CLITestCase {
    static let expectedTools: Set<String> = [
        "list_boards", "read_board", "create_board", "add_items", "update_items", "connect", "disconnect", "delete",
        "apply_plan", "auto_layout", "search", "recent_activity", "undo_batch", "get_tree", "list_items", "get_item",
        "neighbors", "backlinks", "find_path", "link_board", "move_board", "refresh_link",
        "list_folders", "create_folder", "rename_folder", "move_folder", "delete_folder",
    ]

    func test_mcpSession_initializeListAndCallTools() throws {
        let mcp = try MCPSession(test: self)
        defer { mcp.close() }

        // initialize
        let initResponse = try mcp.initialize(client: "claude-code")
        let info = try XCTUnwrap(initResponse["result"])
        XCTAssertEqual(info["protocolVersion"]?.stringValue, "2025-06-18")
        XCTAssertEqual(info["serverInfo"]?["name"]?.stringValue, "lienzo")
        XCTAssertEqual(info["serverInfo"]?["version"]?.stringValue, LienzoVersion.current)
        XCTAssertNotNil(info["capabilities"]?["tools"])
        XCTAssertNotNil(info["capabilities"]?["resources"])
        XCTAssertFalse(info["instructions"]?.stringValue?.isEmpty ?? true)

        XCTAssertEqual(try mcp.request("ping")["result"], .object([:]))

        // tools/list: every tool with an object inputSchema and a real description.
        let tools = try XCTUnwrap(try mcp.request("tools/list")["result"]?["tools"]?.arrayValue)
        XCTAssertEqual(Set(tools.compactMap { $0["name"]?.stringValue }), Self.expectedTools)
        for t in tools {
            let name = t["name"]?.stringValue ?? "?"
            XCTAssertEqual(t["inputSchema"]?["type"]?.stringValue, "object", name)
            XCTAssertNotNil(t["inputSchema"]?["properties"]?.objectValue, name)
            XCTAssertGreaterThan(t["description"]?.stringValue?.count ?? 0, 60, name)
            for req in t["inputSchema"]?["required"]?.array.compactMap(\.stringValue) ?? [] {
                XCTAssertNotNil(t["inputSchema"]?["properties"]?[req], "\(name).\(req) is required but undefined")
            }
            XCTAssertNotNil(t["annotations"]?["readOnlyHint"]?.boolValue, name)
        }

        // Writes: create_board, add_items, apply_plan.
        let created = try mcp.callJSON("create_board", ["title": .string("Agente"), "intent": .string("workspace")])
        let boardId = try XCTUnwrap(created["board"]?["id"]?.stringValue)
        let added = try mcp.callJSON("add_items", [
            "board": .string("Agente"),
            "intent": .string("seed"),
            "items": .array([
                .object(["text": .string("Seed idea"), "ref": .string("seed"), "color": .string("yellow")]),
                .object(["kind": .string("column"), "title": .string("Backlog"), "ref": .string("col")]),
                .object(["text": .string("In column"), "in": .string("$col")]),
                .object(["url": .string("https://example.com"), "title": .string("Example site"), "near": .string("$seed")]),
            ]),
        ])
        XCTAssertEqual(added["status"]?.stringValue, "applied")
        let addedItems = added["items"]?.array ?? []
        XCTAssertEqual(addedItems.map { $0["kind"]?.stringValue ?? "" }, ["note", "column", "note", "link"])
        let seed = try XCTUnwrap(added["refs"]?["seed"]?.stringValue)

        let applied = try mcp.callJSON("apply_plan", [
            "board": .string(boardId),
            "intent": .string("map"),
            "plan": .array([
                .object(["op": .string("add"), "text": .string("Child A"), "ref": .string("a"), "near": .string(seed)]),
                .object(["op": .string("add"), "text": .string("Child B"), "ref": .string("b"), "near": .string("$a"), "dir": .string("below")]),
                .object(["op": .string("connect"), "from": .string(seed), "to": .string("$a"), "label": .string("has")]),
                .object(["op": .string("connect"), "from": .string("$a"), "to": .string("$b"), "label": .string("then")]),
                .object(["op": .string("board_new"), "title": .string("Deep"), "ref": .string("deep")]),
                .object(["op": .string("add"), "board": .string("$deep"), "text": .string("Far away"), "ref": .string("far")]),
                .object(["op": .string("link"), "to": .string("$far"), "near": .string("$b"), "ref": .string("lnk")]),
            ]),
        ])
        let a = try XCTUnwrap(applied["refs"]?["a"]?.stringValue)
        let b = try XCTUnwrap(applied["refs"]?["b"]?.stringValue)
        let far = try XCTUnwrap(applied["refs"]?["far"]?.stringValue)
        let planBatch = try XCTUnwrap(applied["batch"]?.stringValue)
        XCTAssertEqual(applied["changes"]?.int, 8)

        // Each tool call is one batch with actor agent:<clientInfo.name> and the given intent.
        let activity = try mcp.callJSON("recent_activity", ["board": .string(boardId), "limit": .integer(10)])
        let batches = activity.array.compactMap { $0["batch"] }
        XCTAssertEqual(batches.count, 3)
        XCTAssertTrue(batches.allSatisfy { $0["actor"]?.stringValue == "agent:claude-code" })
        XCTAssertEqual(batches.first?["id"]?.stringValue, planBatch)
        XCTAssertEqual(batches.compactMap { $0["intent"]?.stringValue }, ["map", "seed", "workspace"])

        // Navigation.
        let neighbors = try mcp.callJSON("neighbors", ["ref": .string(seed), "depth": .integer(2), "dir": .string("out")])
        let reached = Set(neighbors.array.compactMap { $0["node"]?["id"]?.stringValue })
        XCTAssertTrue(reached.isSuperset(of: [a, b]), "\(reached)")
        let path = try mcp.callJSON("find_path", ["from": .string(seed), "to": .string(far)])
        XCTAssertEqual(path.array.first?["node"]?["id"]?.stringValue, seed)
        XCTAssertEqual(path.array.last?["node"]?["id"]?.stringValue, far)
        let back = try mcp.callJSON("backlinks", ["ref": .string(far)])
        XCTAssertEqual(back.array.first?["kind"]?.stringValue, "ref")
        let tree = try mcp.callJSON("get_tree", ["path": .string("/Agente")])
        XCTAssertEqual(tree.array.first?["children"]?.array.first?["title"]?.stringValue, "Deep")
        let list = try mcp.callJSON("list_items", ["board": .string("Agente")])
        XCTAssertEqual(list["items"]?.array.count, 8)
        let item = try mcp.callJSON("get_item", ["item": .string(a)])
        XCTAssertEqual(item["title"]?.stringValue, "Child A")
        let found = try mcp.callJSON("search", ["query": .string("far away")])
        XCTAssertTrue(found.array.contains { $0["id"]?.stringValue == far }, found.description)

        // read_board: markdown by default, JSON on request.
        let md = try mcp.call("read_board", ["board": .string("/Agente")])
        XCTAssertFalse(md.isError)
        XCTAssertTrue(md.text.hasPrefix("# Agente"))
        XCTAssertTrue(md.text.contains("`\(a)`"))
        let full = try mcp.callJSON("read_board", ["board": .string("/Agente"), "format": .string("json"), "depth": .integer(1)])
        XCTAssertEqual(full["linked"]?.array.first?["path"]?.stringValue, "/Agente/Deep")

        // Updates, connections, layout, deletion, undo.
        let updated = try mcp.callJSON("update_items", ["items": .array([
            .object(["id": .string(a), "text": .string("Child A*"), "color": .string("green")]),
            .object(["id": .string(b), "column": .string("Backlog")]),
        ])])
        XCTAssertEqual(updated["items"]?.array.first?["color"]?.stringValue, "green")
        XCTAssertNotNil(updated["items"]?.array.last?["parentItemId"]?.stringValue)
        let conn = try mcp.callJSON("connect", ["from": .string(b), "to": .string(seed), "label": .string("back")])
        let connId = try XCTUnwrap(conn["connection"]?["id"]?.stringValue)
        _ = try mcp.callJSON("disconnect", ["id": .string(connId)])
        let laid = try mcp.callJSON("auto_layout", ["board": .string(boardId), "mode": .string("tree"), "items": .array([.string(seed), .string(a)])])
        XCTAssertEqual(laid["moved"]?.int, 2)
        let deleted = try mcp.callJSON("delete", ["ids": .array([.string(a)])])
        XCTAssertEqual(deleted["deleted"]?["items"]?.array.first?.stringValue, a)
        let undone = try mcp.callJSON("undo_batch", ["batch": .string(try XCTUnwrap(deleted["batch"]?.stringValue))])
        XCTAssertEqual(undone["undoneStatus"]?.stringValue, "undone")
        XCTAssertNotNil(try mcp.callJSON("get_item", ["item": .string(a)])["item"])

        // Boards: link_board and move_board (cycle -> tool error).
        let other = try mcp.callJSON("create_board", ["title": .string("Other")])
        let linked = try mcp.callJSON("link_board", ["board": .string("Other"), "to": .string("/Agente#Seed idea")])
        XCTAssertEqual(linked["item"]?["content"]?["linkedItemId"]?.stringValue, seed)
        let cycle = try mcp.call("move_board", ["board": .string("Agente"), "parent": .string("/Agente/Deep")])
        XCTAssertTrue(cycle.isError)
        XCTAssertTrue(cycle.text.contains("\"cycle\""))
        let moved = try mcp.callJSON("move_board", ["board": .string("Other"), "parent": .string("Agente")])
        XCTAssertEqual(moved["path"]?.stringValue, "/Agente/Other")
        XCTAssertEqual(other["board"]?["id"], moved["board"]?["id"])
        XCTAssertEqual(try mcp.callJSON("list_boards", [:]).array.count, 3)

        // Resources: one per board, markdown.
        let resources = try XCTUnwrap(try mcp.request("resources/list")["result"]?["resources"]?.arrayValue)
        XCTAssertEqual(resources.count, 3)
        let uri = "lienzo://board/\(boardId)"
        XCTAssertTrue(resources.contains { $0["uri"]?.stringValue == uri && $0["mimeType"]?.stringValue == "text/markdown" })
        let read = try mcp.request("resources/read", .object(["uri": .string(uri)]))
        let contents = try XCTUnwrap(read["result"]?["contents"]?.arrayValue?.first)
        XCTAssertEqual(contents["uri"]?.stringValue, uri)
        XCTAssertTrue(contents["text"]?.stringValue?.hasPrefix("# Agente") == true)
        let missing = try mcp.request("resources/read", .object(["uri": .string("lienzo://board/nonexistent")]))
        XCTAssertEqual(missing["error"]?["code"]?.int, -32002)
        XCTAssertNotNil(try mcp.request("resources/templates/list")["result"]?["resourceTemplates"])

        // The CLI sees the same library and the agent's actor.
        XCTAssertEqual(ok("ls", "Agente")["items"]?.array.count, 9)
        XCTAssertEqual(ok("batches", "--by", "claude-code").array.count, 12)
    }

    func test_mcpErrors_toolErrorsAreResults_protocolErrorsAreRPCErrors() throws {
        let mcp = try MCPSession(test: self)
        defer { mcp.close() }
        _ = try mcp.initialize()

        let missing = try mcp.call("get_item", ["item": .string("nothing-here")])
        XCTAssertTrue(missing.isError)
        let err = try LienzoJSON.decoder.decode(JSONValue.self, from: Data(missing.text.utf8))
        XCTAssertEqual(err["error"]?["code"]?.stringValue, "not_found")

        let badArgs = try mcp.call("read_board", [:])
        XCTAssertTrue(badArgs.isError)
        XCTAssertTrue(badArgs.text.contains("board"))

        let badPlan = try mcp.call("apply_plan", ["board": .string("/"), "plan": .array([])])
        XCTAssertTrue(badPlan.isError)

        _ = try mcp.callJSON("create_board", ["title": .string("RO")])
        ok("board", "permission", "RO", "readonly")
        let ro = try mcp.call("add_items", ["board": .string("RO"), "items": .array([.object(["text": .string("x")])])])
        XCTAssertTrue(ro.isError)
        XCTAssertTrue(ro.text.contains("\"readonly\""))

        let unknownTool = try mcp.request("tools/call", .object(["name": .string("nope"), "arguments": .object([:])]))
        XCTAssertEqual(unknownTool["error"]?["code"]?.int, -32602)
        XCTAssertEqual(try mcp.request("does/not/exist")["error"]?["code"]?.int, -32601)

        mcp.send(raw: "{this is not json")
        let parseError = try mcp.readMessage()
        XCTAssertEqual(parseError["error"]?["code"]?.int, -32700)
        XCTAssertEqual(parseError["id"], .null)

        // The server keeps working after errors.
        XCTAssertEqual(try mcp.request("ping")["result"], .object([:]))
    }

    func test_mcpInitialize_fallsBackToLatestProtocolVersion_andDryRun() throws {
        let mcp = try MCPSession(test: self)
        defer { mcp.close() }
        let r = try mcp.initialize(version: "1999-01-01")
        XCTAssertEqual(r["result"]?["protocolVersion"]?.stringValue, "2025-06-18")

        let older = try MCPSession(test: self)
        defer { older.close() }
        XCTAssertEqual(try older.initialize(version: "2025-03-26")["result"]?["protocolVersion"]?.stringValue, "2025-03-26")

        _ = try mcp.callJSON("create_board", ["title": .string("Dry")])
        let dry = try mcp.callJSON("apply_plan", ["board": .string("Dry"), "dryRun": .bool(true),
                                                  "plan": .array([.object(["op": .string("add"), "text": .string("x")])])])
        XCTAssertEqual(dry["dryRun"]?.boolValue, true)
        XCTAssertEqual(items("Dry").count, 0)
    }

    func test_mcp_actorOverrideFlag() throws {
        let mcp = try MCPSession(test: self, args: ["--actor", "robot"])
        defer { mcp.close() }
        _ = try mcp.initialize(client: "ignored")
        _ = try mcp.callJSON("create_board", ["title": .string("Mine")])
        XCTAssertEqual(ok("activity", "--limit", "1").array.first?["batch"]?["actor"]?.stringValue, "agent:robot")
    }

    /// Text elements with their own size: `fontSize` in add_items (alone it makes free text), update_items (null resets),
    /// and the tools' schemas.
    func test_mcp_fontSize() throws {
        let mcp = try MCPSession(test: self)
        defer { mcp.close() }
        _ = try mcp.initialize()
        let tools = try XCTUnwrap(try mcp.request("tools/list")["result"]?["tools"]?.arrayValue)
        let update = try XCTUnwrap(tools.first { $0["name"]?.stringValue == "update_items" })
        XCTAssertEqual(update["inputSchema"]?["properties"]?["items"]?["items"]?["properties"]?["fontSize"]?["maximum"]?.doubleValue, 400)
        _ = try mcp.callJSON("create_board", ["title": .string("Rótulos")])
        let added = try mcp.callJSON("add_items", ["board": .string("Rótulos"), "items": .array([
            .object(["text": .string("# Plan"), "fontSize": .number(36), "ref": .string("h")]),
        ])])
        let id = try XCTUnwrap(added["refs"]?["h"]?.stringValue)
        var card = try mcp.callJSON("get_item", ["item": .string(id)])
        XCTAssertEqual(card["item"]?["content"]?["fontSize"]?.doubleValue, 36)
        XCTAssertEqual(card["item"]?["content"]?["look"]?.stringValue, "text")
        _ = try mcp.callJSON("update_items", ["items": .array([.object(["id": .string(id), "fontSize": .null])])])
        card = try mcp.callJSON("get_item", ["item": .string(id)])
        XCTAssertNil(card["item"]?["content"]?["fontSize"])
        let refused = try mcp.call("update_items", ["items": .array([.object(["id": .string(id), "fontSize": .number(2)])])])
        XCTAssertTrue(refused.isError)
        XCTAssertTrue(refused.text.contains("fontSize must be between 8 and 400"), refused.text)
    }
}

