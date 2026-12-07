import Foundation

/// A `[[wiki link]]` found in note text.
public struct WikiLink: Hashable, Sendable {
    /// Board part (title, path or id), trimmed.
    public var board: String
    /// Card part after `#` (title or id), trimmed; nil when absent.
    public var card: String?
    /// Display alias after `|`, if any.
    public var alias: String?
    /// Range of the whole `[[...]]` in the source string.
    public var range: Range<String.Index>

    public init(board: String, card: String?, alias: String?, range: Range<String.Index>) {
        self.board = board; self.card = card; self.alias = alias; self.range = range
    }
}

/// Markdown helpers shared by titles, wiki links and search indexing.
public enum MarkdownText {
    /// Parses `[[Board]]`, `[[Board#Card]]`, `[[Board|alias]]`, `[[Board#Card|alias]]`.
    public static func wikiLinks(in text: String) -> [WikiLink] {
        var result: [WikiLink] = []
        var searchStart = text.startIndex
        while let open = text.range(of: "[[", range: searchStart..<text.endIndex) {
            guard let close = text.range(of: "]]", range: open.upperBound..<text.endIndex) else { break }
            var inner = String(text[open.upperBound..<close.lowerBound])
            // A nested "[[" means the first opener was unterminated: restart from the inner one.
            if let nested = inner.range(of: "[[") {
                searchStart = text.index(open.upperBound, offsetBy: inner.distance(from: inner.startIndex, to: nested.lowerBound))
                continue
            }
            searchStart = close.upperBound
            if containsLineBreak(inner) { continue }
            var alias: String?
            if let bar = inner.firstIndex(of: "|") {
                alias = String(inner[inner.index(after: bar)...]).trimmingCharacters(in: .whitespaces)
                inner = String(inner[..<bar])
            }
            var board = inner
            var card: String?
            if let hash = inner.firstIndex(of: "#") {
                board = String(inner[..<hash])
                card = String(inner[inner.index(after: hash)...]).trimmingCharacters(in: .whitespaces)
                if card?.isEmpty == true { card = nil }
            }
            board = board.trimmingCharacters(in: .whitespaces)
            guard !board.isEmpty else { continue }
            result.append(WikiLink(board: board, card: card, alias: alias?.isEmpty == true ? nil : alias,
                                   range: open.lowerBound..<close.upperBound))
        }
        return result
    }

    private static let deepLinkRegex = try! NSRegularExpression(pattern: "lienzo://b/([a-z0-9]+)(?:#([a-z0-9]+))?", options: [.caseInsensitive])

    /// Finds `lienzo://b/<id>[#<item>]` deep links in text.
    public static func deepLinks(in text: String) -> [(boardId: String, itemId: String?)] {
        guard text.contains("lienzo://") else { return [] }
        let regex = deepLinkRegex
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { m in
            let b = ns.substring(with: m.range(at: 1))
            let i = m.range(at: 2).location != NSNotFound ? ns.substring(with: m.range(at: 2)) : nil
            return (b, i)
        }
    }

    /// `text` with Windows (`\r\n`) and old Mac (`\r`) line endings turned into `\n`. Swift treats `\r\n`
    /// as ONE Character, so splitting on `"\n"` would never split CRLF text: every line-based helper
    /// (titles, heights, outlines, wiki links) normalizes first.
    public static func normalizeLineEndings(_ text: String) -> String {
        guard text.utf8.contains(13) else { return text }
        return text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    /// True when `text` contains a line break (`\n` or `\r`, also inside a `\r\n` Character).
    public static func containsLineBreak(_ text: some StringProtocol) -> Bool {
        text.utf8.contains { $0 == 10 || $0 == 13 }
    }

    /// Lines of `text` after `normalizeLineEndings`.
    public static func lines(_ text: String, omittingEmpty: Bool = false) -> [Substring] {
        normalizeLineEndings(text).split(separator: "\n", omittingEmptySubsequences: omittingEmpty)
    }

    /// First non-empty line of markdown, stripped of markup, truncated to `maxLength` characters.
    public static func firstLineTitle(_ text: String, maxLength: Int = 80) -> String? {
        for raw in lines(text, omittingEmpty: true) {
            let s = strip(String(raw))
            if !s.isEmpty {
                if s.count > maxLength { return String(s.prefix(maxLength - 1)) + "…" }
                return s
            }
        }
        return nil
    }

    private static let leadingMarkers = try! NSRegularExpression(pattern: #"^(?:#{1,6}\s+|>\s*|[-*+]\s+(?:\[[ xX]\]\s+)?|\d+[.)]\s+|\[[ xX]\]\s+)+"#)
    private static let inlineRules: [(NSRegularExpression, String)] = [
        // Images ![alt](url) -> alt, links [text](url) -> text, wiki [[a|b]] -> b, [[a]] -> a.
        (try! NSRegularExpression(pattern: #"!\[([^\]]*)\]\([^)]*\)"#), "$1"),
        (try! NSRegularExpression(pattern: #"\[([^\]]+)\]\([^)]*\)"#), "$1"),
        (try! NSRegularExpression(pattern: #"\[\[([^\]|]+)\|([^\]]+)\]\]"#), "$2"),
        (try! NSRegularExpression(pattern: #"\[\[([^\]]+)\]\]"#), "$1"),
        // Emphasis / code / strikethrough markers.
        (try! NSRegularExpression(pattern: #"(\*\*|__|~~|`)"#), ""),
        (try! NSRegularExpression(pattern: #"(^|[^\w])[*_]([^*_]+)[*_](?=$|[^\w])"#), "$1$2"),
    ]

    /// Removes inline/leading markdown syntax from one line.
    public static func strip(_ line: String) -> String {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.isEmpty { return s }
        s = leadingMarkers.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
        // Fast path: nothing inline to strip.
        guard s.contains(where: { "[*_`~!".contains($0) }) else { return s.trimmingCharacters(in: .whitespaces) }
        for (re, template) in inlineRules {
            s = re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// Collapses whitespace and truncates for snippets.
    public static func snippet(_ text: String, maxLength: Int = 120) -> String {
        let collapsed = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        if collapsed.count <= maxLength { return collapsed }
        return String(collapsed.prefix(maxLength - 1)) + "…"
    }
}
