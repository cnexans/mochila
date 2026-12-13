import Foundation
import LibretaCore

/// Normalization and validation of book metadata (docs/SPEC.md «Import pipeline» step 3 Normalization; the ficha's
/// validation).
public enum MetadataRules {
    public static let maxTitle = 300
    public static let maxAuthor = 300
    public static let maxPublisher = 200
    public static let untitled = "Sin título"
    public static let yearRange = 1000...2999

    /// Control characters removed, whitespace collapsed, trimmed (`TextKey.collapse`), cut to `max` scalars (trailing
    /// space of the cut removed).
    public static func clean(_ raw: String, max: Int) -> String {
        let s = TextKey.collapse(raw)
        guard s.unicodeScalars.count > max else { return s }
        return TextKey.collapse(TextKey.prefix(s, scalars: max))
    }

    /// An author field cleaned like `clean`, without leading or trailing separators («Newman, Sam;» → «Newman, Sam»,
    /// «/ Wizards of the Coast» → «Wizards of the Coast»; Implementation decisions «Author separators»).
    public static func cleanAuthor(_ raw: String) -> String {
        let separators: Set<Unicode.Scalar> = [";", ",", "/", " "]
        var scalars = Array(TextKey.collapse(raw).unicodeScalars)
        while let f = scalars.first, separators.contains(f) { scalars.removeFirst() }
        while let l = scalars.last, separators.contains(l) { scalars.removeLast() }
        return clean(String(String.UnicodeScalarView(scalars)), max: maxAuthor)
    }

    /// Top-level domains that make a dotted word a web address (`isWebAddress`).
    static let webDomains: Set<String> = ["com", "net", "org", "info", "biz", "edu", "gov", "es", "ar", "mx", "co", "cl", "pe",
                                          "uy", "ve", "ec", "bo", "py", "cu", "ru", "io", "me", "tk", "to", "cc", "ws", "us",
                                          "uk", "de", "fr", "it", "br", "pt", "eu", "tv"]

