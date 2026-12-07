import Foundation

/// URL helpers.
public enum URLTools {
    /// Trims, adds `https://` to scheme-less web addresses, and validates. Returns nil when invalid.
    public static func normalize(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.contains(" ") else { return nil }
        if s.hasPrefix("//") { s = "https:" + s }
        if !s.contains("://"), let scheme = opaqueScheme(of: s) {
            // `mailto:a@b.c`, `tel:+34…`: keep URIs with an explicit scheme instead of prefixing https://.
            guard s.count > scheme.count + 1, URL(string: s) != nil else { return nil }
            return s
        }
        if !s.contains("://") {
            guard s.contains("."), !s.hasPrefix(".") else { return nil }
            s = "https://" + s
        }
        guard let url = URL(string: s), let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { return nil }
        if scheme == "http" || scheme == "https" { guard let host = url.host, !host.isEmpty else { return nil } }
        return s
    }

    /// Scheme of a `scheme:rest` URI without `//` (RFC 3986 scheme characters before the first `:`),
    /// or nil when the text is rather `host:port` (`localhost:8080`, `example.com:80/x`).
    static func opaqueScheme(of s: String) -> String? {
        guard let colon = s.firstIndex(of: ":") else { return nil }
        let scheme = s[..<colon]
        guard let first = scheme.first, first.isASCII, first.isLetter,
              scheme.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == ".") })
        else { return nil }
        let rest = s[s.index(after: colon)...]
        let port = rest.prefix { $0.isASCII && $0.isNumber }
        if !port.isEmpty, port.count == rest.count || ["/", "?", "#"].contains(rest[port.endIndex]) { return nil }
        return String(scheme).lowercased()
    }

    /// True when the string looks like a web URL (paste detection). `http(s)://` URLs always do. Text without a
    /// scheme needs a dotted host with a letter TLD (2+ letters) and more evidence, because file names
    /// (`README.md`, `package.json`, `node.js`) have the same shape: a `www.` host, a common web TLD
    /// (`commonTLDs`), or, for other TLDs that are not file extensions (`fileExtensions`), a path or query
    /// (`example.museum/x`).
    public static func looksLikeURL(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasPrefix("http://") || s.lowercased().hasPrefix("https://") { return normalize(s) != nil }
        guard !s.contains(" "), let n = normalize(s), let url = URL(string: n), let host = url.host else { return false }
        let tld = (host.split(separator: ".").last.map(String.init) ?? "").lowercased()
        guard host.contains("."), tld.count >= 2, tld.allSatisfy(\.isLetter) else { return false }
        if host.lowercased().hasPrefix("www.") || commonTLDs.contains(tld) { return true }
        if fileExtensions.contains(tld) { return false }
        let path = url.path
        return (!path.isEmpty && path != "/") || !(url.query ?? "").isEmpty
    }

    /// Top-level domains that make a scheme-less `name.tld` a link on their own (`claude.ai`, `midominio.es`).
    /// Excludes TLDs that are common file extensions (`.md`, `.py`, `.pl`, `.sh`, `.rs`, `.zip`, `.mov`, `.app`).
    public static let commonTLDs: Set<String> = [
        "com", "net", "org", "edu", "gov", "mil", "int", "info", "biz", "io", "dev", "ai", "co", "me", "tv", "ly",
        "gg", "fm", "to", "xyz", "site", "online", "store", "shop", "tech", "blog", "page", "news", "cloud", "live",
        "studio", "design", "art", "wiki", "club", "top", "space", "website", "digital", "media", "network", "link",
        "email", "agency", "academy", "social", "group", "world", "today", "life", "pro", "cat", "eus", "gal",
        "es", "mx", "ar", "cl", "pe", "ve", "uy", "ec", "bo", "cr", "gt", "hn", "ni", "pa", "do", "cu", "sv", "br",
        "pt", "uk", "de", "fr", "it", "nl", "eu", "us", "ca", "au", "nz", "jp", "cn", "kr", "in", "ru", "ch", "se",
        "no", "dk", "fi", "be", "at", "ie", "cz", "gr", "tr", "il", "za", "sg", "hk", "tw", "vn", "th", "ph",
    ]

    /// File extensions that are never treated as a TLD without `www.` (`notes.txt/x` stays text).
    public static let fileExtensions: Set<String> = [
        "md", "markdown", "txt", "rtf", "json", "js", "mjs", "cjs", "ts", "tsx", "jsx", "html", "htm", "css", "scss",
        "less", "xml", "plist", "yaml", "yml", "toml", "ini", "cfg", "conf", "env", "py", "rb", "go", "rs", "swift",
        "kt", "kts", "java", "cc", "cpp", "hpp", "cs", "mm", "sh", "zsh", "bash", "fish", "pl", "pm", "php", "sql",
        "csv", "tsv", "log", "lock", "pdf", "png", "jpg", "jpeg", "gif", "webp", "heic", "svg", "tif", "tiff", "bmp",
        "ico", "zip", "gz", "tar", "tgz", "rar", "dmg", "pkg", "app", "exe", "dll", "so", "dylib", "mov", "mp4",
        "mp3", "wav", "aac", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "key", "pages", "numbers", "lienzo",
        "gradle", "sum", "mod", "ipynb", "lua", "dart", "vue", "svelte", "xcodeproj", "pbxproj", "storyboard",
        "xib", "strings", "entitlements", "framework", "bundle", "sqlite", "db", "bak", "tmp", "old", "orig",
    ]
}

