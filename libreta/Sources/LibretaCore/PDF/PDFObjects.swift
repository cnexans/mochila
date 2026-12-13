import Foundation

// PDF objects as read from a file's bytes and written back (docs/SPEC.md «Core additions for Lecturas», A10): the
// shared model of `PDFObjectIndex` (reader) and `PDFObjectWriter` (serializer). CoreGraphics exposes neither object
// numbers nor raw bytes, so this is a small, bounded reader of its own; it never decodes content streams.

/// A PDF object. Reals keep their source text so a re-written dictionary keeps every number exactly; names are
/// stored decoded (`#xx` resolved), one `Character` per byte (ISO-8859-1), without the slash.
public indirect enum PDFObject: Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    /// A real number: its source token (`595.276`, `.5`, `-0.0`).
    case real(String)
    /// A string's bytes; `hex` when it was written `<…>` (kept when serializing).
    case string(Data, hex: Bool)
    case name(String)
    case array([PDFObject])
    case dict(PDFDictionary)
    /// An indirect reference `n g R`.
    case ref(Int, Int)

    public var intValue: Int? {
        if case .int(let v) = self, let i = Int(exactly: v) { return i }
        return nil
    }

    public var doubleValue: Double? {
        switch self {
        case .int(let v): return Double(v)
        case .real(let s): return Double(s.hasPrefix(".") ? "0" + s : (s.hasPrefix("-.") ? "-0" + s.dropFirst() : s))
        default: return nil
        }
    }

    public var nameValue: String? { if case .name(let n) = self { return n }; return nil }
    public var arrayValue: [PDFObject]? { if case .array(let a) = self { return a }; return nil }
    public var dictValue: PDFDictionary? { if case .dict(let d) = self { return d }; return nil }
    public var refValue: (number: Int, generation: Int)? { if case .ref(let n, let g) = self { return (n, g) }; return nil }
    public var stringBytes: Data? { if case .string(let d, _) = self { return d }; return nil }

    /// A real written with LibretaCore's 0.01 formatter (`PDFObjectWriter.number`).
    public static func number(_ v: Double) -> PDFObject {
        let r = DisplayListJSON.round2(v)
        if r == r.rounded(), abs(r) < 1e15 { return .int(Int64(r)) }
        return .real(PDFObjectWriter.number(r))
    }
}

/// A dictionary with its keys in source order (re-written in that order).
public struct PDFDictionary: Hashable, Sendable {
    public struct Entry: Hashable, Sendable {
        public var key: String
        public var value: PDFObject
        public init(_ key: String, _ value: PDFObject) { self.key = key; self.value = value }
    }

    public var entries: [Entry]

    public init(_ entries: [Entry] = []) { self.entries = entries }

    public init(_ pairs: KeyValuePairs<String, PDFObject>) { entries = pairs.map { Entry($0.key, $0.value) } }

    /// The first entry with `key` (a later duplicate is ignored when reading; setting replaces the first and drops
    /// the duplicates; setting nil removes them all).
    public subscript(key: String) -> PDFObject? {
        get { entries.first(where: { $0.key == key })?.value }
        set {
            guard let newValue else { entries.removeAll { $0.key == key }; return }
            guard let i = entries.firstIndex(where: { $0.key == key }) else { entries.append(Entry(key, newValue)); return }
            entries[i].value = newValue
            var j = entries.count - 1
            while j > i { if entries[j].key == key { entries.remove(at: j) }; j -= 1 }
        }
    }

    public var keys: [String] { entries.map(\.key) }
}

/// Serializer shared by both cores (A10): the same object gives the same bytes everywhere.
///
/// - `null`, `true`, `false`; integers in decimal; reals as their stored text.
/// - Names: `/` + bytes, those outside `!`…`~` and the delimiters `( ) < > [ ] { } / % #` written `#XX` (uppercase).
/// - Strings: hex strings `<…>` (uppercase digits) when read as hex or holding a byte outside 0x20…0x7E; otherwise
///   literal `(…)` with `\`, `(` and `)` escaped.
/// - Arrays `[a b c]`, dictionaries `<</K v /K2 v2>>` (one space between tokens, none inside the brackets), keys in
///   stored order; references `n g R`.
public enum PDFObjectWriter {
    /// A number rounded to 0.01 (half away from zero), as the shortest decimal without exponent: `12`, `-3.5`,
    /// `0.01` (`-0` → `0`; non-finite → `0`; magnitudes of 10^15 and more are clamped to ±999999999999999).
    public static func number(_ v: Double) -> String {
        var r = DisplayListJSON.round2(v)
        if abs(r) >= maxMagnitude { r = r < 0 ? -(maxMagnitude - 1) : maxMagnitude - 1 }
        if r == 0 { return "0" }
        if r == r.rounded(), abs(r) < 1e15 { return String(Int64(r)) }
        let negative = r < 0
        let cents = Int64((abs(r) * 100).rounded())
        var s = String(cents / 100) + "." + String(format: "%02d", Int(cents % 100))
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return negative ? "-" + s : s
    }

