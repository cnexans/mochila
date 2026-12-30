import Foundation
import LienzoCore

/// Tiny JSON Schema builder for MCP tool `inputSchema`s.
enum Schema {
    static func object(_ properties: [String: JSONValue], required: [String] = [], description: String? = nil) -> JSONValue {
        var o: [String: JSONValue] = ["type": .string("object"), "properties": .object(properties)]
        if !required.isEmpty { o["required"] = .array(required.map { .string($0) }) }
        if let description { o["description"] = .string(description) }
        return .object(o)
    }

    static func string(_ description: String, enum values: [String]? = nil, default def: String? = nil) -> JSONValue {
        var o: [String: JSONValue] = ["type": .string("string"), "description": .string(description)]
        if let values { o["enum"] = .array(values.map { .string($0) }) }
        if let def { o["default"] = .string(def) }
        return .object(o)
    }

    static func integer(_ description: String, minimum: Int? = nil, maximum: Int? = nil, default def: Int? = nil) -> JSONValue {
        var o: [String: JSONValue] = ["type": .string("integer"), "description": .string(description)]
        if let minimum { o["minimum"] = .int(minimum) }
        if let maximum { o["maximum"] = .int(maximum) }
        if let def { o["default"] = .int(def) }
        return .object(o)
    }

    static func number(_ description: String, exclusiveMinimum: Double? = nil, minimum: Double? = nil, maximum: Double? = nil) -> JSONValue {
        var o: [String: JSONValue] = ["type": .string("number"), "description": .string(description)]
        if let exclusiveMinimum { o["exclusiveMinimum"] = .number(exclusiveMinimum) }
        if let minimum { o["minimum"] = .number(minimum) }
        if let maximum { o["maximum"] = .number(maximum) }
        return .object(o)
    }

    static func boolean(_ description: String, default def: Bool? = nil) -> JSONValue {
        var o: [String: JSONValue] = ["type": .string("boolean"), "description": .string(description)]
        if let def { o["default"] = .bool(def) }
        return .object(o)
    }

    static func array(_ items: JSONValue, _ description: String, minItems: Int? = nil) -> JSONValue {
        var o: [String: JSONValue] = ["type": .string("array"), "items": items, "description": .string(description)]
        if let minItems { o["minItems"] = .int(minItems) }
        return .object(o)
    }

    /// Nullable string (`null` clears the value).
    static func nullableString(_ description: String, enum values: [String]? = nil) -> JSONValue {
        var o: [String: JSONValue] = ["type": .array([.string("string"), .string("null")]), "description": .string(description)]
        if let values { o["enum"] = .array(values.map { .string($0) } + [.null]) }
        return .object(o)
    }

    // MARK: Shared fragments

    static let boardRef = "Board reference: path like \"/Research/Launch Q1\" (titles from the root, case-insensitive), board id, unique id prefix (>= 4 chars), unique board title, or lienzo://b/<id> deep link."
    static let cardRef = "Card reference: card id, unique id prefix, \"<board>#<card title or id>\", lienzo://b/<board>#<card> deep link, or (where a board is implied) a card title on that board."
    static let folderRef = "Folder reference: folder path like \"/Research/Papers\" (folder titles from the root, case-insensitive; folders are not part of board paths), folder id, unique id prefix (>= 4 chars), or unique folder title."
    static let nodeRef = "Board or card reference (path, id, id prefix, title, <board>#<card>, or lienzo:// deep link)."
    static let colors = ["white", "yellow", "green", "blue", "red", "purple", "default"]
    static let colorHint = "Card color. Conventions: yellow = idea, green = decision, red = risk, purple = question; default/null = plain."

    static let fontSizeHint = "Text elements: size of the letters in px at 100 % zoom (8–400, default 18); 36–72 makes a heading."

    static let elementHint = "note: draw it as a sticky note, free text, a diagram shape or a system piece (queue, database, server…). Default note = plain card."

    static var intent: JSONValue {
        string("One short sentence saying why you are making this change (e.g. \"map of the Q1 launch risks\"). Shown to the user in the activity panel next to Undo; always set it.")
    }
}
