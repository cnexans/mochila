import Foundation

/// A dynamically typed JSON value. Every JSON the core stores (`*_json` columns, the operation log) or exchanges
/// (`.libreta`, conformance fixtures) goes through this type, `JSONParser` and `CanonicalJSON`, so both cores
/// (Swift and Kotlin) produce the same bytes.
public enum JSONValue: Hashable, Sendable, CustomStringConvertible {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var doubleValue: Double? {
        if case .number(let n) = self { return n }
        return nil
    }

    /// The number as an Int when it is integral and within ±2^53.
    public var intValue: Int? {
        guard case .number(let n) = self, n.rounded() == n, abs(n) <= 9_007_199_254_740_992 else { return nil }
        return Int(n)
    }

    public var int64Value: Int64? { intValue.map(Int64.init) }

    public var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    public var isNull: Bool { if case .null = self { return true } else { return false } }

    /// Canonical compact JSON text (`CanonicalJSON.string`).
    public var description: String { CanonicalJSON.string(self) }

    /// Convenience: `.number(Double(i))`.
    public static func int(_ i: Int) -> JSONValue { .number(Double(i)) }
    public static func int64(_ i: Int64) -> JSONValue { .number(Double(i)) }

    /// Parses JSON text (strict, see `JSONParser`).
    public static func parse(_ data: Data) throws -> JSONValue { try JSONParser.parse(data) }
    public static func parse(_ text: String) throws -> JSONValue { try JSONParser.parse(Data(text.utf8)) }
}

/// Strict RFC 8259 parser shared (by specification) with the Kotlin core.
///
/// - UTF-8 input; a leading BOM is rejected.
/// - Nesting deeper than `maxDepth` (512) is rejected.
/// - Duplicate object keys are rejected (a file that says two things is malformed). Keys that are canonically
///   equivalent (the same after NFC, such as «é» precomposed and «e» + U+0301) are duplicates: Swift dictionaries
///   cannot hold both, and the Kotlin core refuses them the same way.
/// - Strings keep every scalar, a leading U+FEFF included (only a BOM before the document is refused).
/// - `\u` escapes must form valid scalars (lone surrogates rejected).
/// - Numbers follow the JSON grammar and must be finite once parsed as Double (`1e400` is rejected).
/// - Trailing non-whitespace is rejected.
///
/// Errors are `LibretaError(.invalid, "JSON no válido: <detail> (byte <offset>)")`.
public enum JSONParser {
    public static let maxDepth = 512

    public static func parse(_ data: Data) throws -> JSONValue {
        try data.withUnsafeBytes { raw -> JSONValue in try parse(raw.bindMemory(to: UInt8.self)) }
    }

    static func parse(_ bytes: UnsafeBufferPointer<UInt8>) throws -> JSONValue {
        var p = Parser(bytes: bytes)
        p.skipWhitespace()
        let v = try p.value(depth: 0)
        p.skipWhitespace()
        guard p.pos == p.bytes.count else { throw p.fail("contenido sobrante") }
        return v
    }

