import Foundation
import LienzoCore

/// MCP server over stdio: JSON-RPC 2.0, one message per line (no embedded newlines).
///
/// Methods: `initialize`, `notifications/initialized`, `ping`, `tools/list`, `tools/call`, `resources/list`,
/// `resources/templates/list`, `resources/read`. Tool failures are returned as results with `isError: true`
/// and the `{"error":{...}}` JSON as text; protocol failures as JSON-RPC errors.
final class MCPServer {
    static let supportedProtocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]
    static let latestProtocolVersion = "2025-06-18"

    static let instructions = """
    Lienzo is the user's visual board app (notes, links, images, YouTube videos, columns, nested boards). \
    These tools read and edit the same library the user sees live in the app. Workflow: (1) find the board with \
    list_boards / get_tree / search; (2) read_board (md) before writing; (3) write with apply_plan (several ops, one \
    undoable batch) or add_items / update_items / connect; always pass a short intent. Place new cards near related \
    ones; never move or delete the user's cards unless asked. Colors: yellow idea, green decision, red risk, purple \
    question. Split large topics into child boards and use reference cards (link_board) instead of duplicating. \
    Errors come back as {"error":{"code","message","hint"}}; code readonly means the board forbids agent edits; \
    status "pending" means the user must accept your batch in the app.
    """

    private let location: LibraryLocation
    private let actorOverride: String?
    private let defaultIntent: String?
    private let fetchMetadata: Bool
    private var store: LienzoStore?
    private(set) var clientName: String?
    private(set) var protocolVersion = MCPServer.latestProtocolVersion
    private let output: (String) -> Bool

    init(location: LibraryLocation, actorOverride: String?, defaultIntent: String?, fetchMetadata: Bool,
         output: @escaping (String) -> Bool = Console.tryOut) {
        self.location = location
        self.actorOverride = actorOverride
        self.defaultIntent = defaultIntent
        self.fetchMetadata = fetchMetadata
        self.output = output
    }

    /// Actor of tool-call batches: `--actor` if given, else `agent:<clientInfo.name>`.
    var actor: String {
        if let actorOverride { return actorOverride }
        let name = (clientName ?? "mcp").trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = name.isEmpty ? "mcp" : name
        return cleaned.hasPrefix("agent:") ? cleaned : "agent:\(cleaned)"
    }

    /// Reads requests from stdin until EOF.
    func run() {
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let response = handle(line: trimmed) {
                guard output(Console.jsonLine(response)) else { return }
            }
        }
    }

    // MARK: - Dispatch

    /// Handles one line (a message or a batch array); returns the response to write, if any.
    func handle(line: String) -> JSONValue? {
        let message: JSONValue
        do {
            message = try LienzoJSON.decoder.decode(JSONValue.self, from: Data(line.utf8))
        } catch {
            return Self.errorResponse(id: .null, code: -32700, message: "Parse error: \(error.localizedDescription)")
        }
        if case .array(let batch) = message {
            guard !batch.isEmpty else { return Self.errorResponse(id: .null, code: -32600, message: "Invalid Request: empty batch") }
            let responses = batch.compactMap(handle(message:))
            return responses.isEmpty ? nil : .array(responses)
        }
        return handle(message: message)
    }

    func handle(message: JSONValue) -> JSONValue? {
        guard case .object(let o) = message else {
            return Self.errorResponse(id: .null, code: -32600, message: "Invalid Request: expected an object")
        }
        let id = o["id"]
        // JSON-RPC 2.0: an id is a string or a number; only an ABSENT id makes a notification.
        let validId: JSONValue?
        switch id {
        case .string?, .number?: validId = id
        default: validId = nil
        }
        guard case .string(let method)? = o["method"] else {
            // A response from the client (we never send requests) or garbage: ignore responses, reject the rest.
            if o["result"] != nil || o["error"] != nil { return nil }
            return Self.errorResponse(id: validId ?? .null, code: -32600, message: "Invalid Request: missing method")
        }
        guard case .string("2.0")? = o["jsonrpc"] else {
            if id == nil { return nil }
            return Self.errorResponse(id: validId ?? .null, code: -32600, message: "Invalid Request: jsonrpc must be \"2.0\"")
        }
        let params = o["params"]
        guard let id else {
            handleNotification(method, params: params)
            return nil
        }
        guard validId != nil else {
            return Self.errorResponse(id: .null, code: -32600, message: "Invalid Request: id must be a string or a number")
        }
        do {
            let result = try dispatch(method, params: params)
            return .object(["jsonrpc": .string("2.0"), "id": id, "result": result])
        } catch let e as RPCError {
            return Self.errorResponse(id: id, code: e.code, message: e.message, data: e.data)
        } catch {
            return Self.errorResponse(id: id, code: -32603, message: "Internal error: \(error)")
        }
    }

    struct RPCError: Error {
        var code: Int
        var message: String
        var data: JSONValue?
    }

    static func errorResponse(id: JSONValue, code: Int, message: String, data: JSONValue? = nil) -> JSONValue {
        var err: [String: JSONValue] = ["code": .int(code), "message": .string(message)]
        if let data { err["data"] = data }
        return .object(["jsonrpc": .string("2.0"), "id": id, "error": .object(err)])
    }

    private func handleNotification(_ method: String, params: JSONValue?) {
        // notifications/initialized, notifications/cancelled, notifications/roots/list_changed…: nothing to do.
    }

    private func dispatch(_ method: String, params: JSONValue?) throws -> JSONValue {
        switch method {
        case "initialize": return initialize(params)
        case "ping": return .object([:])
        case "tools/list": return .object(["tools": .array(MCPTools.all.map(\.listing))])
        case "tools/call": return try callTool(params)
        case "resources/list": return try listResources()
        case "resources/templates/list": return listResourceTemplates()
        case "resources/read": return try readResource(params)
        default: throw RPCError(code: -32601, message: "Method not found: \(method)")
        }
    }

    // MARK: - Lifecycle

    private func initialize(_ params: JSONValue?) -> JSONValue {
        if let name = params?["clientInfo"]?["name"]?.stringValue { clientName = name }
        if let requested = params?["protocolVersion"]?.stringValue, Self.supportedProtocolVersions.contains(requested) {
            protocolVersion = requested
        } else {
            protocolVersion = Self.latestProtocolVersion
        }
        return .object([
            "protocolVersion": .string(protocolVersion),
            "capabilities": .object([
                "tools": .object(["listChanged": .bool(false)]),
                "resources": .object(["listChanged": .bool(false), "subscribe": .bool(false)]),
            ]),
            "serverInfo": .object(["name": .string("lienzo"), "title": .string("Lienzo"), "version": .string(LienzoVersion.current)]),
            "instructions": .string(Self.instructions),
        ])
    }

    private func openStore() throws -> LienzoStore {
        if let store { return store }
        let s = try LienzoStore(location: location)
        store = s
        return s
    }

    // MARK: - Tools

    private func callTool(_ params: JSONValue?) throws -> JSONValue {
        guard let name = params?["name"]?.stringValue else {
            throw RPCError(code: -32602, message: "Invalid params: tools/call needs a tool name")
        }
        guard let tool = MCPTools.byName[name] else {
            throw RPCError(code: -32602, message: "Unknown tool: \(name)",
                           data: .object(["tools": .array(MCPTools.all.map { .string($0.name) })]))
        }
        do {
            let args = try ToolArguments(params?["arguments"])
            let store = try openStore()
            let intent = try args.string("intent").flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            let service = LienzoService(store: store, actor: actor, intent: intent ?? defaultIntent, fetchMetadata: fetchMetadata)
            let text = try tool.handler(args, service)
            return Self.toolResult(text, isError: false)
        } catch {
            let e = LienzoError.wrap(error)
            return Self.toolResult(Console.jsonLine(e.jsonObject), isError: true)
        }
    }

    static func toolResult(_ text: String, isError: Bool) -> JSONValue {
        .object(["content": .array([.object(["type": .string("text"), "text": .string(text)])]), "isError": .bool(isError)])
    }

    // MARK: - Resources

    static let resourcePrefix = "lienzo://board/"

    private func listResources() throws -> JSONValue {
        let store = try rpcStore()
        let list = try rpc { try store.boardList() }
        let resources: [JSONValue] = list.map { e in
            .object([
                "uri": .string(Self.resourcePrefix + e.board.id),
                "name": .string(e.path),
                "title": .string(e.board.title),
                "description": .string("Board \(e.path) · \(e.itemCount) cards · \(e.childCount) sub-boards · permission \(e.board.permission.rawValue)"),
                "mimeType": .string("text/markdown"),
            ])
        }
        return .object(["resources": .array(resources)])
    }

    private func listResourceTemplates() -> JSONValue {
        .object(["resourceTemplates": .array([.object([
            "uriTemplate": .string(Self.resourcePrefix + "{boardId}"),
            "name": .string("board"),
            "title": .string("Lienzo board"),
            "description": .string("Markdown outline of a board: cards with ids grouped by column, and connections."),
            "mimeType": .string("text/markdown"),
        ])])])
    }

    private func readResource(_ params: JSONValue?) throws -> JSONValue {
        guard let uri = params?["uri"]?.stringValue else {
            throw RPCError(code: -32602, message: "Invalid params: resources/read needs a uri")
        }
        var boardId: String?
        if uri.hasPrefix(Self.resourcePrefix) {
            boardId = String(uri.dropFirst(Self.resourcePrefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        } else if let link = DeepLink.parse(uri) {
            boardId = link.boardId
        }
        guard let boardId, !boardId.isEmpty else {
            throw RPCError(code: -32002, message: "Resource not found: \(uri)", data: .object(["uri": .string(uri)]))
        }
        let store = try rpcStore()
        guard try rpc({ try store.board(boardId) }) != nil else {
            throw RPCError(code: -32002, message: "Resource not found: \(uri)", data: .object(["uri": .string(uri)]))
        }
        let md = try rpc { try store.renderMarkdown(boardId: boardId, wikiIssues: true) }
        return .object(["contents": .array([.object([
            "uri": .string(uri), "mimeType": .string("text/markdown"), "text": .string(md),
        ])])])
    }

    private func rpcStore() throws -> LienzoStore {
        try rpc { try openStore() }
    }

    /// Maps core errors in protocol-level methods to JSON-RPC internal errors carrying the Lienzo error.
    private func rpc<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch {
            let e = LienzoError.wrap(error)
            throw RPCError(code: -32603, message: e.message, data: e.jsonObject)
        }
    }
}