    /// A word that is a web address (Implementation decisions «Web addresses and junk names», round 4): «www.…»,
    /// «http(s)://…», or two or more dot-separated labels of ASCII letters, digits and hyphens ending in a known
    /// top-level domain («FreeLibros.com», «libros.org.ar»). Surrounding brackets and trailing «.,;:» are ignored.
    public static func isWebAddress(_ word: String) -> Bool {
        var u = Array(TextKey.collapse(word).unicodeScalars.map { s -> Unicode.Scalar in
            ("A"..."Z").contains(s) ? Unicode.Scalar(s.value + 32)! : s
        })
        while let f = u.first, "([«".unicodeScalars.contains(f) { u.removeFirst() }
        while let l = u.last, ")]».,;:".unicodeScalars.contains(l) { u.removeLast() }
        let w = String(String.UnicodeScalarView(u))
        guard !w.isEmpty, !w.contains(" ") else { return false }
        if w.hasPrefix("http://") || w.hasPrefix("https://") { return true }
        if w.hasPrefix("www."), w.unicodeScalars.count > 4 { return true }
        let labels = w.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ l in
            !l.isEmpty && l.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
        }) else { return false }
        return webDomains.contains(String(labels[labels.count - 1]))
    }

    /// A title, author or publisher without the web site a download page stamped on it (round 4: «Análisis vectorial
    /// - www.FreeLibros.com», «Schaum - www.FreeLibros.com»): while the text after its last « - », « – », « — » or
    /// « | » is one web address, that part goes; a bracketed web address at the end too («Título (www.x.com)»); a
    /// text that is only a web address becomes «». Whitespace collapsed.
    public static func stripSite(_ raw: String) -> String {
        var s = TextKey.collapse(raw)
        if isWebAddress(s) { return "" }
        while true {
            var cut: Range<String.Index>?
            for sep in [" - ", " – ", " — ", " | "] {
                if let r = s.range(of: sep, options: .backwards), cut.map({ r.lowerBound > $0.lowerBound }) ?? true { cut = r }
            }
            if let r = cut, isWebAddress(String(s[r.upperBound...])) {
                s = TextKey.collapse(String(s[..<r.lowerBound])); continue
            }
            if let last = s.unicodeScalars.last, last == ")" || last == "]",
               let open = s.range(of: last == ")" ? " (" : " [", options: .backwards),
               isWebAddress(String(s[s.index(after: open.lowerBound)...])) {
                s = TextKey.collapse(String(s[..<open.lowerBound])); continue
            }
            return s
        }
    }

    /// A year 1000–2999 or nil.
    public static func year(_ y: Int?) -> Int? {
        guard let y, yearRange.contains(y) else { return nil }
        return y
    }

    /// The first four consecutive digits forming a year 1000–2999 in `text` (OPF `dc:date`, XMP dates), else nil.
    public static func year(in text: String) -> Int? {
        let scalars = Array(text.unicodeScalars)
        var i = 0
        while i + 4 <= scalars.count {
            let w = scalars[i..<i + 4]
            if w.allSatisfy({ ("0"..."9").contains($0) }),
               i == 0 || !("0"..."9").contains(scalars[i - 1]),
               i + 4 == scalars.count || !("0"..."9").contains(scalars[i + 4]),
               let y = Int(String(String.UnicodeScalarView(w))), yearRange.contains(y) {
                return y
            }
            i += 1
        }
        return nil
    }

    /// A language code lowercased (BCP 47: «es», «es-ar»), primary subtag of 2–3 letters, other subtags 1–8
    /// letters or digits; anything else → «».
    public static func language(_ raw: String) -> String {
        let s = TextKey.collapse(raw).replacingOccurrences(of: "_", with: "-").lowercased()
        return isLanguage(s) ? s : ""
    }

    static func isLanguage(_ s: String) -> Bool {
        let parts = s.split(separator: "-", omittingEmptySubsequences: false)
        guard let first = parts.first, (2...3).contains(first.count), first.allSatisfy({ $0.isASCII && $0.isLetter }) else { return false }
        return parts.dropFirst().allSatisfy { (1...8).contains($0.count) && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } }
    }

    // MARK: Ficha / `lecturas edit` validation

    static func editTitle(_ raw: String) throws -> String {
        let t = TextKey.collapse(raw)
        guard !t.isEmpty else { throw LibretaError(.invalid, "El título no puede estar vacío") }
        guard t.unicodeScalars.count <= maxTitle else { throw LibretaError(.invalid, "El título no puede tener más de \(maxTitle) caracteres") }
        return t
    }

    static func editText(_ raw: String, max: Int, field: String) throws -> String {
        let t = TextKey.collapse(raw)
        guard t.unicodeScalars.count <= max else { throw LibretaError(.invalid, "\(field) no puede tener más de \(max) caracteres") }
        return t
    }

    static func editYear(_ y: Int?) throws -> Int? {
        guard let y else { return nil }
        guard yearRange.contains(y) else { throw LibretaError(.invalid, "El año tiene que estar entre 1000 y 2999") }
        return y
    }

    static func editLanguage(_ raw: String) throws -> String {
        let t = TextKey.collapse(raw)
        if t.isEmpty { return "" }
        let l = language(t)
        guard !l.isEmpty else { throw LibretaError(.invalid, "El idioma tiene que ser un código como «es» o «es-AR»") }
        return l
    }
}

/// ISBN rules (docs/SPEC.md «Import pipeline» step 3, D8; pinned by `pure/metadata.json` `isbn.*`).
public enum ISBN {
    public static let badCharacters = "El ISBN solo puede tener números, guiones y X"
    public static let badChecksum = "El ISBN no parece válido"

    /// Spaces and hyphens removed, `x` → `X`. nil when anything else is left (letters, other punctuation) or an X is
    /// not the last character.
    public static func normalize(_ raw: String) -> String? {
        var out = ""
        for u in raw.unicodeScalars {
            switch u {
            case "0"..."9": out.unicodeScalars.append(u)
            case "x", "X": out.append("X")
            case " ", "-", "\u{2010}", "\u{2011}", "\u{2012}", "\u{2013}", "\u{00A0}": continue
            default: return nil
            }
        }
        if let x = out.firstIndex(of: "X"), x != out.index(before: out.endIndex) { return nil }
        return out
    }