extension URLTools {
    /// ASCII characters kept as they are when a URL from a page is made requestable (RFC 3986 unreserved +
    /// reserved). `%` is kept only before two hex digits.
    static let urlSafe: Set<UInt8> = Set(Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?#[]@!$&'()*+,;=".utf8))

    /// Resolves a URL found in a page (`href`, `src`, `content`, `Location`, refresh target) against `base`
    /// (absolute; nil = `ref` must be absolute) and returns an absolute http(s) URL without fragment, or nil.
    ///
    /// 1. Leading/trailing whitespace is trimmed; tabs, CR and LF inside are removed.
    /// 2. Characters outside `urlSafe` are percent-encoded as UTF-8 (`%` not followed by two hex digits becomes
    ///    `%25`), except non-ASCII characters of the authority (`//host` / `scheme://host`), whose host is
    ///    converted to ASCII with IDNA (punycode).
    /// 3. RFC 3986 reference resolution (dot segments removed).
    /// 4. The scheme must be http/https and the host only `[A-Za-z0-9.-]` (or a bracketed IPv6 literal).
    /// 5. Scheme and host are lowercased; an empty path becomes `/`.
    public static func resolve(_ ref: String, against base: String?) -> String? {
        var raw = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        raw.removeAll { $0 == "\t" || $0 == "\n" || $0 == "\r" || $0 == "\r\n" }
        guard !raw.isEmpty else { return nil }
        // Authority range (in Characters) when the reference has one.
        var authorityStart: String.Index?
        if raw.hasPrefix("//") {
            authorityStart = raw.index(raw.startIndex, offsetBy: 2)
        } else if let r = raw.range(of: "://"), raw[..<r.lowerBound].range(of: "^[A-Za-z][A-Za-z0-9+.-]*$", options: .regularExpression) != nil {
            authorityStart = r.upperBound
        }
        var authorityEnd = raw.endIndex
        if let start = authorityStart { authorityEnd = raw[start...].firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? raw.endIndex }
        var encoded = ""
        var hostText = ""
        var i = raw.startIndex
        while i < raw.endIndex {
            let ch = raw[i]
            let inAuthority = authorityStart.map { i >= $0 && i < authorityEnd } ?? false
            if inAuthority && !ch.isASCII {
                hostText.append(ch)
                encoded.append(ch)
            } else {
                for byte in String(ch).utf8 {
                    if byte == UInt8(ascii: "%") {
                        let rest = raw.utf8[raw.utf8.index(after: String.Index(i, within: raw.utf8)!)...].prefix(2)
                        let isEscape = rest.count == 2 && rest.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 70) || ($0 >= 97 && $0 <= 102) }
                        encoded += isEscape ? "%" : "%25"
                    } else if urlSafe.contains(byte) {
                        encoded.unicodeScalars.append(Unicode.Scalar(byte))
                    } else {
                        encoded += String(format: "%%%02X", byte)
                    }
                }
            }
            i = raw.index(after: i)
        }
        if !hostText.isEmpty {
            // IDNA: let Foundation convert the authority (`ñ.com` → `xn--ida.com`).
            guard let start = authorityStart else { return nil }
            let prefixCount = raw.distance(from: raw.startIndex, to: start)
            let authorityCount = raw.distance(from: start, to: authorityEnd)
            let encodedChars = Array(encoded)
            let authority = String(encodedChars[prefixCount..<(prefixCount + authorityCount)])
            guard let probe = URL(string: "https://" + authority + "/"), let host = probe.host, host.allSatisfy({ $0.isASCII }) else { return nil }
            var rebuilt = authority
            if let at = rebuilt.lastIndex(of: "@") { rebuilt = String(rebuilt[...at]) } else { rebuilt = "" }
            rebuilt += host + (probe.port.map { ":\($0)" } ?? "")
            encoded = String(encodedChars[..<prefixCount]) + rebuilt + String(encodedChars[(prefixCount + authorityCount)...])
        }
        let url: URL?
        if let base, let b = URL(string: base) { url = URL(string: encoded, relativeTo: b)?.absoluteURL } else { url = URL(string: encoded) }
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return nil }
        let hostOK = (host.hasPrefix("[") && host.hasSuffix("]"))
            || host.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "." || $0 == "-") }
            || (host.contains(":") && host.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet(charactersIn: "0123456789abcdefABCDEF:.").contains($0)) })
        guard hostOK else { return nil }
        var s = url.absoluteString
        if let hash = s.firstIndex(of: "#") { s = String(s[..<hash]) }
        // Scheme and host in lowercase: `scheme://[userinfo@]host…`.
        guard let sep = s.range(of: "://") else { return nil }
        let afterScheme = s[sep.upperBound...]
        let outEnd = afterScheme.firstIndex(where: { $0 == "/" || $0 == "?" }) ?? s.endIndex
        let authority = String(s[sep.upperBound..<outEnd])
        let at = authority.lastIndex(of: "@")
        let userinfo = at.map { String(authority[...$0]) } ?? ""
        let hostPort = at.map { String(authority[authority.index(after: $0)...]) } ?? authority
        // An empty path is "/" (what goes on the wire): `https://ex.com?q` → `https://ex.com/?q`.
        let rest = s[outEnd...]
        return scheme + "://" + userinfo + hostPort.lowercased() + (rest.hasPrefix("/") ? "" : "/") + rest
    }

    /// `scheme://host[:port]` of an absolute URL.
    public static func origin(of url: String) -> String? {
        guard let c = URLComponents(string: url), let scheme = c.scheme?.lowercased(), let host = c.host, !host.isEmpty else { return nil }
        return "\(scheme)://\(host.lowercased())" + (c.port.map { ":\($0)" } ?? "")
    }

    /// Lowercased host of a URL (nil when it has none).
    public static func host(of url: String) -> String? {
        guard let h = URL(string: url)?.host, !h.isEmpty else { return nil }
        return h.lowercased()
    }

    /// Extensions dropped from a path segment before it is read as words: pages, images and documents.
    public static let strippedExtensions: Set<String> = [
        "html", "htm", "shtml", "xhtml", "php", "asp", "aspx", "jsp", "cgi", "pdf",
        "jpg", "jpeg", "png", "gif", "webp", "avif", "heic", "heif", "svg", "bmp", "tif", "tiff", "ico",
        "doc", "docx", "odt", "rtf", "txt", "md", "xls", "xlsx", "ods", "csv", "ppt", "pptx", "odp", "key", "pages",
        "numbers", "epub",
    ]
    /// Segments never used as a readable title (compared lowercased, after the extension is dropped).
    public static let genericSegments: Set<String> = ["index", "default", "home", "main", "amp", "wp-content", "wp-includes",
                                                      "wp-admin"]
    /// Hosts whose first path segment is an account (`x.com/anthropicai/status/…` → `@anthropicai · x.com`).
    public static let profileHosts: Set<String> = ["x.com", "twitter.com", "mobile.twitter.com", "instagram.com"]
    /// First segments of `profileHosts` that are sections, not accounts.
    public static let reservedProfileSegments: Set<String> = [
        "i", "home", "search", "explore", "hashtag", "intent", "share", "settings", "messages", "notifications", "compose",
        "login", "signup", "about", "tos", "privacy", "p", "reel", "reels", "stories", "accounts", "direct", "tv",
    ]
    static let wordSeparators: Set<Character> = ["-", "_", "+", ".", "~", " "]

    /// Title for a URL whose page could not be read: `"<words> · <host>"`, or `<host>` alone. Host: lowercased,
    /// without a leading `www.`. In order, the first that applies:
    /// 0. on a `profileHosts` host, its first segment when it is an account name (`[A-Za-z0-9._-]`) not in
    ///    `reservedProfileSegments` → `@name` (`x.com/anthropicai/status/1767…` → `@anthropicai · x.com`);
    /// 1. the LAST path segment (percent-decoded as UTF-8; kept as is when that fails) when it reads like words:
    ///    a `strippedExtensions` extension dropped, split on `-`, `_`, `+`, `.`, `~` and spaces, two or more words
    ///    with at least one letter, or one word of only letters with at least 4 of them; never a `genericSegments`
    ///    segment. Words joined with spaces, first character uppercased;
    /// 2. an account: the first segment `@name` (`[A-Za-z0-9._-]`: tiktok.com/@nasa/video/73…, medium.com/@ana/7f3a…);
    /// 3. a parent segment, nearest first, with two or more words (one with a letter): the slug of
    ///    `amazon.com/Apple-MacBook-Air/dp/B08N5WRWNW` → `Apple MacBook Air · amazon.com`. A one-word parent is a
    ///    folder (`questions`, `status`, `articles`) and is never used;
    /// 4. an Amazon product (`amazon.<tld>` host, `/dp/<ASIN>`, `/gp/product/<ASIN>`, `/gp/aw/d/<ASIN>`) →
    ///    `Producto <ASIN>`.
    public static func readableTitle(_ url: String) -> String {
        guard let comps = URLComponents(string: url), let rawHost = comps.host, !rawHost.isEmpty else { return url }
        var host = rawHost.lowercased()
        if host.hasPrefix("www.") && host.count > 4 { host = String(host.dropFirst(4)) }
        let segments = comps.percentEncodedPath.split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
        func titled(_ text: String, capitalize: Bool) -> String {
            var text = text
            if capitalize, let first = text.first { text = first.uppercased() + text.dropFirst() }
            return (HTMLText.clean(text, max: HTMLMetadata.maxTitle - host.count - 3) ?? text) + " · " + host
        }
        if profileHosts.contains(host), let first = segments.first, !reservedProfileSegments.contains(first.lowercased()),
           isHandle(Substring(first)) {
            return titled("@" + first, capitalize: false)
        }
        if let last = segments.last, let words = slugWords(last, allowSingle: true) { return titled(words, capitalize: true) }
        if let handle = segments.first(where: { $0.hasPrefix("@") && isHandle($0.dropFirst()) }) {
            return titled(handle, capitalize: false)
        }
        for segment in segments.dropLast().reversed() {
            if let words = slugWords(segment, allowSingle: false) { return titled(words, capitalize: true) }
        }
        // An id at the end (`/questions/11227809`): the word before it plus the id.
        if segments.count >= 2, let last = segments.last, (1...12).contains(last.count), last.allSatisfy({ $0.isASCII && $0.isNumber }),
           let words = slugWords(segments[segments.count - 2], allowSingle: true) {
            return titled(words + " " + last, capitalize: true)
        }
        if let asin = amazonProductId(host: host, segments: segments) { return titled("Producto " + asin, capitalize: false) }
        return host
    }

    /// Title of a linked file from its name (last path segment, percent-decoded): with an extension in
    /// `strippedExtensions` the name is read as words like `readableTitle` does (`Fronalpstock_big.jpg` →
    /// `Fronalpstock big`; any words, digits allowed); other names are kept as they are (`archivo-final.zip`).
    /// Nil when the path has no segment.
    public static func fileTitle(_ url: String) -> String? {
        guard let path = URLComponents(string: url)?.percentEncodedPath, let raw = path.split(separator: "/").last else { return nil }
        let name = String(raw).removingPercentEncoding ?? String(raw)
        guard let dot = name.lastIndex(of: "."), strippedExtensions.contains(name[name.index(after: dot)...].lowercased()) else { return name }
        let words = name[..<dot].split(whereSeparator: { wordSeparators.contains($0) }).map(String.init)
        guard !words.isEmpty else { return name }
        var text = words.joined(separator: " ")
        if let first = text.first { text = first.uppercased() + text.dropFirst() }
        return text
    }

    /// Words of a path segment (extension dropped, split on `wordSeparators`) joined with spaces, when they read
    /// like a title: ≥ 2 words with a letter among them, or (`allowSingle`) one all-letter word of ≥ 4 letters;
    /// `genericSegments` never.
    static func slugWords(_ segment: String, allowSingle: Bool) -> String? {
        var segment = segment
        if let dot = segment.lastIndex(of: "."), strippedExtensions.contains(segment[segment.index(after: dot)...].lowercased()) {
            segment = String(segment[..<dot])
        }
        guard !genericSegments.contains(segment.lowercased()) else { return nil }
        let words = segment.split(whereSeparator: { wordSeparators.contains($0) }).map(String.init)
        if words.count >= 2 {
            return words.contains { $0.contains(where: \.isLetter) } ? words.joined(separator: " ") : nil
        }
        guard allowSingle, let w = words.first, w.count >= 4, w.allSatisfy(\.isLetter) else { return nil }
        return w
    }

    /// An account name: 1–64 characters of `[A-Za-z0-9._-]` with a letter or digit.
    static func isHandle(_ s: Substring) -> Bool {
        !s.isEmpty && s.count <= 64 && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-") }
            && s.contains { $0.isLetter || $0.isNumber }
    }

    /// ASIN of an Amazon product URL (`/dp/<ASIN>`, `/gp/product/<ASIN>`, `/gp/aw/d/<ASIN>`; 10 of `[A-Z0-9]`).
    static func amazonProductId(host: String, segments: [String]) -> String? {
        let labels = host.split(separator: ".")
        guard let i = labels.firstIndex(of: "amazon"), i < labels.count - 1 else { return nil }
        func asin(at k: Int) -> String? {
            guard k < segments.count else { return nil }
            let s = segments[k]
            return s.count == 10 && s.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) ? s : nil
        }
        for (k, s) in segments.enumerated() {
            if s == "dp", let a = asin(at: k + 1) { return a }
            if s == "product", k > 0, segments[k - 1] == "gp", let a = asin(at: k + 1) { return a }
            if s == "d", k > 1, segments[k - 1] == "aw", segments[k - 2] == "gp", let a = asin(at: k + 1) { return a }
        }
        return nil
    }
}

