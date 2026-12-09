import Foundation

/// Canonical JSON writer: the byte-exact text used for every `*_json` column, the operation log and `.libreta`
/// files. Both cores implement exactly these rules (docs/CORE_API.md "Canonical JSON"; conformance `pure/json.json`):
///
/// - Compact: no whitespace anywhere.
/// - Object keys sorted by their UTF-16 code units (plain ordinal order for ASCII keys).
/// - Strings: UTF-8, only `"` `\` and U+0000–U+001F are escaped: `\"` `\\` `\b` `\f` `\n` `\r` `\t`, other control
///   characters as `\u00XX` (lowercase hex). `/` and non-ASCII characters are written as is.
/// - Numbers (always finite; NaN/±Inf are a programming error and written as `0`): `-0` is `0`; integral values with
///   |v| < 1e21 are written as integers (`12`, `-3`); other values use the digits of `CanonicalJSON.digits(v)` laid
///   out like ECMAScript `Number.prototype.toString` (plain decimal for 1e-7 ≤ |v| < 1e21, else `d.ddde±x`).
public enum CanonicalJSON {
    public static func data(_ value: JSONValue) -> Data {
        var out: [UInt8] = []
        out.reserveCapacity(256)
        write(value, into: &out)
        return Data(out)
    }

    public static func string(_ value: JSONValue) -> String {
        String(decoding: data(value), as: UTF8.self)
    }

    static func write(_ value: JSONValue, into out: inout [UInt8]) {
        switch value {
        case .null: out.append(contentsOf: "null".utf8)
        case .bool(let b): out.append(contentsOf: (b ? "true" : "false").utf8)
        case .number(let n): out.append(contentsOf: number(n).utf8)
        case .string(let s): writeString(s, into: &out)
        case .array(let a):
            out.append(UInt8(ascii: "["))
            for (i, v) in a.enumerated() {
                if i > 0 { out.append(UInt8(ascii: ",")) }
                write(v, into: &out)
            }
            out.append(UInt8(ascii: "]"))
        case .object(let o):
            out.append(UInt8(ascii: "{"))
            for (i, key) in sortedKeys(o).enumerated() {
                if i > 0 { out.append(UInt8(ascii: ",")) }
                writeString(key, into: &out)
                out.append(UInt8(ascii: ":"))
                write(o[key]!, into: &out)
            }
            out.append(UInt8(ascii: "}"))
        }
    }

    /// Keys in UTF-16 code unit order (what Kotlin's `String.compareTo` does).
    public static func sortedKeys(_ o: [String: JSONValue]) -> [String] {
        o.keys.sorted(by: utf16Precedes)
    }

    /// UTF-16 code unit order. UTF-8 byte order is the same except between U+E000–U+FFFF and supplementary
    /// characters (lead bytes 0xEE/0xEF vs 0xF0–0xF4), so bytes are compared and that one case falls back to UTF-16.
    static func utf16Precedes(_ a: String, _ b: String) -> Bool {
        var ca = a, cb = b
        return ca.withUTF8 { ua in
            cb.withUTF8 { ub in
                let n = min(ua.count, ub.count)
                var i = 0
                while i < n {
                    let x = ua[i], y = ub[i]
                    if x != y {
                        if x >= 0xEE && y >= 0xEE { return a.utf16.lexicographicallyPrecedes(b.utf16) }
                        return x < y
                    }
                    i += 1
                }
                return ua.count < ub.count
            }
        }
    }

    static func writeString(_ s: String, into out: inout [UInt8]) {
        out.append(0x22)
        for b in s.utf8 {
            switch b {
            case 0x22: out.append(contentsOf: [0x5C, 0x22])
            case 0x5C: out.append(contentsOf: [0x5C, 0x5C])
            case 0x08: out.append(contentsOf: [0x5C, UInt8(ascii: "b")])
            case 0x0C: out.append(contentsOf: [0x5C, UInt8(ascii: "f")])
            case 0x0A: out.append(contentsOf: [0x5C, UInt8(ascii: "n")])
            case 0x0D: out.append(contentsOf: [0x5C, UInt8(ascii: "r")])
            case 0x09: out.append(contentsOf: [0x5C, UInt8(ascii: "t")])
            case 0x00..<0x20:
                let hex = Array("0123456789abcdef".utf8)
                out.append(contentsOf: [0x5C, UInt8(ascii: "u"), 0x30, 0x30, hex[Int(b >> 4)], hex[Int(b & 0xF)]])
            default: out.append(b)
            }
        }
        out.append(0x22)
    }

