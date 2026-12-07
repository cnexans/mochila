import Foundation
import LienzoCore

/// Typed access to `tools/call` arguments. Type errors become `invalid` tool errors that name the argument.
struct ToolArguments {
    let raw: [String: JSONValue]

    init(_ value: JSONValue?) throws {
        switch value {
        case nil, .null?: raw = [:]
        case .object(let o)?: raw = o
        default: throw LienzoError(.invalid, "arguments must be an object")
        }
    }

    func has(_ key: String) -> Bool { raw[key] != nil }

    /// Present and explicitly null.
    func isNull(_ key: String) -> Bool { raw[key]?.isNull == true }

    func string(_ key: String) throws -> String? {
        guard let v = raw[key], !v.isNull else { return nil }
        switch v {
        case .string(let s): return s
        case .number, .bool: return v.stringValue
        default: throw LienzoError(.invalid, "argument '\(key)' must be a string")
        }
    }

    func requireString(_ key: String) throws -> String {
        guard let s = try string(key), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LienzoError(.invalid, "missing required argument '\(key)'")
        }
        return s
    }

    func double(_ key: String) throws -> Double? {
        guard let v = raw[key], !v.isNull else { return nil }
        guard let d = v.doubleValue, d.isFinite else { throw LienzoError(.invalid, "argument '\(key)' must be a number") }
        return d
    }

    func int(_ key: String) throws -> Int? {
        guard let d = try double(key) else { return nil }
        guard d.rounded() == d else { throw LienzoError(.invalid, "argument '\(key)' must be an integer") }
        guard abs(d) <= Geometry.maxIntegerField, let i = Int(exactly: d) else {
            throw LienzoError(.invalid, "argument '\(key)' is out of range")
        }
        return i
    }

    func bool(_ key: String) throws -> Bool? {
        guard let v = raw[key], !v.isNull else { return nil }
        guard let b = v.boolValue else { throw LienzoError(.invalid, "argument '\(key)' must be a boolean") }
        return b
    }

    /// Array of strings; a single string is accepted as a one-element array.
    func strings(_ key: String) throws -> [String]? {
        guard let v = raw[key], !v.isNull else { return nil }
        if case .string(let s) = v { return [s] }
        guard let a = v.arrayValue else { throw LienzoError(.invalid, "argument '\(key)' must be an array of strings") }
        return try a.map {
            guard let s = $0.stringValue else { throw LienzoError(.invalid, "argument '\(key)' must contain only strings") }
            return s
        }
    }

    func objects(_ key: String) throws -> [[String: JSONValue]]? {
        guard let v = raw[key], !v.isNull else { return nil }
        guard let a = v.arrayValue else { throw LienzoError(.invalid, "argument '\(key)' must be an array of objects") }
        return try a.enumerated().map { i, e in
            guard let o = e.objectValue else { throw LienzoError(.invalid, "\(key)[\(i)] must be an object") }
            return o
        }
    }

    func enumValue<E: RawRepresentable>(_ key: String, _ type: E.Type) throws -> E? where E.RawValue == String {
        guard let s = try string(key) else { return nil }
        guard let e = E(rawValue: s.lowercased()) else {
            throw LienzoError(.invalid, "argument '\(key)' has an unsupported value '\(s)'")
        }
        return e
    }

    func color(_ key: String = "color") throws -> ItemColor?? {
        guard has(key) else { return nil }
        if isNull(key) { return .some(nil) }
        return try Parse.color(try string(key))
    }
}