/// YouTube URL parsing.
public enum YouTube {
    /// Extracts the 11-char video id from youtube.com/watch?v=, youtu.be/, /shorts/, /embed/, /live/,
    /// /v/, m./music./www. hosts and youtube-nocookie.com. Returns nil for non-video URLs.
    public static func videoId(from raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.contains("://") { s = "https://" + s }
        guard let comps = URLComponents(string: s), let host = comps.host?.lowercased() else { return nil }
        let h = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        let path = comps.path.split(separator: "/").map(String.init)
        var candidate: String?
        if h == "youtu.be" {
            candidate = path.first
        } else if ["youtube.com", "m.youtube.com", "music.youtube.com", "youtube-nocookie.com", "gaming.youtube.com"].contains(h) {
            if path.first == "watch" || path.isEmpty {
                candidate = comps.queryItems?.first(where: { $0.name == "v" })?.value
            } else if ["shorts", "embed", "live", "v", "e"].contains(path[0]), path.count >= 2 {
                candidate = path[1]
            } else if path.first == "attribution_link", let u = comps.queryItems?.first(where: { $0.name == "u" })?.value {
                return videoId(from: "https://www.youtube.com" + u)
            }
        }
        guard let id = candidate, isValidId(id) else { return nil }
        return id
    }

