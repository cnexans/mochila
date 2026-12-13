import Foundation

/// Text folding and cleaning rules shared by tags, categories, file names, book references and cover colors
/// (docs/SPEC.md «Data model» Tags, D6). Every rule works on Unicode scalars with explicit tables so the Kotlin core
/// gives the same results.
public enum TextKey {
    /// `TextKey.lower(s)` (D6): Unicode default full lowercase mapping, locale-independent, then final sigma ς (U+03C2)
    /// → σ (U+03C3). Swift applies the final-sigma context rule and Kotlin does not; folding ς makes both equal.
    public static func lower(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for u in s.lowercased().unicodeScalars { out.append(u == "\u{03C2}" ? "\u{03C3}" : u) }
        return String(out)
    }

    /// White_Space scalars (U+0009–000D, 0020, 0085, 00A0, 1680, 2000–200A, 2028, 2029, 202F, 205F, 3000) and C0/C1
    /// controls (U+0000–001F, 007F–009F): what «collapsed to one space» means everywhere in Lecturas.
    public static func isSpaceOrControl(_ u: Unicode.Scalar) -> Bool {
        let v = u.value
        switch v {
        case 0x00...0x20, 0x7F...0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000: return true
        default: return false
        }
    }

    /// NFC, every run of `isSpaceOrControl` scalars → one space, trimmed.
    public static func collapse(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        var pending = false
        for u in s.precomposedStringWithCanonicalMapping.unicodeScalars {
            if isSpaceOrControl(u) { pending = !out.isEmpty; continue }
            if pending { out.append(" "); pending = false }
            out.append(u)
        }
        return String(out)
    }

    /// The comparison key of tags, categories and book references («Juegos de Rol» = «juegos de rol»; «Año» ≠ «Ano»):
    /// NFD → combining marks (general category Mn) removed, except U+0303 when the last base scalar is `n` or `N`
    /// (ñ is a letter) → NFC → `lower`.
    public static func key(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        var base: Unicode.Scalar?
        for u in s.decomposedStringWithCanonicalMapping.unicodeScalars {
            if u.properties.generalCategory == .nonspacingMark {
                if u.value == 0x0303, base == "n" || base == "N" { out.append(u) }
                continue
            }
            base = u
            out.append(u)
        }
        return lower(String(out).precomposedStringWithCanonicalMapping)
    }

    /// Key of the automatic cover color (D6): NFKD → Mn removed → `lower` → whitespace runs → one space → trimmed;
    /// «sin titulo» when empty.
    public static func coverTitleKey(_ title: String) -> String {
        var stripped = String.UnicodeScalarView()
        for u in title.decomposedStringWithCompatibilityMapping.unicodeScalars where u.properties.generalCategory != .nonspacingMark {
            stripped.append(u)
        }
        var out = String.UnicodeScalarView()
        var pending = false
        for u in lower(String(stripped)).unicodeScalars {
            if isSpaceOrControl(u) { pending = !out.isEmpty; continue }
            if pending { out.append(" "); pending = false }
            out.append(u)
        }
        return out.isEmpty ? "sin titulo" : String(out)
    }

    /// Key of a stored file name (D4 `files.name_key`): `lower(NFC(name))`, so names that differ only in case or
    /// normalization collide, as on APFS.
    public static func fileNameKey(_ name: String) -> String {
        lower(name.precomposedStringWithCanonicalMapping)
    }

    /// True when `s` (in scalars) is longer than `limit`.
    static func scalarCount(_ s: String) -> Int { s.unicodeScalars.count }

    /// The first `n` scalars of `s`.
    static func prefix(_ s: String, scalars n: Int) -> String {
        var out = String.UnicodeScalarView()
        out.append(contentsOf: s.unicodeScalars.prefix(n))
        return String(out)
    }

    /// Ordering by UTF-16 code units (both cores sort strings this way, never by `String <`).
    static func precedes(_ a: String, _ b: String) -> Bool {
        a.utf16.lexicographicallyPrecedes(b.utf16)
    }
}
