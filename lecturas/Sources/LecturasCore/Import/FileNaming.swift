import Foundation
import LibretaCore

/// Names of the library's own copies (docs/SPEC.md «Import pipeline» step 6; pinned by `pure/naming.json`
/// `filename.build` and `scenarios/naming.json`).
public enum FileNaming {
    /// Longest name in UTF-8 bytes, room for « (99)» included.
    public static let maxBytes = 240

    /// «<autor> - <título> (<año>).<ext>»: no author → «<título> (<año>).<ext>»; no year → without « (<año>)».
    /// Author part (`AuthorList.split`): one author as written; two or three → their surnames joined «, »; four or
    /// more → the first surname + « et al.». Sanitized (`sanitize`) and cut to fit `maxBytes`.
    public static func name(author: String, title: String, year: Int?, ext: String) -> String {
        let authors = AuthorList.split(author)
        var authorPart = ""
        switch authors.count {
        case 0: authorPart = ""
        case 1: authorPart = authors[0]
        case 2, 3: authorPart = authors.map(AuthorList.surname).joined(separator: ", ")
        default: authorPart = AuthorList.surname(authors[0]) + " et al."
        }
        var stem = authorPart.isEmpty ? title : "\(authorPart) - \(title)"
        if let year { stem += " (\(year))" }
        var clean = sanitize(stem)
        if clean.isEmpty { clean = MetadataRules.untitled }
        let e = sanitize(ext).lowercased()
        return fit(clean, ext: e)
    }

    /// `:` → « -», `/` and `\` → «-», `* ? " < > |` and control characters removed, leading dots removed, whitespace
    /// collapsed, NFC.
    public static func sanitize(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for u in s.precomposedStringWithCanonicalMapping.unicodeScalars {
            switch u {
            case ":": out.append(contentsOf: " -".unicodeScalars)
            case "/", "\\": out.append("-")
            case "*", "?", "\"", "<", ">", "|": continue
            default:
                if u.value < 0x20 || (0x7F...0x9F).contains(u.value) { continue }
                out.append(u)
            }
        }
        var r = TextKey.collapse(String(out))
        while r.hasPrefix(".") { r = TextKey.collapse(String(r.dropFirst())) }
        return r
    }

    /// Cuts the stem at a cluster boundary (a scalar plus its combining marks) so «stem (99).ext» fits `maxBytes`,
    /// ending in «…» when cut.
    static func fit(_ stem: String, ext: String) -> String {
        let reserve = " (99)".utf8.count + 1 + ext.utf8.count
        if stem.utf8.count + reserve <= maxBytes { return stem + "." + ext }
        let budget = maxBytes - reserve - "…".utf8.count
        var clusters: [String] = []
        var current = String.UnicodeScalarView()
        for u in stem.unicodeScalars {
            if u.properties.generalCategory.isMark, !current.isEmpty { current.append(u); continue }
            if !current.isEmpty { clusters.append(String(current)) }
            current = String.UnicodeScalarView([u])
        }
        if !current.isEmpty { clusters.append(String(current)) }
        var out = ""
        for c in clusters {
            if out.utf8.count + c.utf8.count > budget { break }
            out += c
        }
        while out.hasSuffix(" ") { out.removeLast() }
        return out + "…." + ext
    }

    /// «name (n).ext».
    public static func numbered(_ name: String, _ n: Int) -> String {
        let ns = name as NSString
        let ext = ns.pathExtension
        let stem = ext.isEmpty ? name : ns.deletingPathExtension
        return ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)"
    }

    /// Renames a file with rename(2) on the given path bytes (names stay NFC; `URL` would decompose them), also when
    /// only the case or the Unicode normalization changes on an insensitive volume (through a temporary name).
    static func move(_ from: String, _ to: String) throws {
        guard Array(from.utf8) != Array(to.utf8) else { return }
        func sys(_ a: String, _ b: String) throws {
            if rename(a, b) != 0 {
                let name = (from as NSString).lastPathComponent
                throw LibretaError(.io, "No se puede renombrar «\(name)»: \(String(cString: strerror(errno)))")
            }
        }
        // `==` on Swift strings ignores normalization differences; lowercased() also ignores case.
        if from.lowercased() == to.lowercased() {
            let tmp = (from as NSString).deletingLastPathComponent + "/.renaming-\(IDGenerator.make())"
            try sys(from, tmp)
            try sys(tmp, to)
        } else {
            try sys(from, to)
        }
    }

    /// File names of a directory exactly as stored (readdir bytes; Foundation may normalize them).
    static func rawNames(inDirectory path: String) -> [[UInt8]] {
        guard let dir = opendir(path) else { return [] }
        defer { closedir(dir) }
        var out: [[UInt8]] = []
        while let e = readdir(dir) {
            var entry = e.pointee
            let bytes: [UInt8] = withUnsafeBytes(of: &entry.d_name) { raw in
                let n = Int(entry.d_namlen)
                return Array(raw.prefix(n))
            }
            if bytes == [0x2E] || bytes == [0x2E, 0x2E] { continue }
            out.append(bytes)
        }
        return out
    }
}

extension Unicode.GeneralCategory {
    var isMark: Bool { self == .nonspacingMark || self == .spacingMark || self == .enclosingMark }
}