    public static func isValidId(_ id: String) -> Bool {
        id.count == 11 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    public static func watchURL(_ id: String) -> String { "https://www.youtube.com/watch?v=\(id)" }
    /// Hosts whose page is a real watch page (a redirect elsewhere, e.g. `consent.youtube.com`, is not).
    public static func isWatchPageHost(_ host: String) -> Bool { ["youtube.com", "www.youtube.com", "m.youtube.com"].contains(host.lowercased()) }
    public static func embedURL(_ id: String) -> String { "https://www.youtube-nocookie.com/embed/\(id)" }
    /// `hqdefault.jpg` (480×360, always exists): the placeholder thumbnail and the preview fallback.
    public static func thumbnailURL(_ id: String) -> String { "https://i.ytimg.com/vi/\(id)/hqdefault.jpg" }
    /// Title of a video whose own title cannot be read (removed, private or invalid id): `Video de YouTube · <id>`.
    public static func derivedTitle(_ id: String) -> String { "Video de YouTube · \(id)" }
    /// `maxresdefault.jpg` (1280×720; missing for many videos, Shorts in particular).
    public static func maxResThumbnailURL(_ id: String) -> String { "https://i.ytimg.com/vi/\(id)/maxresdefault.jpg" }
    /// oEmbed endpoint for a video (title, `author_name` = channel).
    public static func oEmbedURL(_ id: String) -> String {
        "https://www.youtube.com/oembed?format=json&url=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3D\(id)"
    }
}

/// arXiv paper URLs (`/abs/<id>`, `/pdf/<id>[.pdf]`) on arxiv.org, www.arxiv.org and export.arxiv.org.
public enum ArXiv {
    /// Paper id with optional version: new style `2306.00001`, `2306.00001v2`, or old style `hep-th/9901001`,
    /// `math.GT/0309136v1`. Nil for other URLs.
    public static func paperId(from url: String) -> String? {
        guard let c = URLComponents(string: url), let host = c.host?.lowercased(),
              ["arxiv.org", "www.arxiv.org", "export.arxiv.org"].contains(host) else { return nil }
        let parts = c.path.split(separator: "/").map(String.init)
        guard parts.count >= 2, parts[0] == "abs" || parts[0] == "pdf" else { return nil }
        var id = parts.dropFirst().joined(separator: "/")
        if parts[0] == "pdf", id.lowercased().hasSuffix(".pdf") { id = String(id.dropLast(4)) }
        let newStyle = #"^[0-9]{4}\.[0-9]{4,5}(v[0-9]+)?$"#
        let oldStyle = #"^[a-z-]+(\.[A-Z]{2})?/[0-9]{7}(v[0-9]+)?$"#
        guard id.range(of: newStyle, options: .regularExpression) != nil || id.range(of: oldStyle, options: .regularExpression) != nil
        else { return nil }
        return id
    }

