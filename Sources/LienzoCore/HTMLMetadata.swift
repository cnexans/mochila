import Foundation

// Link previews read a few things out of HTML pages: meta tags, the title, the first <h1>, <link> icons, a
// meta refresh and the first large image of the article. The scanner below is deliberately small and
// fully specified (docs/CORE_API.md § Link previews) so the Kotlin port gives byte-identical results; it is
// not a general HTML parser.

// MARK: - Text helpers

/// Whitespace and entity rules shared by every text value a link preview stores.
public enum HTMLText {
    /// Whitespace for collapsing: ASCII whitespace (space, \t, \n, \v, \f, \r), U+0085, U+00A0, U+1680,
    /// U+2000…U+200A, U+2028, U+2029, U+202F, U+205F, U+3000. (Spelled out so every platform agrees.)
    public static func isSpace(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x09...0x0D, 0x20, 0x85, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000: return true
        default: return false
        }
    }

    /// Collapses runs of whitespace to one space and trims both ends.
    public static func collapse(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        var pendingSpace = false
        for scalar in s.unicodeScalars {
            if isSpace(scalar) {
                pendingSpace = !out.isEmpty
            } else {
                if pendingSpace { out.append(" "); pendingSpace = false }
                out.append(scalar)
            }
        }
        return String(out)
    }

    /// Collapsed text cut to `max` Unicode scalars (the last one replaced by `…` when cut); nil when empty.
    public static func clean(_ s: String?, max: Int) -> String? {
        guard let s else { return nil }
        let c = collapse(s)
        guard !c.isEmpty else { return nil }
        let scalars = Array(c.unicodeScalars)
        guard scalars.count > max else { return c }
        var out = String.UnicodeScalarView(scalars.prefix(max - 1))
        while let last = out.last, isSpace(last) { out.removeLast() }
        out.append("…")
        return String(out)
    }

    /// Named entities decoded by `decodeEntities` (case-sensitive; a `;` is required).
    public static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}", "ensp": "\u{2002}",
        "emsp": "\u{2003}", "thinsp": "\u{2009}", "zwnj": "\u{200C}", "zwj": "\u{200D}", "shy": "\u{AD}",
        "ndash": "–", "mdash": "—", "hellip": "…", "laquo": "«", "raquo": "»", "lsaquo": "‹", "rsaquo": "›",
        "lsquo": "‘", "rsquo": "’", "sbquo": "‚", "ldquo": "“", "rdquo": "”", "bdquo": "„", "bull": "•",
        "middot": "·", "copy": "©", "reg": "®", "trade": "™", "deg": "°", "plusmn": "±", "times": "×",
        "divide": "÷", "euro": "€", "pound": "£", "yen": "¥", "cent": "¢", "sect": "§", "para": "¶",
        "iexcl": "¡", "iquest": "¿", "ordf": "ª", "ordm": "º", "sup1": "¹", "sup2": "²", "sup3": "³",
        "frac12": "½", "frac14": "¼", "frac34": "¾", "micro": "µ", "dagger": "†", "Dagger": "‡", "permil": "‰",
        "prime": "′", "Prime": "″",
        "Agrave": "À", "Aacute": "Á", "Acirc": "Â", "Atilde": "Ã", "Auml": "Ä", "Aring": "Å", "AElig": "Æ",
        "Ccedil": "Ç", "Egrave": "È", "Eacute": "É", "Ecirc": "Ê", "Euml": "Ë", "Igrave": "Ì", "Iacute": "Í",
        "Icirc": "Î", "Iuml": "Ï", "ETH": "Ð", "Ntilde": "Ñ", "Ograve": "Ò", "Oacute": "Ó", "Ocirc": "Ô",
        "Otilde": "Õ", "Ouml": "Ö", "Oslash": "Ø", "Ugrave": "Ù", "Uacute": "Ú", "Ucirc": "Û", "Uuml": "Ü",
        "Yacute": "Ý", "THORN": "Þ", "szlig": "ß", "agrave": "à", "aacute": "á", "acirc": "â", "atilde": "ã",
        "auml": "ä", "aring": "å", "aelig": "æ", "ccedil": "ç", "egrave": "è", "eacute": "é", "ecirc": "ê",
        "euml": "ë", "igrave": "ì", "iacute": "í", "icirc": "î", "iuml": "ï", "eth": "ð", "ntilde": "ñ",
        "ograve": "ò", "oacute": "ó", "ocirc": "ô", "otilde": "õ", "ouml": "ö", "oslash": "ø", "ugrave": "ù",
        "uacute": "ú", "ucirc": "û", "uuml": "ü", "yacute": "ý", "thorn": "þ", "yuml": "ÿ", "OElig": "Œ",
        "oelig": "œ", "Scaron": "Š", "scaron": "š", "Yuml": "Ÿ",
    ]

    /// Numeric references 128…159 mean their windows-1252 character (as in browsers).
    static let c1Remap: [UInt32: UInt32] = [
        0x80: 0x20AC, 0x82: 0x201A, 0x83: 0x0192, 0x84: 0x201E, 0x85: 0x2026, 0x86: 0x2020, 0x87: 0x2021,
        0x88: 0x02C6, 0x89: 0x2030, 0x8A: 0x0160, 0x8B: 0x2039, 0x8C: 0x0152, 0x8E: 0x017D, 0x91: 0x2018,
        0x92: 0x2019, 0x93: 0x201C, 0x94: 0x201D, 0x95: 0x2022, 0x96: 0x2013, 0x97: 0x2014, 0x98: 0x02DC,
        0x99: 0x2122, 0x9A: 0x0161, 0x9B: 0x203A, 0x9C: 0x0153, 0x9E: 0x017E, 0x9F: 0x0178,
    ]

    /// Decodes `&name;` (see `namedEntities`), `&#ddd;` and `&#xhh;`. The `;` must be within the first 12
    /// characters starting at `&`. Unknown names, code points 0, above U+10FFFF or surrogates stay literal.
    public static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            if s[i] == "&", let semi = s[i...].prefix(12).firstIndex(of: ";") {
                let name = String(s[s.index(after: i)..<semi])
                if let r = namedEntities[name] {
                    out += r; i = s.index(after: semi); continue
                }
                if name.hasPrefix("#") {
                    let num = name.dropFirst()
                    let isHex = num.first == "x" || num.first == "X"
                    let digits = isHex ? num.dropFirst() : num
                    if !digits.isEmpty, digits.allSatisfy({ $0.isASCII && (isHex ? $0.isHexDigit : $0.isNumber) }),
                       var code = UInt32(digits, radix: isHex ? 16 : 10) {
                        code = c1Remap[code] ?? code
                        if code != 0, let scalar = Unicode.Scalar(code) {
                            out.unicodeScalars.append(scalar); i = s.index(after: semi); continue
                        }
                    }
                }
            }
            out.append(s[i])
            i = s.index(after: i)
        }
        return out
    }
}