    /// Strict UTF-8 decoding that keeps every scalar: nil on malformed input (overlongs, surrogates, truncation),
    /// unlike `String(decoding:)`, which repairs it, and `String(bytes:encoding:)`, which drops a leading U+FEFF.
    static func strictUTF8(_ bytes: [UInt8]) -> String? {
        var v = UTF8Validator()
        for b in bytes where b >= 0x80 || v.pending {
            guard v.accept(b) else { return nil }
        }
        guard !v.pending else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    private struct Parser {
        let bytes: UnsafeBufferPointer<UInt8>
        var pos = 0

        init(bytes: UnsafeBufferPointer<UInt8>) { self.bytes = bytes }

        func fail(_ what: String) -> LibretaError {
            LibretaError(.invalid, "JSON no válido: \(what) (byte \(pos))")
        }

        mutating func skipWhitespace() {
            while pos < bytes.count {
                let b = bytes[pos]
                if b == 0x20 || b == 0x0A || b == 0x0D || b == 0x09 { pos += 1 } else { break }
            }
        }

        mutating func value(depth: Int) throws -> JSONValue {
            guard depth < JSONParser.maxDepth else { throw fail("anidamiento excesivo") }
            guard pos < bytes.count else { throw fail("fin inesperado") }
            switch bytes[pos] {
            case UInt8(ascii: "{"): return try object(depth: depth)
            case UInt8(ascii: "["): return try array(depth: depth)
            case UInt8(ascii: "\""): return .string(try string())
            case UInt8(ascii: "t"): try literal("true"); return .bool(true)
            case UInt8(ascii: "f"): try literal("false"); return .bool(false)
            case UInt8(ascii: "n"): try literal("null"); return .null
            default: return .number(try number())
            }
        }

        mutating func literal(_ word: String) throws {
            for b in word.utf8 {
                guard pos < bytes.count, bytes[pos] == b else { throw fail("literal no válido") }
                pos += 1
            }
        }

        mutating func object(depth: Int) throws -> JSONValue {
            pos += 1
            var out: [String: JSONValue] = [:]
            skipWhitespace()
            if pos < bytes.count, bytes[pos] == UInt8(ascii: "}") { pos += 1; return .object(out) }
            while true {
                skipWhitespace()
                guard pos < bytes.count, bytes[pos] == UInt8(ascii: "\"") else { throw fail("se esperaba una clave") }
                let key = try string()
                skipWhitespace()
                guard pos < bytes.count, bytes[pos] == UInt8(ascii: ":") else { throw fail("se esperaba ':'") }
                pos += 1
                skipWhitespace()
                let v = try value(depth: depth + 1)
                guard out[key] == nil else { throw fail("clave repetida \"\(key)\"") }
                out[key] = v
                skipWhitespace()
                guard pos < bytes.count else { throw fail("fin inesperado") }
                if bytes[pos] == UInt8(ascii: ",") { pos += 1; continue }
                if bytes[pos] == UInt8(ascii: "}") { pos += 1; return .object(out) }
                throw fail("se esperaba ',' o '}'")
            }
        }

        mutating func array(depth: Int) throws -> JSONValue {
            pos += 1
            var out: [JSONValue] = []
            skipWhitespace()
            if pos < bytes.count, bytes[pos] == UInt8(ascii: "]") { pos += 1; return .array(out) }
            while true {
                skipWhitespace()
                out.append(try value(depth: depth + 1))
                skipWhitespace()
                guard pos < bytes.count else { throw fail("fin inesperado") }
                if bytes[pos] == UInt8(ascii: ",") { pos += 1; continue }
                if bytes[pos] == UInt8(ascii: "]") { pos += 1; return .array(out) }
                throw fail("se esperaba ',' o ']'")
            }
        }

        mutating func hex4() throws -> UInt32 {
            guard pos + 4 <= bytes.count else { throw fail("escape \\u incompleto") }
            var v: UInt32 = 0
            for _ in 0..<4 {
                let b = bytes[pos]
                let d: UInt32
                switch b {
                case 0x30...0x39: d = UInt32(b - 0x30)
                case 0x41...0x46: d = UInt32(b - 0x41 + 10)
                case 0x61...0x66: d = UInt32(b - 0x61 + 10)
                default: throw fail("escape \\u no válido")
                }
                v = v * 16 + d
                pos += 1
            }
            return v
        }

        mutating func string() throws -> String {
            pos += 1
            var buf: [UInt8] = []
            while true {
                guard pos < bytes.count else { throw fail("texto sin cerrar") }
                let b = bytes[pos]
                if b == UInt8(ascii: "\"") { pos += 1; break }
                if b < 0x20 { throw fail("carácter de control en un texto") }
                if b != UInt8(ascii: "\\") { buf.append(b); pos += 1; continue }
                pos += 1
                guard pos < bytes.count else { throw fail("escape incompleto") }
                let e = bytes[pos]
                pos += 1
                switch e {
                case UInt8(ascii: "\""): buf.append(0x22)
                case UInt8(ascii: "\\"): buf.append(0x5C)
                case UInt8(ascii: "/"): buf.append(0x2F)
                case UInt8(ascii: "b"): buf.append(0x08)
                case UInt8(ascii: "f"): buf.append(0x0C)
                case UInt8(ascii: "n"): buf.append(0x0A)
                case UInt8(ascii: "r"): buf.append(0x0D)
                case UInt8(ascii: "t"): buf.append(0x09)
                case UInt8(ascii: "u"):
                    var scalar = try hex4()
                    if (0xD800...0xDBFF).contains(scalar) {
                        guard pos + 2 <= bytes.count, bytes[pos] == UInt8(ascii: "\\"), bytes[pos + 1] == UInt8(ascii: "u") else {
                            throw fail("sustituto UTF-16 suelto")
                        }
                        pos += 2
                        let low = try hex4()
                        guard (0xDC00...0xDFFF).contains(low) else { throw fail("sustituto UTF-16 suelto") }
                        scalar = 0x10000 + ((scalar - 0xD800) << 10) + (low - 0xDC00)
                    } else if (0xDC00...0xDFFF).contains(scalar) {
                        throw fail("sustituto UTF-16 suelto")
                    }
                    guard let u = Unicode.Scalar(scalar) else { throw fail("escape \\u no válido") }
                    buf.append(contentsOf: Array(String(Character(u)).utf8))
                default:
                    throw fail("escape no válido")
                }
            }
            guard let s = JSONParser.strictUTF8(buf) else { throw fail("UTF-8 no válido") }
            return s
        }

        mutating func number() throws -> Double {
            let start = pos
            if pos < bytes.count, bytes[pos] == UInt8(ascii: "-") { pos += 1 }
            guard pos < bytes.count else { throw fail("número no válido") }
            if bytes[pos] == UInt8(ascii: "0") {
                pos += 1
            } else if (0x31...0x39).contains(bytes[pos]) {
                while pos < bytes.count, (0x30...0x39).contains(bytes[pos]) { pos += 1 }
            } else {
                throw fail("valor no válido")
            }
            if pos < bytes.count, bytes[pos] == UInt8(ascii: ".") {
                pos += 1
                let digits = pos
                while pos < bytes.count, (0x30...0x39).contains(bytes[pos]) { pos += 1 }
                guard pos > digits else { throw fail("número no válido") }
            }
            if pos < bytes.count, bytes[pos] == UInt8(ascii: "e") || bytes[pos] == UInt8(ascii: "E") {
                pos += 1
                if pos < bytes.count, bytes[pos] == UInt8(ascii: "+") || bytes[pos] == UInt8(ascii: "-") { pos += 1 }
                let digits = pos
                while pos < bytes.count, (0x30...0x39).contains(bytes[pos]) { pos += 1 }
                guard pos > digits else { throw fail("número no válido") }
            }
            let text = String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<pos]), as: UTF8.self)
            guard let d = Double(text), d.isFinite else { throw fail("número fuera de rango") }
            return d == 0 ? 0 : d
        }
    }
}