    /// Decimal significand digits and exponent of `v` (> 0, finite), as ECMAScript's Number::toString defines them:
    /// the fewest digits k whose decimal parses back to `v`, and among those the one closest to `v`.
    /// Returns (digits without trailing zeros, n) with v ≈ 0.d1d2… × 10^n (ECMAScript's `n`).
    ///
    /// Swift's `description` is exactly that shortest-closest decimal (SwiftDtoa); it is only re-read here.
    /// (Kotlin: `Double.toString` on JDK 19+ gives the same digits.)
    public static func digits(_ v: Double) -> (digits: [UInt8], n: Int) {
        precondition(v > 0 && v.isFinite)
        let text = v.description // "123.45", "1e-07", "1.2345e+20", "5e-324"
        var mantissa = Substring(text)
        var exp = 0
        if let e = text.firstIndex(where: { $0 == "e" || $0 == "E" }) {
            mantissa = text[..<e]
            exp = Int(text[text.index(after: e)...].replacingOccurrences(of: "+", with: ""))!
        }
        var ds: [UInt8] = []
        var pointPosition: Int? = nil
        for c in mantissa.utf8 {
            if c == UInt8(ascii: ".") { pointPosition = ds.count } else { ds.append(c) }
        }
        var n = (pointPosition ?? ds.count) + exp
        while ds.count > 1, ds.first == UInt8(ascii: "0") { ds.removeFirst(); n -= 1 }
        while ds.count > 1, ds.last == UInt8(ascii: "0") { ds.removeLast() }
        return (ds, n)
    }

    /// The reference definition `digits` must agree with (tests only): the smallest precision p in 1...17 whose
    /// correctly rounded p-digit decimal parses back to `v`.
    static func digitsByPrecisionSearch(_ v: Double) -> (digits: [UInt8], n: Int) {
        for p in 1...17 {
            let text = String(format: "%.\(p - 1)e", v)
            guard Double(text) == v || p == 17 else { continue }
            let parts = text.split(separator: "e")
            var ds = Array(parts[0].replacingOccurrences(of: ".", with: "").utf8)
            while ds.count > 1, ds.last == UInt8(ascii: "0") { ds.removeLast() }
            return (ds, Int(parts[1])! + 1)
        }
        fatalError("unreachable")
    }

    /// Canonical text of a number (see the type documentation).
    public static func number(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        if value == 0 { return "0" }
        if value.rounded() == value, abs(value) < 1e21 {
            if abs(value) < 9.2e18 { return String(Int64(value)) }
        }
        // Fast path: when Swift writes the shortest digits without an exponent ("595.28", "-0.05"), that text is
        // already the ECMAScript layout (same digits, plain decimal). Exponent forms are re-laid out below.
        let plain = value.description
        if !plain.utf8.contains(UInt8(ascii: "e")) { return plain }
        return laidOut(value)
    }

    /// The ECMAScript layout of `digits(|value|)` (non-integral or huge values; tests check the fast path with it).
    static func laidOut(_ value: Double) -> String {
        let negative = value < 0
        let (ds, n) = digits(abs(value))
        let k = ds.count
        var s = ""
        let digitString = String(decoding: ds, as: UTF8.self)
        if k <= n && n <= 21 {
            s = digitString + String(repeating: "0", count: n - k)
        } else if 0 < n && n <= 21 {
            s = String(digitString.prefix(n)) + "." + String(digitString.dropFirst(n))
        } else if -6 < n && n <= 0 {
            s = "0." + String(repeating: "0", count: -n) + digitString
        } else {
            let e = n - 1
            let sign = e < 0 ? "-" : "+"
            if k == 1 {
                s = digitString + "e" + sign + String(abs(e))
            } else {
                s = String(digitString.prefix(1)) + "." + String(digitString.dropFirst(1)) + "e" + sign + String(abs(e))
            }
        }
        return negative ? "-" + s : s
    }
}