// MARK: - Scanner

/// Minimal HTML tokenizer over the UTF-8 bytes of a decoded page (see `HTMLMetadata.parse`).
struct HTMLScanner {
    enum Token {
        /// Start or end tag; attribute names lowercased, values entity-decoded, first occurrence wins.
        case tag(name: String, attrs: [String: String], isEnd: Bool)
        /// Text between tags (entity-decoded), and the whole content of `<title>` / `<textarea>`.
        case text(String)
    }

    static func isASCIISpace(_ b: UInt8) -> Bool { b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0C || b == 0x0D }
    static func isASCIILetter(_ b: UInt8) -> Bool { (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) }
    static func lower(_ b: UInt8) -> UInt8 { (b >= 0x41 && b <= 0x5A) ? b + 32 : b }

    /// Index of `needle` (ASCII, matched case-insensitively) at or after `from`, or nil.
    static func find(_ needle: [UInt8], in b: [UInt8], from: Int) -> Int? {
        guard !needle.isEmpty, b.count >= needle.count else { return nil }
        var i = from
        let last = b.count - needle.count
        while i <= last {
            var k = 0
            while k < needle.count && lower(b[i + k]) == needle[k] { k += 1 }
            if k == needle.count { return i }
            i += 1
        }
        return nil
    }