    /// True for `/pdf/` URLs.
    public static func isPDF(_ url: String) -> Bool { URLComponents(string: url)?.path.hasPrefix("/pdf/") ?? false }

    public static func absURL(_ id: String) -> String { "https://arxiv.org/abs/\(id)" }
    public static func pdfURL(_ id: String) -> String { "https://arxiv.org/pdf/\(id)" }

    /// `citation_author` values as a summary: `"Last, First"` becomes `"First Last"`; at most 5 names joined
    /// with `", "`, then `" et al."` when there are more. Nil for no authors.
    public static func authorsSummary(_ authors: [String]) -> String? {
        let names = authors.compactMap { raw -> String? in
            let a = HTMLText.collapse(raw)
            guard !a.isEmpty else { return nil }
            let parts = a.components(separatedBy: ", ")
            return parts.count == 2 ? "\(parts[1]) \(parts[0])" : a
        }
        guard !names.isEmpty else { return nil }
        return names.prefix(5).joined(separator: ", ") + (names.count > 5 ? " et al." : "")
    }
}

/// Metadata of a web page (the text part of a `LinkPreview`).
public struct LinkMetadata: Codable, Hashable, Sendable {
    public var url: String
    public var title: String?
    public var summary: String?
    public var imageURL: String?
    public var siteName: String?
    /// YouTube video id when the URL is a video.
    public var videoId: String?
    /// YouTube channel (oEmbed `author_name`).
    public var channel: String?
    /// Mime type of the page (`text/html`, `application/pdf`, …).
    public var contentType: String?

