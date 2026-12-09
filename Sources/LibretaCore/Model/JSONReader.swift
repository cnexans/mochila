import Foundation

/// Strict typed access to a JSON object with Spanish errors (`invalid`), used to validate stored and imported JSON.
/// Unknown keys are ignored (and therefore dropped when the value is written back).
struct JSONReader {
    let object: [String: JSONValue]
    /// Where this object lives, for messages ("papel", "elemento abc…").
    let context: String

    init(_ value: JSONValue?, _ context: String) throws {
        guard let o = value?.objectValue else { throw LibretaError(.invalid, "\(context): se esperaba un objeto JSON") }
        object = o
        self.context = context
    }

    func fail(_ key: String, _ what: String) -> LibretaError {
        LibretaError(.invalid, "\(context): \(key) \(what)")
    }

    func has(_ key: String) -> Bool {
        if let v = object[key], !v.isNull { return true }
        return false
    }

    func string(_ key: String) throws -> String {
        guard let s = object[key]?.stringValue else { throw fail(key, "debe ser un texto") }
        return s
    }

    func optionalString(_ key: String) throws -> String? {
        guard has(key) else { return nil }
        return try string(key)
    }

    func double(_ key: String) throws -> Double {
        guard let d = object[key]?.doubleValue, d.isFinite else { throw fail(key, "debe ser un número") }
        return d
    }

    func double(_ key: String, in range: ClosedRange<Double>) throws -> Double {
        let d = try double(key)
        guard range.contains(d) else { throw fail(key, "fuera de rango (\(CanonicalJSON.number(d)))") }
        return d
    }

    func optionalDouble(_ key: String) throws -> Double? {
        guard has(key) else { return nil }
        return try double(key)
    }

    func int(_ key: String) throws -> Int {
        guard let i = object[key]?.intValue else { throw fail(key, "debe ser un entero") }
        return i
    }

    func int64(_ key: String) throws -> Int64 {
        guard let i = object[key]?.int64Value else { throw fail(key, "debe ser un entero") }
        return i
    }

    func optionalInt64(_ key: String) throws -> Int64? {
        guard has(key) else { return nil }
        return try int64(key)
    }

    func bool(_ key: String) throws -> Bool {
        guard let b = object[key]?.boolValue else { throw fail(key, "debe ser verdadero o falso") }
        return b
    }

    func bool(_ key: String, default d: Bool) throws -> Bool {
        guard has(key) else { return d }
        return try bool(key)
    }

    func array(_ key: String) throws -> [JSONValue] {
        guard let a = object[key]?.arrayValue else { throw fail(key, "debe ser una lista") }
        return a
    }

    func value(_ key: String) -> JSONValue? { object[key] }

    func rect(_ key: String) throws -> Rect {
        let r = try JSONReader(object[key], "\(context).\(key)")
        let lim = Limits.maxCoordinate
        let rect = Rect(x: try r.double("x", in: -lim...lim), y: try r.double("y", in: -lim...lim),
                        w: try r.double("w", in: 0...lim), h: try r.double("h", in: 0...lim))
        return rect
    }

    func color(_ key: String) throws -> String {
        let s = try string(key)
        guard let c = RGBAColor(hex: s) else { throw fail(key, "no es un color #RRGGBB(AA): \(s)") }
        return s.utf8.count == 7 ? c.hexRGB : c.hex
    }

    func enumValue<E: RawRepresentable>(_ key: String, _ type: E.Type) throws -> E where E.RawValue == String {
        let s = try string(key)
        guard let e = E(rawValue: s) else { throw fail(key, "no válido: \(s)") }
        return e
    }
}

/// Global caps of the core (validation of stored, typed and imported data).
public enum Limits {
    /// Largest |coordinate| / size of geometry in page points.
    public static let maxCoordinate: Double = 1_000_000
    /// Titles (notebooks, folders) are trimmed and cut to this many characters.
    public static let maxTitleLength = 200
    /// Markdown of one text element (UTF-8 bytes).
    public static let maxTextBytes = 1_000_000
    /// Cached math SVG of one formula (UTF-8 bytes).
    public static let maxMathSVGBytes = 2_000_000
    /// Formulas cached in one text box (`TextData.math`): more are shown as TeX (`MathTypesetter.tooManyFormulas`).
    public static let maxFormulasPerText = 500
    /// SVG bytes cached in one text box, all formulas together.
    public static let maxMathBytesPerText = 8_000_000
    /// Stroke width bounds in points (the UI offers 0.2–24; lasso scaling may go beyond).
    public static let strokeWidthRange: ClosedRange<Double> = 0.05...500
    /// Text size bounds in points.
    public static let textSizeRange: ClosedRange<Double> = 1...1000
}