    /// Calls `emit` for every token of `html`.
    /// - `<!-- … -->` comments, `<!…>` and `<?…>` are skipped.
    /// - `<` not followed by a letter (or `/` + letter) is text.
    /// - Tag names: up to whitespace, `/` or `>`, lowercased. Attributes: name up to whitespace, `=`, `>` or `/`;
    ///   value double- or single-quoted (to the matching quote) or unquoted (to whitespace or `>`).
    /// - `<script>` and `<style>` content is skipped up to `</script` / `</style` (case-insensitive);
    ///   `<title>` and `<textarea>` content is one text token up to its end tag.
    static func scan(_ html: String, _ emit: (Token) -> Void) {
        let b = Array(html.utf8)
        let n = b.count
        func str(_ r: Range<Int>) -> String { String(decoding: b[r], as: UTF8.self) }
        var i = 0
        while i < n {
            if b[i] != UInt8(ascii: "<") {
                var j = i
                while j < n && b[j] != UInt8(ascii: "<") { j += 1 }
                emit(.text(HTMLText.decodeEntities(str(i..<j))))
                i = j
                continue
            }
            if i + 3 < n, b[i + 1] == UInt8(ascii: "!"), b[i + 2] == UInt8(ascii: "-"), b[i + 3] == UInt8(ascii: "-") {
                i = find(Array("-->".utf8), in: b, from: i + 4).map { $0 + 3 } ?? n
                continue
            }
            if i + 1 < n, b[i + 1] == UInt8(ascii: "!") || b[i + 1] == UInt8(ascii: "?") {
                var j = i + 2
                while j < n && b[j] != UInt8(ascii: ">") { j += 1 }
                i = min(n, j + 1)
                continue
            }
            var j = i + 1
            var isEnd = false
            if j < n && b[j] == UInt8(ascii: "/") { isEnd = true; j += 1 }
            guard j < n, isASCIILetter(b[j]) else {
                emit(.text("<"))
                i += 1
                continue
            }
            let nameStart = j
            while j < n && !isASCIISpace(b[j]) && b[j] != UInt8(ascii: "/") && b[j] != UInt8(ascii: ">") { j += 1 }
            let name = String(decoding: b[nameStart..<j].map(lower), as: UTF8.self)
            var attrs: [String: String] = [:]
            while j < n {
                while j < n && (isASCIISpace(b[j]) || b[j] == UInt8(ascii: "/")) { j += 1 }
                if j >= n { break }
                if b[j] == UInt8(ascii: ">") { j += 1; break }
                let attrStart = j
                j += 1 // an attribute name has at least one character (even `=`)
                while j < n && !isASCIISpace(b[j]) && b[j] != UInt8(ascii: "=") && b[j] != UInt8(ascii: ">") && b[j] != UInt8(ascii: "/") { j += 1 }
                let attrName = String(decoding: b[attrStart..<j].map(lower), as: UTF8.self)
                var k = j
                while k < n && isASCIISpace(b[k]) { k += 1 }
                var value = ""
                if k < n && b[k] == UInt8(ascii: "=") {
                    k += 1
                    while k < n && isASCIISpace(b[k]) { k += 1 }
                    if k < n && (b[k] == UInt8(ascii: "\"") || b[k] == UInt8(ascii: "'")) {
                        let quote = b[k]
                        let vs = k + 1
                        var ve = vs
                        while ve < n && b[ve] != quote { ve += 1 }
                        value = str(vs..<ve)
                        k = min(n, ve + 1)
                    } else {
                        let vs = k
                        while k < n && !isASCIISpace(b[k]) && b[k] != UInt8(ascii: ">") { k += 1 }
                        value = str(vs..<k)
                    }
                    j = k
                }
                if !isEnd, attrs[attrName] == nil { attrs[attrName] = HTMLText.decodeEntities(value) }
            }
            emit(.tag(name: name, attrs: isEnd ? [:] : attrs, isEnd: isEnd))
            i = j
            if !isEnd, name == "script" || name == "style" || name == "title" || name == "textarea" {
                let close = find(Array("</\(name)".utf8), in: b, from: i) ?? n
                if name == "title" || name == "textarea" { emit(.text(HTMLText.decodeEntities(str(i..<close)))) }
                i = close
            }
        }
    }
}

// MARK: - Metadata