    /// Valid ISBN-10 (checksum, X only last) or ISBN-13 (checksum).
    public static func isValid(_ digits: String) -> Bool {
        let c = Array(digits.unicodeScalars)
        if c.count == 10 {
            var sum = 0
            for (i, u) in c.enumerated() {
                let v: Int
                if u == "X" { guard i == 9 else { return false }; v = 10 } else { guard let d = Int(String(u)) else { return false }; v = d }
                sum += v * (10 - i)
            }
            return sum % 11 == 0
        }
        if c.count == 13 {
            var sum = 0
            for (i, u) in c.enumerated() {
                guard let d = Int(String(u)) else { return false }
                sum += d * (i % 2 == 0 ? 1 : 3)
            }
            return sum % 10 == 0
        }
        return false
    }

    /// Import form: the normalized ISBN when it is valid, else «».
    public static func forImport(_ raw: String?) -> String {
        guard let raw, let n = normalize(raw), isValid(n) else { return "" }
        return n
    }

    /// Edit form (D8): «» clears; bad characters → `invalid`; a wrong checksum saves with the warning.
    public static func forEdit(_ raw: String) throws -> (isbn: String, warning: String?) {
        let t = TextKey.collapse(raw)
        if t.isEmpty { return ("", nil) }
        guard let n = normalize(t), !n.isEmpty else { throw LibretaError(.invalid, badCharacters) }
        return (n, isValid(n) ? nil : badChecksum)
    }

    /// The other form of a valid ISBN (13 → 10 for 978 numbers, 10 → 13), for the metadata index (so typing either
    /// form finds the book); [] when there is none.
    public static func twins(_ isbn: String) -> [String] {
        guard isValid(isbn) else { return [] }
        let c = Array(isbn)
        if c.count == 10 {
            let body = "978" + String(c[0..<9])
            return [body + String(check13(body))]
        }
        if isbn.hasPrefix("978") {
            let body = String(c[3..<12])
            return [body + check10(body)]
        }
        return []
    }

    static func check13(_ twelve: String) -> Int {
        var sum = 0
        for (i, ch) in twelve.enumerated() { sum += (Int(String(ch)) ?? 0) * (i % 2 == 0 ? 1 : 3) }
        return (10 - sum % 10) % 10
    }

    static func check10(_ nine: String) -> String {
        var sum = 0
        for (i, ch) in nine.enumerated() { sum += (Int(String(ch)) ?? 0) * (10 - i) }
        let r = (11 - sum % 11) % 11
        return r == 10 ? "X" : String(r)
    }

    /// The first valid ISBN-13 (prefix 978/979, checksum) or ISBN-10 (checksum) following the word «ISBN» in `text`
    /// (case-insensitive; an «-10»/«-13» suffix, «:», spaces and dots after the word are skipped; the number may have
    /// single hyphens or spaces between digits). Normalized, or nil.
    public static func find(in text: String) -> String? {
        let s = Array(text.unicodeScalars)
        var i = 0
        while i + 4 <= s.count {
            let word = String(String.UnicodeScalarView(s[i..<i + 4])).uppercased()
            let boundary = i == 0 || !s[i - 1].properties.isAlphabetic
            guard word == "ISBN", boundary else { i += 1; continue }
            var j = i + 4
            // «ISBN-13», «ISBN 10», «ISBN-10:».
            var k = j
            if k < s.count, s[k] == "-" || s[k] == " " { k += 1 }
            if k + 1 < s.count, s[k] == "1", s[k + 1] == "0" || s[k + 1] == "3", k + 2 >= s.count || !("0"..."9").contains(s[k + 2]) {
                j = k + 2
            }
            while j < s.count, [":", " ", ".", "\u{00A0}", "\t", "\n", "#"].contains(s[j]) { j += 1 }
            var digits = ""
            var p = j
            var lastWasSep = false
            while p < s.count, digits.count < 13 {
                let u = s[p]
                if ("0"..."9").contains(u) { digits.unicodeScalars.append(u); lastWasSep = false }
                else if (u == "X" || u == "x") && digits.count == 9 { digits.append("X"); p += 1; break }
                else if (u == "-" || u == " " || u == "\u{2010}" || u == "\u{2013}") && !lastWasSep && !digits.isEmpty { lastWasSep = true }
                else { break }
                p += 1
            }
            if digits.count >= 13 {
                let d13 = String(digits.prefix(13))
                if (d13.hasPrefix("978") || d13.hasPrefix("979")) && isValid(d13) { return d13 }
            }
            if digits.count >= 10 {
                let d10 = String(digits.prefix(10))
                if isValid(d10) { return d10 }
            }
            i += 4
        }
        return nil
    }
}