    static let maxMagnitude = 1e15

    public static func serialize(_ o: PDFObject) -> Data {
        var out = Data()
        write(o, into: &out)
        return out
    }

    public static func string(_ o: PDFObject) -> String { String(decoding: serialize(o), as: UTF8.self) }

    static let delimiters: Set<UInt8> = Set("()<>[]{}/%#".utf8)

    public static func write(_ o: PDFObject, into out: inout Data) {
        switch o {
        case .null: out.append(contentsOf: Array("null".utf8))
        case .bool(let b): out.append(contentsOf: Array((b ? "true" : "false").utf8))
        case .int(let v): out.append(contentsOf: Array(String(v).utf8))
        case .real(let s): out.append(contentsOf: Array(s.utf8))
        case .name(let n): writeName(n, into: &out)
        case .string(let bytes, let hex):
            if hex || bytes.contains(where: { $0 < 0x20 || $0 > 0x7E }) {
                out.append(UInt8(ascii: "<"))
                let digits = Array("0123456789ABCDEF".utf8)
                for b in bytes { out.append(digits[Int(b >> 4)]); out.append(digits[Int(b & 15)]) }
                out.append(UInt8(ascii: ">"))
            } else {
                out.append(UInt8(ascii: "("))
                for b in bytes {
                    if b == UInt8(ascii: "\\") || b == UInt8(ascii: "(") || b == UInt8(ascii: ")") { out.append(UInt8(ascii: "\\")) }
                    out.append(b)
                }
                out.append(UInt8(ascii: ")"))
            }
        case .array(let a):
            out.append(UInt8(ascii: "["))
            for (i, v) in a.enumerated() {
                if i > 0 { out.append(0x20) }
                write(v, into: &out)
            }
            out.append(UInt8(ascii: "]"))
        case .dict(let d):
            out.append(contentsOf: Array("<<".utf8))
            for (i, e) in d.entries.enumerated() {
                if i > 0 { out.append(0x20) }
                writeName(e.key, into: &out)
                out.append(0x20)
                write(e.value, into: &out)
            }
            out.append(contentsOf: Array(">>".utf8))
        case .ref(let n, let g): out.append(contentsOf: Array("\(n) \(g) R".utf8))
        }
    }

    static func writeName(_ n: String, into out: inout Data) {
        out.append(UInt8(ascii: "/"))
        let digits = Array("0123456789ABCDEF".utf8)
        for ch in n.unicodeScalars {
            let b = UInt8(truncatingIfNeeded: ch.value)
            if b < 0x21 || b > 0x7E || delimiters.contains(b) {
                out.append(UInt8(ascii: "#")); out.append(digits[Int(b >> 4)]); out.append(digits[Int(b & 15)])
            } else {
                out.append(b)
            }
        }
    }

    /// `n g obj\n<object>\nendobj\n`, or with a stream: the dictionary (its `/Length` set to the data's size),
    /// `\nstream\n`, the bytes, `\nendstream\nendobj\n`.
    public static func indirectObject(number: Int, generation: Int, _ object: PDFObject, stream: Data? = nil) -> Data {
        var out = Data("\(number) \(generation) obj\n".utf8)
        if let stream, case .dict(var d) = object {
            d["Length"] = .int(Int64(stream.count))
            write(.dict(d), into: &out)
            out.append(contentsOf: Array("\nstream\n".utf8))
            out.append(stream)
            out.append(contentsOf: Array("\nendstream".utf8))
        } else {
            write(object, into: &out)
        }
        out.append(contentsOf: Array("\nendobj\n".utf8))
        return out
    }
}
