import Foundation

/// Fractional indexing sort keys (base 62, digits `0-9A-Za-z`), the algorithm of David Greenspan's
/// "Implementing Fractional Indexing" as published in the `fractional-indexing` package (CC0). Keys compare with
/// plain byte order (SQLite `BINARY` collation, `String` `<` on ASCII), so reordering is one row update.
///
/// A key = integer part (a head letter giving its length: `a`–`z` → 2…27 characters, `A`–`Z` → 27…2, then that
/// many base-62 digits) + an optional fraction without trailing `0`. The first key is `a0`; after `a0` comes `a1`,
/// before it `Zz`. Pinned by conformance (`pure/sort_keys.json`).
public enum SortKey {
    public static let digits = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
    static let zero: Character = "0"
    /// The smallest integer part (`A` + 26 zeros): never a valid key by itself.
    static let smallestInteger = "A" + String(repeating: "0", count: 26)

    /// Key strictly between `a` and `b` (nil = open end). Throws `invalid` when `a >= b` or a key is malformed.
    public static func between(_ a: String?, _ b: String?) throws -> String {
        if let a { try validate(a) }
        if let b { try validate(b) }
        if let a, let b, !(a < b) { throw LibretaError(.invalid, "Claves de orden no ordenadas: \(a) >= \(b)") }
        guard let a else {
            guard let b else { return "a0" }
            let ib = try integerPart(b)
            let fb = String(b.dropFirst(ib.count))
            if ib == smallestInteger { return ib + (try midpoint("", fb)) }
            if ib < b { return ib }
            guard let res = decrementInteger(ib) else {
                throw LibretaError(.invalid, "No hay clave de orden menor que \(b)")
            }
            return res
        }
        guard let b else {
            let ia = try integerPart(a)
            let fa = String(a.dropFirst(ia.count))
            if let i = incrementInteger(ia) { return i }
            return ia + (try midpoint(fa, nil))
        }
        let ia = try integerPart(a)
        let fa = String(a.dropFirst(ia.count))
        let ib = try integerPart(b)
        let fb = String(b.dropFirst(ib.count))
        if ia == ib { return ia + (try midpoint(fa, fb)) }
        guard let i = incrementInteger(ia) else { throw LibretaError(.invalid, "No hay clave de orden mayor que \(a)") }
        if i < b { return i }
        return ia + (try midpoint(fa, nil))
    }

    /// `n` keys strictly between `a` and `b`, ascending (the package's `generateNKeysBetween`).
    public static func between(_ a: String?, _ b: String?, count n: Int) throws -> [String] {
        if n <= 0 { return [] }
        if n == 1 { return [try between(a, b)] }
        if b == nil {
            var c = try between(a, b)
            var result = [c]
            for _ in 0..<(n - 1) {
                c = try between(c, b)
                result.append(c)
            }
            return result
        }
        if a == nil {
            var c = try between(a, b)
            var result = [c]
            for _ in 0..<(n - 1) {
                c = try between(a, c)
                result.append(c)
            }
            return result.reversed()
        }
        let mid = n / 2
        let c = try between(a, b)
        return try between(a, c, count: mid) + [c] + between(c, b, count: n - mid - 1)
    }

    /// True when `key` is a well-formed sort key.
    public static func isValid(_ key: String) -> Bool { (try? validate(key)) != nil }

    static func validate(_ key: String) throws {
        guard !key.isEmpty, key.allSatisfy({ digits.contains($0) }) else {
            throw LibretaError(.invalid, "Clave de orden no válida: \(key)")
        }
        if key == smallestInteger { throw LibretaError(.invalid, "Clave de orden no válida: \(key)") }
        let i = try integerPart(key)
        let f = key.dropFirst(i.count)
        if f.last == zero { throw LibretaError(.invalid, "Clave de orden no válida: \(key)") }
    }

    static func integerLength(_ head: Character) throws -> Int {
        guard let a = head.asciiValue else { throw LibretaError(.invalid, "Clave de orden no válida") }
        if a >= UInt8(ascii: "a") && a <= UInt8(ascii: "z") { return Int(a - UInt8(ascii: "a")) + 2 }
        if a >= UInt8(ascii: "A") && a <= UInt8(ascii: "Z") { return Int(UInt8(ascii: "Z") - a) + 2 }
        throw LibretaError(.invalid, "Clave de orden no válida: cabecera \(head)")
    }

    static func integerPart(_ key: String) throws -> String {
        let len = try integerLength(key.first!)
        guard len <= key.count else { throw LibretaError(.invalid, "Clave de orden no válida: \(key)") }
        return String(key.prefix(len))
    }

    static func midpoint(_ a: String, _ b: String?) throws -> String {
        if let b, !(a < b) { throw LibretaError(.invalid, "Claves de orden no ordenadas") }
        if a.last == zero || b?.last == zero { throw LibretaError(.invalid, "Clave de orden con cero final") }
        let aa = Array(a)
        if let b {
            let bb = Array(b)
            var n = 0
            while n < bb.count, (n < aa.count ? aa[n] : zero) == bb[n] { n += 1 }
            if n > 0 {
                return String(bb[0..<n]) + (try midpoint(String(aa.dropFirst(min(n, aa.count))), String(bb.dropFirst(n))))
            }
        }
        let digitA = aa.isEmpty ? 0 : digits.firstIndex(of: aa[0])!
        let digitB = b.map { $0.isEmpty ? -1 : digits.firstIndex(of: Array($0)[0])! } ?? digits.count
        if digitB - digitA > 1 {
            return String(digits[(digitA + digitB + 1) / 2])
        }
        if let b, b.count > 1 { return String(b.prefix(1)) }
        return String(digits[digitA]) + (try midpoint(String(aa.dropFirst()), nil))
    }

    static func incrementInteger(_ x: String) -> String? {
        let head = x.first!
        var digs = Array(x.dropFirst())
        var carry = true
        var i = digs.count - 1
        while carry && i >= 0 {
            let d = digits.firstIndex(of: digs[i])! + 1
            if d == digits.count { digs[i] = zero } else { digs[i] = digits[d]; carry = false }
            i -= 1
        }
        if carry {
            if head == "Z" { return "a" + String(zero) }
            if head == "z" { return nil }
            let h = Character(UnicodeScalar(head.asciiValue! + 1))
            if h > "a" { digs.append(zero) } else { digs.removeLast() }
            return String(h) + String(digs)
        }
        return String(head) + String(digs)
    }

    static func decrementInteger(_ x: String) -> String? {
        let head = x.first!
        var digs = Array(x.dropFirst())
        var borrow = true
        var i = digs.count - 1
        while borrow && i >= 0 {
            let d = digits.firstIndex(of: digs[i])! - 1
            if d == -1 { digs[i] = digits.last! } else { digs[i] = digits[d]; borrow = false }
            i -= 1
        }
        if borrow {
            if head == "a" { return "Z" + String(digits.last!) }
            if head == "A" { return nil }
            let h = Character(UnicodeScalar(head.asciiValue! - 1))
            if h < "Z" { digs.append(digits.last!) } else { digs.removeLast() }
            return String(h) + String(digs)
        }
        return String(head) + String(digs)
    }
}