/// Splitting an author field into people (docs/SPEC.md «Import pipeline» step 6; pinned by `pure/naming.json`
/// `author.split`).
public enum AuthorList {
    static let suffixes: Set<String> = ["jr", "jr.", "sr", "sr.", "ii", "iii", "iv", "phd", "ph.d.", "md", "m.d.", "hijo"]

    /// The people of an embedded author field (EPUB `dc:creator`, PDF Info `/Author`, XMP `dc:creator`; Implementation
    /// decisions «EPUB authors», extended to PDFs in round 4; `epub.authorNames`, `metadata.authorNames`): split on «;»
    /// outside brackets, each without a web-site suffix (`MetadataRules.stripSite`) and cleaned
    /// (`MetadataRules.cleanAuthor`), a sort form «Apellido, Nombre» turned into «Nombre Apellido» (`displayForm`).
    public static func names(_ raw: String) -> [String] {
        outside(TextKey.collapse(raw), separatedBy: ";").map { MetadataRules.cleanAuthor(MetadataRules.stripSite($0)) }
            .filter { !$0.isEmpty }.map(displayForm)
    }

    /// «Apellido, Nombre» → «Nombre Apellido» when there is exactly one comma, each side has 1–3 words with one of
    /// them a single word, the part after the comma is not a suffix (Jr., Sr., II, III, IV, PhD, MD, hijo) and there
    /// are no brackets; a full stop ending the first name goes unless it ends an initial («Gowers, Timothy.» →
    /// «Timothy Gowers», «Redheffer, Raymond M.» → «Raymond M. Redheffer»). Anything else unchanged.
    static func displayForm(_ name: String) -> String {
        let parts = name.components(separatedBy: ",")
        guard parts.count == 2 else { return name }
        let last = TextKey.collapse(parts[0])
        var first = TextKey.collapse(parts[1])
        let lw = last.split(separator: " ").count, fw = first.split(separator: " ").count
        guard lw >= 1, fw >= 1, lw <= 3, fw <= 3, lw == 1 || fw == 1, !suffixes.contains(TextKey.lower(first)),
              !name.contains("("), !name.contains("[") else { return name }
        if first.hasSuffix("."), let lastWord = first.split(separator: " ").last,
           lastWord.unicodeScalars.filter({ $0.properties.isAlphabetic }).count >= 2,
           !suffixes.contains(TextKey.lower(String(lastWord))) {
            first.removeLast()
        }
        return first + " " + last
    }

    /// Splits on `;`, « & », « y », « and »; on «, » only when every part has at least two words («Churchill, Ruel V.»
    /// stays one author). Parts are trimmed; empty ones dropped.
    public static func split(_ raw: String) -> [String] {
        let text = TextKey.collapse(raw)
        guard !text.isEmpty else { return [] }
        var parts = [text]
        for sep in [";", " & ", " y ", " and "] {
            parts = parts.flatMap { outside($0, separatedBy: sep) }
        }
        parts = parts.map { TextKey.collapse($0) }.filter { !$0.isEmpty }
        var out: [String] = []
        for p in parts {
            let commaParts = outside(p, separatedBy: ", ").map { TextKey.collapse($0) }.filter { !$0.isEmpty }
            if commaParts.count > 1 && commaParts.allSatisfy({ $0.split(separator: " ").count >= 2 }) {
                out.append(contentsOf: commaParts)
            } else {
                out.append(p)
            }
        }
        return out
    }

    /// `s` split at `separator` only outside brackets («(…)», «[…]»), so a bracketed group («Wizards of the Coast
    /// (Richard Baker, Ed Greenwood)») stays whole (Implementation decisions «Author separators»). An unbalanced
    /// closing bracket is ignored.
    static func outside(_ s: String, separatedBy separator: String) -> [String] {
        let sep = Array(separator.unicodeScalars)
        let u = Array(s.unicodeScalars)
        var out: [String] = []
        var depth = 0, start = 0, i = 0
        while i < u.count {
            let c = u[i]
            if c == "(" || c == "[" { depth += 1 } else if (c == ")" || c == "]") && depth > 0 { depth -= 1 }
            if depth == 0, i + sep.count <= u.count, Array(u[i..<i + sep.count]) == sep {
                out.append(String(String.UnicodeScalarView(u[start..<i])))
                i += sep.count; start = i
                continue
            }
            i += 1
        }
        out.append(String(String.UnicodeScalarView(u[start..<u.count])))
        return out
    }

