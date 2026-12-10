import Foundation

/// Title rules shared by folders and notebooks (pinned by conformance `pure/titles.json`).
public enum Titles {
    public static let untitledNotebook = "Sin título"
    public static let untitledFolder = "Carpeta sin título"
    public static let copySuffix = " (copia)"

    /// Trims, turns every run of whitespace/control characters (newlines, tabs…) into one space and cuts to
    /// `Limits.maxTitleLength` Unicode code points (trailing space of the cut removed). Empty → nil.
    public static func sanitize(_ raw: String) -> String? {
        var out = ""
        var pendingSpace = false
        for scalar in raw.unicodeScalars {
            if scalar.properties.isWhitespace || scalar.properties.generalCategory == .control {
                pendingSpace = !out.isEmpty
                continue
            }
            if pendingSpace { out.unicodeScalars.append(" "); pendingSpace = false }
            out.unicodeScalars.append(scalar)
        }
        guard !out.isEmpty else { return nil }
        if out.unicodeScalars.count > Limits.maxTitleLength {
            var cut = String.UnicodeScalarView()
            cut.append(contentsOf: out.unicodeScalars.prefix(Limits.maxTitleLength))
            out = String(cut).trimmingCharacters(in: .whitespaces)
        }
        return out
    }

    /// Title for a new entity: sanitized, or the fallback when empty.
    static func forCreation(_ raw: String?, fallback: String) -> String {
        raw.flatMap(sanitize) ?? fallback
    }

    /// Title for a rename: sanitized; empty is an error.
    static func forRename(_ raw: String) throws -> String {
        guard let t = sanitize(raw) else { throw LibretaError(.invalid, "El título no puede estar vacío") }
        return t
    }

    /// Comparison key of the "name" sort: canonical decomposition, combining marks removed, lowercased, final sigma
    /// (ς) folded into σ (Kotlin's lowercasing applies the final-sigma rule, Swift's does not); compared by UTF-16
    /// code units, ties broken by the exact title (UTF-16 code units, so «é» precomposed and decomposed differ the
    /// same way in both cores), creation time and id.
    public static func collationKey(_ title: String) -> String {
        var scalars = String.UnicodeScalarView()
        for s in title.decomposedStringWithCanonicalMapping.unicodeScalars where s.properties.generalCategory != .nonspacingMark {
            scalars.append(s)
        }
        var out = String.UnicodeScalarView()
        for s in String(scalars).lowercased().unicodeScalars { out.append(s == "\u{03C2}" ? "\u{03C3}" : s) }
        return String(out)
    }

    static func nameOrder(_ a: (title: String, createdAt: Int64, id: String), _ b: (title: String, createdAt: Int64, id: String)) -> Bool {
        // Code units, never `String ==` (canonical equivalence would make «é» and «e\u{301}» tie in Swift only).
        let ka = collationKey(a.title), kb = collationKey(b.title)
        if !ka.utf16.elementsEqual(kb.utf16) { return ka.utf16.lexicographicallyPrecedes(kb.utf16) }
        if !a.title.utf16.elementsEqual(b.title.utf16) { return a.title.utf16.lexicographicallyPrecedes(b.title.utf16) }
        if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
        return a.id.utf8.lexicographicallyPrecedes(b.id.utf8)
    }
}