    public init(url: String, title: String? = nil, summary: String? = nil, imageURL: String? = nil,
                siteName: String? = nil, videoId: String? = nil, channel: String? = nil, contentType: String? = nil) {
        self.url = url; self.title = title; self.summary = summary; self.imageURL = imageURL
        self.siteName = siteName; self.videoId = videoId; self.channel = channel; self.contentType = contentType
    }

    /// Title, summary, image and site name of an HTML page (`HTMLMetadata.parse`; site name falls back to the
    /// host of `baseURL`).
    public static func parse(html: String, baseURL: URL?) -> LinkMetadata {
        let m = HTMLMetadata.parse(html: html, baseURL: baseURL?.absoluteString)
        return LinkMetadata(url: baseURL?.absoluteString ?? "", title: m.title, summary: m.summary, imageURL: m.imageURL,
                            siteName: m.siteName ?? baseURL?.host)
    }

    /// Decodes HTML entities (`HTMLText.decodeEntities`).
    public static func decodeEntities(_ s: String) -> String { HTMLText.decodeEntities(s) }
}

/// Process-wide network switch: `LIENZO_NO_NETWORK=1` (or `true`) turns off every request LienzoCore makes
/// (link metadata, image downloads), so tests and offline agents never reach the network.
/// `LIENZO_HTTP_FIXTURES=<dir>` replaces the network for link previews with recorded responses (see
/// `FixtureTransport`); it works even with `LIENZO_NO_NETWORK=1`, since it never leaves the machine.
public enum NetworkPolicy {
    /// False when `LIENZO_NO_NETWORK` is `1` / `true` (case-insensitive) in `environment`.
    public static func isEnabled(environment: [String: String]) -> Bool {
        let value = (environment["LIENZO_NO_NETWORK"] ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        return !(value == "1" || value == "true")
    }

    /// `isEnabled(environment:)` of this process.
    public static var isEnabled: Bool { isEnabled(environment: ProcessInfo.processInfo.environment) }

    /// Fixture directory from `LIENZO_HTTP_FIXTURES`, if set.
    public static func fixturesDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        guard let v = environment["LIENZO_HTTP_FIXTURES"], !v.isEmpty else { return nil }
        return URL(fileURLWithPath: (v as NSString).expandingTildeInPath, isDirectory: true)
    }

    /// Recording directory from `LIENZO_HTTP_RECORD`, if set (manual fixture capture with live network).
    public static func recordDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        guard let v = environment["LIENZO_HTTP_RECORD"], !v.isEmpty else { return nil }
        return URL(fileURLWithPath: (v as NSString).expandingTildeInPath, isDirectory: true)
    }
}

/// Former name of `LinkPreviewer` (`fetch` returns the text metadata only).
public typealias LinkMetadataFetcher = LinkPreviewer