    /// Lowercase particles that belong to the surname after them («van Beethoven», «de la Cruz»).
    static let particles: Set<String> = ["de", "del", "la", "las", "los", "van", "von", "der", "den", "da", "das", "do", "dos",
                                         "di", "du", "le", "ter", "ten", "zu", "af", "bin", "ibn", "al"]
    /// Words that make a name corporate («Wizards RPG Team», «Editorial Planeta»): kept whole.
    static let corporateWords: Set<String> = ["team", "staff", "inc", "llc", "ltd", "press", "publishing", "publications", "games",
                                              "studio", "studios", "group", "corporation", "corp", "company", "editorial", "ediciones",
                                              "editores", "universidad", "university", "instituto", "institute", "society", "sociedad",
                                              "association", "asociación", "foundation", "fundación", "collective", "colectivo",
                                              "media", "books", "comics", "entertainment", "software", "labs"]

    /// English connectors that only corporate names carry between words («Wizards of the Coast», «Friends of the
    /// Earth», «Center for …»; Implementation decisions «Compact cover authors»).
    static let corporateConnectors: Set<String> = ["of", "the", "for"]

    /// A name kept whole by the surname rule: it has a corporate word («Press», «Team», «Universidad»…) or, with
    /// three or more words, an English connector after its first word («Wizards of the Coast»).
    public static func isCorporate(_ name: String) -> Bool {
        let keys = name.split(separator: " ").map { TextKey.lower(String($0)).trimmingCharacters(in: .punctuationCharacters) }
        guard keys.count > 1 else { return false }
        if keys.contains(where: corporateWords.contains) { return true }
        return keys.count >= 3 && keys.dropFirst().contains(where: corporateConnectors.contains)
    }

    /// The surname rule of file names and covers (docs/SPEC.md, amended in Implementation decisions «Surnames»): the
    /// last word with the particles before it («Ludwig van Beethoven» → «van Beethoven»); for exactly three words
    /// none of them an initial (one letter, or ending in «.»), the last two (Spanish double surname: «Gabriel García
    /// Márquez» → «García Márquez»); a corporate name («Wizards RPG Team») whole. «Ruel V. Churchill» → «Churchill».
    public static func surname(_ name: String) -> String {
        guard !isCorporate(name) else { return name.split(separator: " ").joined(separator: " ") }
        // A bracketed group is never the surname («R.J. Buehler (notes)» → «Buehler», «Ana Paz (ed.)» → «Paz»; round 4).
        let plain = withoutBrackets(name)
        let words = (plain.isEmpty ? name : plain).split(separator: " ").map(String.init)
        guard words.count > 1 else { return words.first ?? name }
        let keys = words.map { TextKey.lower($0).trimmingCharacters(in: .punctuationCharacters) }
        var k = words.count - 1
        while k > 1, particles.contains(keys[k - 1]) { k -= 1 }
        if k == words.count - 1, words.count == 3 {
            func isInitial(_ w: String) -> Bool { w.hasSuffix(".") || w.unicodeScalars.filter { $0.properties.isAlphabetic }.count < 2 }
            if !words.contains(where: isInitial) { k = 1 }
        }
        return words[k...].joined(separator: " ")
    }

    /// `s` without its bracketed groups («(…)», «[…]»), whitespace collapsed.
    static func withoutBrackets(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        var depth = 0
        for c in s.unicodeScalars {
            if c == "(" || c == "[" { depth += 1; continue }
            if (c == ")" || c == "]") && depth > 0 { depth -= 1; continue }
            if depth == 0 { out.append(c) }
        }
        return TextKey.collapse(String(out))
    }

    /// A version number word: «v8», «V2.1», «1.8», «2.85.0».
    static func isVersion(_ word: String) -> Bool {
        var u = Array(word.unicodeScalars)
        if let f = u.first, f == "v" || f == "V", u.count > 1, ("0"..."9").contains(u[1]) {
            u.removeFirst()
            return u.allSatisfy { ("0"..."9").contains($0) || $0 == "." } && u.last != "."
        }
        let parts = String(String.UnicodeScalarView(u)).split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 2 && parts.allSatisfy { !$0.isEmpty && $0.unicodeScalars.allSatisfy { ("0"..."9").contains($0) } }
    }