/// What a link preview reads from an HTML page (`HTMLMetadata.parse`).
public struct HTMLMetadata: Hashable, Sendable {
    /// `og:title` → `twitter:title` → `<title>` → first `<h1>` (collapsed, ≤ 300 scalars).
    public var title: String?
    /// `og:description` → `description` → `twitter:description` (collapsed, ≤ 1000 scalars).
    public var summary: String?
    /// `og:site_name` (collapsed); nil when absent.
    public var siteName: String?
    /// First of `imageURLs`.
    public var imageURL: String?
    /// Image candidates in the order they are tried, each resolved to an absolute http(s) URL (unresolvable ones
    /// dropped, duplicates removed): `og:image`, `og:image:url`, `og:image:secure_url`, `twitter:image`,
    /// `twitter:image:src`, `<link rel="image_src">`, first large `<img>` inside `<article>` / `<main>`.
    public var imageURLs: [String]
    /// Icon candidates in the order they are tried: `apple-touch-icon(-precomposed)` links (largest `sizes`
    /// first), `icon` links that are not SVG (largest first), then `/favicon.ico` of the page's origin.
    public var iconURLs: [String]
    /// Target of `<meta http-equiv="refresh" content="N; url=…">` (absolute), if any.
    public var refreshURL: String?
    /// Charset declared by `<meta charset>` / `<meta http-equiv="content-type">` (lowercased label).
    public var declaredCharset: String?
    /// `citation_title` (scholarly pages, arXiv).
    public var citationTitle: String?
    /// Every `citation_author` value, in order.
    public var citationAuthors: [String]
    /// True when the page has `og:title` or `og:image`.
    public var hasOpenGraph: Bool

    public init(title: String? = nil, summary: String? = nil, siteName: String? = nil, imageURL: String? = nil,
                imageURLs: [String]? = nil, iconURLs: [String] = [], refreshURL: String? = nil, declaredCharset: String? = nil,
                citationTitle: String? = nil, citationAuthors: [String] = [], hasOpenGraph: Bool = false) {
        self.title = title; self.summary = summary; self.siteName = siteName; self.imageURL = imageURL
        self.imageURLs = imageURLs ?? imageURL.map { [$0] } ?? []
        self.iconURLs = iconURLs; self.refreshURL = refreshURL; self.declaredCharset = declaredCharset
        self.citationTitle = citationTitle; self.citationAuthors = citationAuthors; self.hasOpenGraph = hasOpenGraph
    }

    /// Maximum Unicode scalars of a title / summary.
    public static let maxTitle = 300
    public static let maxSummary = 1000

