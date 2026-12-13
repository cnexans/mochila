import Foundation
import LibretaCore

/// Strict typed access to a JSON object with Spanish `invalid` errors, for stored and imported JSON (locators,
/// anchors, covers, `.lecturas` manifests). Unknown keys are ignored.
struct JSONFields {
    let object: [String: JSONValue]
    let context: String

    init(_ value: JSONValue?, _ context: String) throws {
        guard let o = value?.objectValue else { throw LibretaError(.invalid, "\(context): se esperaba un objeto JSON") }
        object = o
        self.context = context
    }

    func fail(_ key: String, _ what: String) -> LibretaError { LibretaError(.invalid, "\(context): \(key) \(what)") }

    func has(_ key: String) -> Bool { object[key].map { !$0.isNull } ?? false }

    func value(_ key: String) -> JSONValue? { object[key] }

    func string(_ key: String) throws -> String {
        guard let s = object[key]?.stringValue else { throw fail(key, "debe ser un texto") }
        return s
    }

    func optionalString(_ key: String) throws -> String? {
        guard has(key) else { return nil }
        return try string(key)
    }

    func double(_ key: String, in range: ClosedRange<Double>? = nil) throws -> Double {
        guard let d = object[key]?.doubleValue, d.isFinite else { throw fail(key, "debe ser un número") }
        if let range, !range.contains(d) { throw fail(key, "está fuera de rango") }
        return d
    }

    func optionalDouble(_ key: String, in range: ClosedRange<Double>? = nil) throws -> Double? {
        guard has(key) else { return nil }
        return try double(key, in: range)
    }

    /// An integer (a JSON number without fraction) within `range`.
    func int(_ key: String, in range: ClosedRange<Int>? = nil) throws -> Int {
        guard let d = object[key]?.doubleValue, d.isFinite, d == d.rounded(), abs(d) < 9.0e15 else {
            throw fail(key, "debe ser un número entero")
        }
        let i = Int(d)
        if let range, !range.contains(i) { throw fail(key, "está fuera de rango") }
        return i
    }

    func optionalInt(_ key: String, in range: ClosedRange<Int>? = nil) throws -> Int? {
        guard has(key) else { return nil }
        return try int(key, in: range)
    }

    func int64(_ key: String) throws -> Int64 { Int64(try int(key)) }

    func optionalInt64(_ key: String) throws -> Int64? { try optionalInt(key).map(Int64.init) }

    func bool(_ key: String) throws -> Bool {
        guard case .bool(let b)? = object[key] else { throw fail(key, "debe ser verdadero o falso") }
        return b
    }

    func bool(_ key: String, default d: Bool) throws -> Bool { has(key) ? try bool(key) : d }

    func array(_ key: String) throws -> [JSONValue] {
        guard let a = object[key]?.arrayValue else { throw fail(key, "debe ser una lista") }
        return a
    }

    /// A list of integers within `range`, at most `maxCount` long.
    func intArray(_ key: String, in range: ClosedRange<Int>, maxCount: Int) throws -> [Int] {
        let a = try array(key)
        guard a.count <= maxCount else { throw fail(key, "es demasiado larga") }
        return try a.map { v in
            guard let d = v.doubleValue, d == d.rounded(), d >= Double(range.lowerBound), d <= Double(range.upperBound) else {
                throw fail(key, "debe tener números enteros en rango")
            }
            return Int(d)
        }
    }
}

extension JSONValue {
    public static func optionalString(_ s: String?) -> JSONValue { s.map(JSONValue.string) ?? .null }
    public static func optionalInt(_ i: Int?) -> JSONValue { i.map(JSONValue.int) ?? .null }
    public static func optionalInt64(_ i: Int64?) -> JSONValue { i.map(JSONValue.int64) ?? .null }
    public static func optionalNumber(_ d: Double?) -> JSONValue { d.map(JSONValue.number) ?? .null }
}

/// Rounds half away from zero to 0.01 (`-0` → 0), the precision of every coordinate in layouts and anchors.
public func round2(_ v: Double) -> Double {
    let r = (v * 100).rounded(.toNearestOrAwayFromZero) / 100
    return r == 0 ? 0 : r
}
