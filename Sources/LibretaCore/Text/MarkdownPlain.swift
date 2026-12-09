import Foundation

/// Markdown → plain text for the search index (docs/SPEC.md "Text, Markdown, Math": Markdown stripped, TeX kept).
/// Pinned by `conformance/pure/markdown_plain.json`; the Kotlin core implements the same rules:
///
/// 1. `\r\n` and `\r` become `\n`.
/// 2. Math spans are kept verbatim without their delimiters: `$$…$$` (may span lines), then `$…$` on one line whose
///    content does not start or end with a space. `\$` is a literal dollar.
/// 3. Fenced code blocks (``` or ~~~ lines): fence lines dropped, content kept verbatim.
/// 4. Other lines: table separator rows and thematic breaks (`---`, `***`, `___`) are dropped; leading `>` quotes,
///    `#`…`######` heading marks (and closing `#`s), list markers (`-`, `*`, `+`, `1.`, `1)`) and task boxes
///    (`[ ]`, `[x]`) are removed; inline: `![alt](url)` → `alt`, `[text](url)` → `text`, `<scheme://…>` → the URL,
///    `**`, `__`, `~~`, `*`, backticks removed, `_` removed when it touches a non-word character or the line edge,
///    table pipes `|` become spaces, backslash escapes keep the escaped character; spaces collapsed, lines trimmed.
/// 5. Empty lines collapse (at most one in a row); the result is trimmed.
///
/// Every step is linear in the input (the search index is rebuilt inside write transactions, for texts up to
/// `maxTextBytes`): brackets are matched once with a stack, the next `)`, `>`, `$` and `$$` come from precomputed
/// tables, and link texts are walked in place instead of recursively. Links nest at most `maxLinkDepth` deep; a
/// deeper `[text](url)` is literal text. A backslash escapes the character after it when it follows an odd run of
/// backslashes (both for brackets and for `$`).
public enum MarkdownPlain {
    /// Deepest link text (`[…](…)` inside link texts) treated as a link; deeper ones stay literal.
    public static let maxLinkDepth = 32