    /// Parses `html`; relative URLs resolve against `baseURL` (the page's final URL).
    ///
    /// Meta tags anywhere in the document count: key = `property` → `name` → `itemprop` (lowercased, trimmed),
    /// value = `content` (entity-decoded, collapsed; empty values ignored); the first value of a key wins
    /// (`citation_author` collects all). An `<img>` qualifies for the article image when it is inside an open
    /// `<article>` or `<main>`, its `src` (else `data-src`) is not a `data:` URL nor `.svg`, and its `width`
    /// / `height` attributes, when they are plain integers, are ≥ 200 / ≥ 100. `<title>` inside `<svg>` is ignored,
    /// and so is an `<h1>` inside `<noscript>` (the "JavaScript is disabled" notice of challenge pages).
    public static func parse(html: String, baseURL: String?) -> HTMLMetadata {
        var metas: [String: String] = [:]
        var authors: [String] = []
        var titleTag: String?
        var h1: String?
        var h1Buffer: String?
        var svgDepth = 0
        var noscriptDepth = 0
        var contentDepth = 0
        var articleImage: String?
        var imageSrc: String?
        var touchIcons: [(href: String, size: Int)] = []
        var icons: [(href: String, size: Int)] = []
        var refresh: String?
        var charset: String?
        var pendingTitle = false

        HTMLScanner.scan(html) { token in
            switch token {
            case .text(let t):
                if pendingTitle {
                    // The text right after a `<title>` tag is its whole content.
                    titleTag = HTMLText.clean(t, max: maxTitle)
                    pendingTitle = false
                } else if h1Buffer != nil {
                    h1Buffer! += t
                }
            case .tag(let name, let attrs, let isEnd):
                pendingTitle = name == "title" && !isEnd && svgDepth == 0 && titleTag == nil
                switch name {
                case "svg": svgDepth = max(0, svgDepth + (isEnd ? -1 : 1))
                case "noscript": noscriptDepth = max(0, noscriptDepth + (isEnd ? -1 : 1))
                case "article", "main": contentDepth = max(0, contentDepth + (isEnd ? -1 : 1))
                case "h1":
                    if isEnd {
                        if let buf = h1Buffer, h1 == nil, let t = HTMLText.clean(buf, max: maxTitle) { h1 = t }
                        h1Buffer = nil
                    } else if h1 == nil && noscriptDepth == 0 {
                        h1Buffer = ""
                    }
                case "meta" where !isEnd:
                    if let equiv = attrs["http-equiv"]?.trimmingCharacters(in: .whitespaces).lowercased(), let content = attrs["content"] {
                        if equiv == "refresh", refresh == nil { refresh = parseRefresh(content) }
                        if equiv == "content-type", charset == nil { charset = HTMLCharset.charsetParameter(content) }
                    }
                    if charset == nil, let c = attrs["charset"] {
                        let label = HTMLCharset.cleanLabel(c)
                        if !label.isEmpty { charset = label }
                    }
                    guard let rawKey = attrs["property"] ?? attrs["name"] ?? attrs["itemprop"],
                          let content = attrs["content"] else { break }
                    let key = HTMLText.collapse(rawKey).lowercased()
                    guard !key.isEmpty, let value = HTMLText.clean(content, max: Int.max) else { break }
                    if key == "citation_author" { authors.append(value) }
                    if metas[key] == nil { metas[key] = value }
                case "link" where !isEnd:
                    guard let href = attrs["href"].map(HTMLText.collapse), !href.isEmpty else { break }
                    let rels = (attrs["rel"] ?? "").lowercased().split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" || $0 == "\u{0C}" }).map(String.init)
                    let size = largestSize(attrs["sizes"])
                    if rels.contains("image_src"), imageSrc == nil { imageSrc = href }
                    if rels.contains("apple-touch-icon") || rels.contains("apple-touch-icon-precomposed") {
                        touchIcons.append((href, size))
                    } else if rels.contains("icon") {
                        let type = (attrs["type"] ?? "").lowercased()
                        if !type.contains("svg") && !isSVGPath(href) { icons.append((href, size)) }
                    }
                case "img" where !isEnd:
                    guard contentDepth > 0, articleImage == nil else { break }
                    var src = attrs["src"].map(HTMLText.collapse) ?? ""
                    if src.isEmpty || src.lowercased().hasPrefix("data:") { src = attrs["data-src"].map(HTMLText.collapse) ?? "" }
                    guard !src.isEmpty, !src.lowercased().hasPrefix("data:"), !isSVGPath(src) else { break }
                    if let w = attrs["width"].flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }), w < 200 { break }
                    if let h = attrs["height"].flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }), h < 100 { break }
                    articleImage = src
                default: break
                }
            }
        }
        func resolve(_ raw: String?) -> String? {
            guard let raw else { return nil }
            return URLTools.resolve(raw, against: baseURL)
        }
        var meta = HTMLMetadata()
        let titleSource = [metas["og:title"], metas["twitter:title"], titleTag, h1].first { HTMLText.clean($0, max: maxTitle) != nil } ?? nil
        meta.title = HTMLText.clean(titleSource, max: maxTitle)
        meta.summary = [metas["og:description"], metas["description"], metas["twitter:description"]]
            .lazy.compactMap { HTMLText.clean($0, max: maxSummary) }.first
        // A description that only repeats the title (Amazon: og:description = og:title) would show the text twice.
        if let summary = meta.summary, summary == HTMLText.clean(titleSource, max: maxSummary) { meta.summary = nil }
        meta.siteName = HTMLText.clean(metas["og:site_name"], max: maxTitle)
        var imageURLs: [String] = []
        for candidate in [metas["og:image"], metas["og:image:url"], metas["og:image:secure_url"], metas["twitter:image"],
                          metas["twitter:image:src"], imageSrc, articleImage] {
            if let u = resolve(candidate), !imageURLs.contains(u) { imageURLs.append(u) }
        }
        meta.imageURLs = imageURLs
        meta.imageURL = imageURLs.first
        var iconURLs: [String] = []
        func addIcon(_ u: String?) { if let u, !iconURLs.contains(u) { iconURLs.append(u) } }
        for i in stableSortedBySize(touchIcons) { addIcon(resolve(i)) }
        for i in stableSortedBySize(icons) { addIcon(resolve(i)) }
        if let base = baseURL, let origin = URLTools.origin(of: base) { addIcon(origin + "/favicon.ico") }
        meta.iconURLs = iconURLs
        meta.refreshURL = resolve(refresh)
        meta.declaredCharset = charset
        meta.citationTitle = HTMLText.clean(metas["citation_title"], max: maxTitle)
        meta.citationAuthors = authors
        meta.hasOpenGraph = metas["og:title"] != nil || metas["og:image"] != nil
        return meta
    }

    /// `sizes="32x32 16x16"` → 32 (largest width; `any` or garbage → 0).
    static func largestSize(_ sizes: String?) -> Int {
        guard let sizes else { return 0 }
        var best = 0
        for token in sizes.lowercased().split(separator: " ") {
            let parts = token.split(separator: "x")
            if parts.count == 2, let w = Int(parts[0]), Int(parts[1]) != nil { best = max(best, w) }
        }
        return best
    }

    static func stableSortedBySize(_ list: [(href: String, size: Int)]) -> [String] {
        list.enumerated().sorted { a, b in a.element.size != b.element.size ? a.element.size > b.element.size : a.offset < b.offset }
            .map(\.element.href)
    }

    static func isSVGPath(_ href: String) -> Bool {
        let path = href.split(separator: "?", maxSplits: 1).first.map(String.init) ?? href
        return path.lowercased().hasSuffix(".svg")
    }

    /// `"0; url=/x"`, `"0;URL='x'"`, `"5, url=x"` → `x`; no URL → nil.
    static func parseRefresh(_ content: String) -> String? {
        guard let sep = content.firstIndex(where: { $0 == ";" || $0 == "," }) else { return nil }
        var rest = content[content.index(after: sep)...].trimmingCharacters(in: .whitespacesAndNewlines)
        if rest.lowercased().hasPrefix("url") {
            let afterURL = rest.dropFirst(3).trimmingCharacters(in: .whitespaces)
            if afterURL.hasPrefix("=") { rest = afterURL.dropFirst().trimmingCharacters(in: .whitespaces) }
        }
        if let q = rest.first, q == "'" || q == "\"" {
            rest = String(rest.dropFirst())
            if let end = rest.firstIndex(of: q) { rest = String(rest[..<end]) }
        }
        let url = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        return url.isEmpty ? nil : url
    }
}