    /// Junk authors of PDF Info (docs/SPEC.md step 3; `author.isJunk`): empty, «Unknown», «Administrator», «Admin»,
    /// «user», «owner», «Autor», «Desconocido», «Autor desconocido», «Sin autor», «Anonymous» (any case), containing
    /// «@», or equal to the PDF's `/Creator`. «Anónimo» is kept: it is how anonymous classics are credited. Round 4
    /// adds names that are a program («XP BlackCrystal™ v8»: a ™, ® or ©, or a version word like «v8» or «1.8») or
    /// carry a web address («www.FreeLibros.com»).
    public static func isJunk(_ author: String, creator: String?) -> Bool {
        let a = TextKey.collapse(author)
        if a.isEmpty || a.contains("@") { return true }
        if a.unicodeScalars.contains(where: { $0 == "\u{2122}" || $0 == "\u{00AE}" || $0 == "\u{00A9}" }) { return true }
        let words = a.split(separator: " ").map(String.init)
        if words.contains(where: { isVersion($0) || MetadataRules.isWebAddress($0) }) { return true }
        let k = TextKey.lower(a)
        if ["unknown", "administrator", "admin", "user", "owner", "autor", "author", "usuario", "desconocido", "desconocida",
            "autor desconocido", "autora desconocida", "unknown author", "sin autor", "anonymous"].contains(k) { return true }
        if let creator, TextKey.lower(TextKey.collapse(creator)) == k { return true }
        return false
    }
}

/// Metadata from a file name (docs/SPEC.md step 3 «File name fallback»; `filename.parse`).
public enum FilenameParser {
    public struct Result: Hashable, Sendable {
        public var title: String
        public var author: String?
        public var year: Int?
    }

    /// On the stem (extension removed, NFC): with « - » or « – » after a non-empty author → author, title and an
    /// optional trailing «(YYYY)»; else the title is the stem without a trailing «(YYYY)» or «_YYYY», the year taken
    /// from it. Underscores become spaces; parts are cleaned like titles.
    public static func parse(_ fileName: String) -> Result {
        var stem = (fileName as NSString).lastPathComponent
        if let dot = stem.lastIndex(of: "."), dot != stem.startIndex { stem = String(stem[..<dot]) }
        stem = stem.precomposedStringWithCanonicalMapping
        let spaced = stem.replacingOccurrences(of: "_", with: " ")
        for sep in [" - ", " – "] {
            if let r = spaced.range(of: sep), r.lowerBound != spaced.startIndex {
                let author = TextKey.collapse(String(spaced[..<r.lowerBound]))
                var rest = String(spaced[r.upperBound...])
                var year: Int?
                if let (t, y) = trailingParenYear(rest) { rest = t; year = y }
                let title = TextKey.collapse(rest)
                if !author.isEmpty && !title.isEmpty {
                    return Result(title: title, author: author, year: MetadataRules.year(year))
                }
            }
        }
        var title = stem
        var year: Int?
        if let (t, y) = trailingParenYear(title) {
            title = t; year = y
        } else if let u = title.range(of: "_", options: .backwards), title[u.upperBound...].count == 4,
                  title[u.upperBound...].allSatisfy({ $0.isASCII && $0.isNumber }) {
            year = Int(title[u.upperBound...])
            title = String(title[..<u.lowerBound])
        }
        title = TextKey.collapse(title.replacingOccurrences(of: "_", with: " "))
        return Result(title: title, author: nil, year: MetadataRules.year(year))
    }

    /// «Título (2004)» → («Título», 2004).
    static func trailingParenYear(_ s: String) -> (String, Int)? {
        let scalars = Array(s.unicodeScalars)
        guard scalars.count >= 6, scalars[scalars.count - 1] == ")", scalars[scalars.count - 6] == "(" else { return nil }
        let digits = scalars[(scalars.count - 5)..<(scalars.count - 1)]
        guard digits.allSatisfy({ ("0"..."9").contains($0) }), let y = Int(String(String.UnicodeScalarView(digits))) else { return nil }
        var head = String(String.UnicodeScalarView(scalars[0..<(scalars.count - 6)]))
        while head.hasSuffix(" ") { head.removeLast() }
        return (head, y)
    }
}