    public static func plainText(_ markdown: String) -> String {
        let text = markdown.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var maths: [String] = []
        let protected = extractMath(text, into: &maths)
        var out: [String] = []
        var inFence = false
        var fenceMarker = ""
        for rawLine in protected.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let marker = String(trimmed.prefix(3))
                if !inFence { inFence = true; fenceMarker = marker; continue }
                if marker == fenceMarker { inFence = false; continue }
            }
            if inFence { out.append(line); continue }
            if isTableSeparator(trimmed) || isThematicBreak(trimmed) { continue }
            out.append(inline(stripBlockPrefixes(trimmed)))
        }
        var lines: [String] = []
        for l in out.map({ restoreMath($0, maths) }) {
            let t = collapseSpaces(l)
            if t.isEmpty, lines.last?.isEmpty ?? true { continue }
            lines.append(t)
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    // MARK: Math protection

    static let mathOpen: Character = "\u{E000}"
    static let mathClose: Character = "\u{E001}"

    /// `escaped[k]`: character `k` follows an odd run of backslashes (a scanner that skips `\x` pairs never lands on
    /// it, wherever it starts, as long as it starts after a non-backslash).
    static func escapedFlags(_ chars: [Character]) -> [Bool] {
        var escaped = [Bool](repeating: false, count: chars.count)
        var run = 0
        for k in chars.indices {
            escaped[k] = run % 2 == 1
            run = chars[k] == "\\" ? run + 1 : 0
        }
        return escaped
    }

    static func extractMath(_ text: String, into maths: inout [String]) -> String {
        let chars = Array(text)
        let n = chars.count
        let escaped = escapedFlags(chars)
        // nextDisplay[k]: first unescaped `$$` at or after k; nextInline[k]: first unescaped `$` or newline.
        var nextDisplay = [Int](repeating: n, count: n + 3)
        var nextInline = [Int](repeating: n, count: n + 3)
        if n > 0 {
            for k in stride(from: n - 1, through: 0, by: -1) {
                let live = !escaped[k]
                nextDisplay[k] = live && chars[k] == "$" && k + 1 < n && chars[k + 1] == "$" ? k : nextDisplay[k + 1]
                nextInline[k] = live && (chars[k] == "$" || chars[k] == "\n") ? k : nextInline[k + 1]
            }
        }
        var out = ""
        var i = 0
        func placeholder(_ tex: String) -> String {
            maths.append(tex)
            return "\(mathOpen)\(maths.count - 1)\(mathClose)"
        }
        while i < n {
            let c = chars[i]
            if c == "\\", i + 1 < n, chars[i + 1] == "$" {
                out += "\\$"; i += 2; continue
            }
            if c == "$", i + 1 < n, chars[i + 1] == "$" {
                // Display math: up to the next unescaped `$$`.
                let found = nextDisplay[i + 2]
                if found < n {
                    let tex = String(chars[(i + 2)..<found]).trimmingCharacters(in: .whitespacesAndNewlines)
                    out += placeholder(tex)
                    i = found + 2
                    continue
                }
                out += "$$"; i += 2; continue
            }
            if c == "$" {
                let found = nextInline[i + 1]
                if found < n, chars[found] == "$", found > i + 1, !chars[i + 1].isWhitespace,
                   !chars[found - 1].isWhitespace {
                    out += placeholder(String(chars[(i + 1)..<found]))
                    i = found + 1
                    continue
                }
            }
            out.append(c)
            i += 1
        }
        return out
    }

    /// Puts the math back: `open digits close` with a known index becomes the TeX; any other `open` is dropped.
    static func restoreMath(_ line: String, _ maths: [String]) -> String {
        guard line.contains(mathOpen) else { return line }
        let chars = Array(line)
        var out = ""
        var i = 0
        while i < chars.count {
            guard chars[i] == mathOpen else { out.append(chars[i]); i += 1; continue }
            var j = i + 1
            var value = 0
            while j < chars.count, let d = chars[j].asciiValue, d >= 48, d <= 57 {
                value = min(value * 10 + Int(d - 48), Int(Int32.max))
                j += 1
            }
            if j > i + 1, j < chars.count, chars[j] == mathClose, value < maths.count {
                out += maths[value]
                i = j + 1
            } else {
                i += 1
            }
        }
        return out
    }

    // MARK: Block level

    static func isTableSeparator(_ t: String) -> Bool {
        guard t.contains("-"), t.contains("|") || t.hasPrefix(":") || t.hasPrefix("-") else { return false }
        let cells = t.split(separator: "|", omittingEmptySubsequences: true)
        guard !cells.isEmpty, t.contains("|") else { return false }
        return cells.allSatisfy { cell in
            let c = cell.trimmingCharacters(in: .whitespaces)
            guard c.count >= 3 else { return false }
            var body = Substring(c)
            if body.first == ":" { body = body.dropFirst() }
            if body.last == ":" { body = body.dropLast() }
            return !body.isEmpty && body.allSatisfy { $0 == "-" }
        }
    }

    static func isThematicBreak(_ t: String) -> Bool {
        let compact = t.filter { $0 != " " }
        guard compact.count >= 3, let f = compact.first, "-*_".contains(f) else { return false }
        return compact.allSatisfy { $0 == f }
    }

    static func stripBlockPrefixes(_ line: String) -> String {
        var s = Substring(line)
        // Quotes.
        while s.first == ">" { s = s.dropFirst().drop(while: { $0 == " " }) }
        // Headings.
        let hashes = s.prefix(while: { $0 == "#" }).count
        if (1...6).contains(hashes), s.count == hashes || s.dropFirst(hashes).first == " " {
            s = s.dropFirst(hashes).drop(while: { $0 == " " })
            var t = String(s)
            while t.hasSuffix("#") { t.removeLast() }
            s = Substring(t.trimmingCharacters(in: .whitespaces))
        }
        // List markers.
        if let f = s.first, "-*+".contains(f), s.dropFirst().first == " " {
            s = s.dropFirst(2).drop(while: { $0 == " " })
        } else {
            let digits = s.prefix(while: { $0.isASCII && $0.isNumber })
            if !digits.isEmpty, digits.count <= 9 {
                let rest = s.dropFirst(digits.count)
                if let m = rest.first, m == "." || m == ")", rest.dropFirst().first == " " || rest.count == 1 {
                    s = rest.dropFirst().drop(while: { $0 == " " })
                }
            }
        }
        // Task boxes.
        for box in ["[ ] ", "[x] ", "[X] "] where s.hasPrefix(box) {
            s = s.dropFirst(box.count)
            break
        }
        return String(s)
    }

    // MARK: Inline

    /// CommonMark's escapable characters.
    static let asciiPunctuation = Set("!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~")

    static func inline(_ line: String) -> String {
        let chars = Array(line)
        let n = chars.count
        let escaped = escapedFlags(chars)
        // match[k]: the `]` closing the unescaped `[` at k (-1 when none).
        var match = [Int](repeating: -1, count: n)
        var opens: [Int] = []
        for k in chars.indices where !escaped[k] {
            if chars[k] == "[" {
                opens.append(k)
            } else if chars[k] == "]", let open = opens.popLast() {
                match[open] = k
            }
        }
        // First `)`, `>`, space and `://` at or after k.
        var nextParen = [Int](repeating: n, count: n + 2)
        var nextAngle = [Int](repeating: n, count: n + 2)
        var nextSpace = [Int](repeating: n, count: n + 2)
        var nextScheme = [Int](repeating: n, count: n + 2)
        if n > 0 {
            for k in stride(from: n - 1, through: 0, by: -1) {
                nextParen[k] = chars[k] == ")" ? k : nextParen[k + 1]
                nextAngle[k] = chars[k] == ">" ? k : nextAngle[k + 1]
                nextSpace[k] = chars[k] == " " ? k : nextSpace[k + 1]
                let scheme = k + 2 < n && chars[k] == ":" && chars[k + 1] == "/" && chars[k + 2] == "/"
                nextScheme[k] = scheme ? k : nextScheme[k + 1]
            }
        }
        let mailto = Array("mailto:")
        var out = ""
        // The link texts being walked: each frame keeps the enclosing range and where to resume after the link.
        var frames: [(lo: Int, hi: Int, resume: Int)] = []
        var lo = 0
        var hi = n
        var i = 0
        func isWord(_ c: Character?) -> Bool {
            guard let c else { return false }
            return c.isLetter || c.isNumber
        }
        /// `[text](url)` starting at `start` (the `[`) within the current range: the text's end (its `]`) and the
        /// index after `)`.
        func linkAt(_ start: Int) -> (textEnd: Int, end: Int)? {
            guard frames.count < maxLinkDepth else { return nil }
            let j = match[start]
            guard j > start, j + 1 < hi, chars[j + 1] == "(" else { return nil }
            let close = nextParen[j + 2]
            guard close < hi else { return nil }
            return (j, close + 1)
        }
        while true {
            if i >= hi {
                guard let frame = frames.popLast() else { break }
                (lo, hi, i) = frame
                continue
            }
            let c = chars[i]
            if c == "\\", i + 1 < hi, asciiPunctuation.contains(chars[i + 1]) {
                out.append(chars[i + 1]); i += 2; continue
            }
            if c == "!", i + 1 < hi, chars[i + 1] == "[", let link = linkAt(i + 1) {
                frames.append((lo, hi, link.end))
                (lo, hi, i) = (i + 2, link.textEnd, i + 2)
                continue
            }
            if c == "[", let link = linkAt(i) {
                frames.append((lo, hi, link.end))
                (lo, hi, i) = (i + 1, link.textEnd, i + 1)
                continue
            }
            if c == "<", nextAngle[i + 1] < hi {
                let close = nextAngle[i + 1]
                let scheme = nextScheme[i + 1] + 3 <= close
                let isMail = close - (i + 1) >= mailto.count && Array(chars[(i + 1)..<(i + 1 + mailto.count)]) == mailto
                if scheme || isMail, nextSpace[i + 1] >= close {
                    out += String(chars[(i + 1)..<close]); i = close + 1; continue
                }
            }
            if c == "*" || c == "`" { i += 1; continue }
            if c == "~", i + 1 < hi, chars[i + 1] == "~" { i += 2; continue }
            if c == "_" {
                let prev: Character? = i > lo ? chars[i - 1] : nil
                let next: Character? = i + 1 < hi ? chars[i + 1] : nil
                if !(isWord(prev) && isWord(next)) { i += 1; continue }
            }
            if c == "|" { out.append(" "); i += 1; continue }
            out.append(c)
            i += 1
        }
        return out
    }

    static func collapseSpaces(_ s: String) -> String {
        var out = ""
        var lastSpace = false
        for c in s {
            if c == " " || c == "\t" {
                if !lastSpace { out.append(" ") }
                lastSpace = true
            } else {
                out.append(c)
                lastSpace = false
            }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }
}