// MARK: - Charsets

/// Character set detection and decoding of HTML bodies.
///
/// Order: byte order mark → `charset` of the Content-Type header → `<meta charset>` / `<meta http-equiv=
/// "content-type">` in the first 4096 bytes → UTF-8 when the bytes are valid UTF-8 (an incomplete sequence at
/// the very end, from a cut body, is allowed) → windows-1252. Labels map to the canonical names of
/// `canonical(_:)`; unknown labels are ignored.
public enum HTMLCharset {
    /// Canonical charset name for a label, or nil when unsupported.
    public static func canonical(_ label: String) -> String? {
        switch cleanLabel(label) {
        case "utf-8", "utf8", "unicode-1-1-utf-8": return "utf-8"
        case "utf-16", "utf-16le": return "utf-16le"
        case "utf-16be": return "utf-16be"
        case "windows-1252", "cp1252", "x-cp1252", "iso-8859-1", "iso8859-1", "iso_8859-1", "latin1", "l1", "us-ascii", "ascii":
            return "windows-1252"
        case "iso-8859-15", "iso8859-15", "iso_8859-15", "latin-9", "l9": return "iso-8859-15"
        case "iso-8859-2", "iso8859-2", "latin2", "l2": return "iso-8859-2"
        case "windows-1250", "cp1250": return "windows-1250"
        case "windows-1251", "cp1251": return "windows-1251"
        case "koi8-r", "koi8r": return "koi8-r"
        case "shift_jis", "shift-jis", "sjis", "x-sjis", "ms932", "windows-31j", "ms_kanji", "csshiftjis": return "shift_jis"
        case "euc-jp": return "euc-jp"
        case "iso-2022-jp": return "iso-2022-jp"
        case "gb18030", "gbk", "gb2312", "x-gbk", "cp936": return "gb18030"
        case "big5", "big5-hkscs", "x-x-big5": return "big5"
        case "euc-kr", "ks_c_5601-1987", "windows-949": return "euc-kr"
        default: return nil
        }
    }

    /// Lowercased, trimmed, quotes removed.
    static func cleanLabel(_ s: String) -> String {
        s.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'"))).lowercased()
    }

