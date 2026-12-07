import Foundation
import LienzoCore

/// One rendered block of a note.
struct MarkdownBlock: Identifiable, Equatable {
    enum Kind: Equatable {
        case heading(level: Int)
        case paragraph
        case bullet(indent: Int)
        case ordered(indent: Int, number: String)
        case task(indent: Int, checked: Bool)
        case quote
        case code
        case rule
        /// One or more blank lines between blocks.
        case spacer
    }

    /// Index of the first source line (unique per note; used for checklist toggling).
    var line: Int
    var kind: Kind
    /// Raw markdown of the block's text (inline syntax not yet interpreted).
    var text: String

    var id: Int { line }
}

/// Small block-level markdown parser for note cards: headings, paragraphs (line breaks kept),
/// bullet / numbered lists, checklists (`- [ ]`, `- [x]`), quotes, fenced code and rules.
/// Inline syntax (bold, italic, code, links, `[[wiki links]]`) is rendered by `inline(_:)`.
enum MarkdownParser {
    static func parse(_ text: String) -> [MarkdownBlock] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [MarkdownBlock] = []
        var index = 0
        func append(_ block: MarkdownBlock) {
            if block.kind == .spacer, blocks.isEmpty || blocks.last?.kind == .spacer { return }
            blocks.append(block)
        }
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                var code: [String] = []
                let start = index
                index += 1
                while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    code.append(lines[index])
                    index += 1
                }
                index += 1 // closing fence (or end of text)
                append(MarkdownBlock(line: start, kind: .code, text: code.joined(separator: "\n")))
                continue
            }
            if trimmed.isEmpty {
                append(MarkdownBlock(line: index, kind: .spacer, text: ""))
                index += 1
                continue
            }
            if let block = listItem(line, at: index) ?? heading(trimmed, at: index) ?? rule(trimmed, at: index) {
                append(block)
                index += 1
                continue
            }
            if trimmed.hasPrefix(">") {
                var quote: [String] = []
                let start = index
                while index < lines.count {
                    let t = lines[index].trimmingCharacters(in: .whitespaces)
                    guard t.hasPrefix(">") else { break }
                    quote.append(String(t.dropFirst()).trimmingCharacters(in: .whitespaces))
                    index += 1
                }
                append(MarkdownBlock(line: start, kind: .quote, text: quote.joined(separator: "\n")))
                continue
            }
            // Paragraph: consecutive plain lines, line breaks preserved.
            var paragraph: [String] = []
            let start = index
            while index < lines.count {
                let l = lines[index]
                let t = l.trimmingCharacters(in: .whitespaces)
                if t.isEmpty || t.hasPrefix("```") || t.hasPrefix(">") { break }
                if !paragraph.isEmpty, listItem(l, at: index) != nil || heading(t, at: index) != nil || rule(t, at: index) != nil { break }
                paragraph.append(l)
                index += 1
            }
            append(MarkdownBlock(line: start, kind: .paragraph, text: paragraph.joined(separator: "\n")))
        }
        if blocks.last?.kind == .spacer { blocks.removeLast() }
        return blocks
    }

    private static func indentLevel(_ line: String) -> Int {
        var spaces = 0
        for c in line {
            if c == " " { spaces += 1 } else if c == "\t" { spaces += 2 } else { break }
        }
        return spaces / 2
    }

    private static func listItem(_ line: String, at index: Int) -> MarkdownBlock? {
        let indent = indentLevel(line)
        let body = line.drop(while: { $0 == " " || $0 == "\t" })
        guard let first = body.first else { return nil }
        if first == "-" || first == "*" || first == "+" {
            let rest = body.dropFirst()
            guard rest.first == " " else { return nil }
            let content = rest.dropFirst()
            if content.count >= 3, content.hasPrefix("["), content.dropFirst(2).first == "]" {
                let mark = content[content.index(after: content.startIndex)]
                if mark == " " || mark == "x" || mark == "X" {
                    let after = content.dropFirst(3)
                    if after.isEmpty || after.first == " " {
                        return MarkdownBlock(line: index, kind: .task(indent: indent, checked: mark != " "),
                                             text: String(after.drop(while: { $0 == " " })))
                    }
                }
            }
            return MarkdownBlock(line: index, kind: .bullet(indent: indent), text: String(content))
        }
        if first.isNumber {
            let digits = body.prefix(while: { $0.isNumber })
            let rest = body.dropFirst(digits.count)
            guard digits.count <= 9, let marker = rest.first, marker == "." || marker == ")",
                  rest.dropFirst().first == " " else { return nil }
            return MarkdownBlock(line: index, kind: .ordered(indent: indent, number: String(digits) + "."),
                                 text: String(rest.dropFirst(2)))
        }
        return nil
    }

    private static func heading(_ trimmed: String, at index: Int) -> MarkdownBlock? {
        guard trimmed.hasPrefix("#") else { return nil }
        let hashes = trimmed.prefix(while: { $0 == "#" })
        guard hashes.count <= 6 else { return nil }
        let rest = trimmed.dropFirst(hashes.count)
        guard rest.first == " " else { return nil }
        return MarkdownBlock(line: index, kind: .heading(level: hashes.count), text: rest.trimmingCharacters(in: .whitespaces))
    }

    private static func rule(_ trimmed: String, at index: Int) -> MarkdownBlock? {
        let compact = trimmed.replacingOccurrences(of: " ", with: "")
        guard compact.count >= 3, let c = compact.first, c == "-" || c == "*" || c == "_",
              compact.allSatisfy({ $0 == c }) else { return nil }
        return MarkdownBlock(line: index, kind: .rule, text: "")
    }

    /// Toggles the checkbox of a checklist line (`- [ ]` ⇄ `- [x]`); nil if it is not a task line.
    static func toggleTask(in line: String) -> String? {
        guard let block = listItem(line, at: 0), case .task(_, let checked) = block.kind,
              let open = line.firstIndex(of: "[") else { return nil }
        let markIndex = line.index(after: open)
        var result = line
        result.replaceSubrange(markIndex...markIndex, with: checked ? " " : "x")
        return result
    }

    // MARK: Inline

    /// Renders inline markdown. `[[Board]]`, `[[Board#Card]]` and `[[Board|alias]]` become links
    /// with the `lienzo-wiki:` scheme; bare web URLs are linked too.
    static func inline(_ source: String) -> AttributedString {
        let markdown = replacingWikiLinks(in: source)
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false,
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible)
        var result = (try? AttributedString(markdown: markdown, options: options)) ?? AttributedString(source)
        linkBareURLs(in: &result)
        return result
    }

    private static func replacingWikiLinks(in text: String) -> String {
        let links = MarkdownText.wikiLinks(in: text)
        guard !links.isEmpty else { return text }
        var result = ""
        var cursor = text.startIndex
        for link in links {
            result += text[cursor..<link.range.lowerBound]
            let target = link.card.map { "\(link.board)#\($0)" } ?? link.board
            let display = link.alias ?? (link.card.map { "\(link.board) › \($0)" } ?? link.board)
            if let url = WikiLinkURL.url(for: target) {
                let escaped = display.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
                result += "[\(escaped)](\(url.absoluteString))"
            } else {
                result += text[link.range]
            }
            cursor = link.range.upperBound
        }
        result += text[cursor...]
        return result
    }

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    private static func linkBareURLs(in string: inout AttributedString) {
        let plain = String(string.characters)
        guard plain.contains("http") || plain.contains("www."), let detector else { return }
        let ns = plain as NSString
        for match in detector.matches(in: plain, range: NSRange(location: 0, length: ns.length)) {
            guard let url = match.url, let range = Range(match.range, in: plain),
                  let lower = AttributedString.Index(range.lowerBound, within: string),
                  let upper = AttributedString.Index(range.upperBound, within: string) else { continue }
            let attributed = lower..<upper
            if string[attributed].runs.contains(where: { $0.link != nil }) { continue }
            string[attributed].link = url
        }
    }
}