    /// `charset` parameter of a Content-Type value.
    public static func charsetParameter(_ contentType: String) -> String? {
        for part in contentType.split(separator: ";").dropFirst() {
            let kv = part.split(separator: "=", maxSplits: 1)
            guard kv.count == 2, kv[0].trimmingCharacters(in: .whitespaces).lowercased() == "charset" else { continue }
            let v = cleanLabel(String(kv[1]))
            return v.isEmpty ? nil : v
        }
        return nil
    }

    /// Charset to decode `data` with (canonical name).
    public static func detect(_ data: Data, headerCharset: String?) -> String {
        let b = [UInt8](data.prefix(3))
        if b.count >= 3, b[0] == 0xEF, b[1] == 0xBB, b[2] == 0xBF { return "utf-8" }
        if b.count >= 2, b[0] == 0xFF, b[1] == 0xFE { return "utf-16le" }
        if b.count >= 2, b[0] == 0xFE, b[1] == 0xFF { return "utf-16be" }
        if let h = headerCharset, let c = canonical(h) { return c }
        let head = String(decoding: data.prefix(4096).map { UInt16($0) }, as: UTF16.self) // bytes as Latin-1
        if let declared = HTMLMetadata.parse(html: head, baseURL: nil).declaredCharset, var c = canonical(declared) {
            // A page cannot declare itself UTF-16 in ASCII markup: it is UTF-8 (WHATWG).
            if c.hasPrefix("utf-16") { c = "utf-8" }
            return c
        }
        return isUTF8(data) ? "utf-8" : "windows-1252"
    }

    /// True when `data` is valid UTF-8, allowing one incomplete sequence at the very end.
    public static func isUTF8(_ data: Data) -> Bool {
        let b = [UInt8](data)
        var i = 0
        let n = b.count
        while i < n {
            let c = b[i]
            var len = 0
            if c < 0x80 { i += 1; continue }
            else if c >= 0xC2 && c <= 0xDF { len = 2 }
            else if c >= 0xE0 && c <= 0xEF { len = 3 }
            else if c >= 0xF0 && c <= 0xF4 { len = 4 }
            else { return false }
            if i + len > n {
                // Cut in the middle of a character: fine if what is there is a valid prefix.
                for k in 1..<(n - i) where b[i + k] & 0xC0 != 0x80 { return false }
                return true
            }
            for k in 1..<len where b[i + k] & 0xC0 != 0x80 { return false }
            if c == 0xE0 && b[i + 1] < 0xA0 { return false }
            if c == 0xED && b[i + 1] > 0x9F { return false }
            if c == 0xF0 && b[i + 1] < 0x90 { return false }
            if c == 0xF4 && b[i + 1] > 0x8F { return false }
            i += len
        }
        return true
    }

    /// Decodes `data` with a canonical charset (BOM dropped). Invalid sequences: UTF-8 is decoded lossily;
    /// other charsets fall back to windows-1252, then Latin-1.
    public static func decode(_ data: Data, charset: String) -> String {
        var data = data
        switch charset {
        case "utf-8":
            if data.starts(with: [0xEF, 0xBB, 0xBF]) { data = data.dropFirst(3) }
            return String(decoding: data, as: UTF8.self)
        case "utf-16le", "utf-16be":
            if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { data = data.dropFirst(2) }
        default: break
        }
        if let s = String(data: data, encoding: encoding(charset)) { return s }
        if let s = String(data: data, encoding: .windowsCP1252) { return s }
        return String(data: data, encoding: .isoLatin1) ?? String(decoding: data, as: UTF8.self)
    }

    static func encoding(_ canonical: String) -> String.Encoding {
        let cf: CFStringEncoding
        switch canonical {
        case "utf-16le": return .utf16LittleEndian
        case "utf-16be": return .utf16BigEndian
        case "windows-1252": return .windowsCP1252
        case "shift_jis": cf = CFStringEncoding(CFStringEncodings.dosJapanese.rawValue)
        case "gb18030": cf = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        case "big5": cf = CFStringEncoding(CFStringEncodings.big5_HKSCS_1999.rawValue)
        case "euc-kr": cf = CFStringEncoding(CFStringEncodings.dosKorean.rawValue)
        default:
            cf = CFStringConvertIANACharSetNameToEncoding(canonical as CFString)
            if cf == kCFStringEncodingInvalidId { return .windowsCP1252 }
        }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
    }
}
