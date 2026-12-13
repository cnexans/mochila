import Foundation
import LibretaCore

/// An EPUB text position: element path from `<body>` and UTF-16 offset into its `textContent` (D26).
public struct EPUBPoint: Hashable, Sendable {
    public var path: [Int]
    public var offset: Int

    public init(path: [Int], offset: Int) { self.path = path; self.offset = offset }

    public var json: JSONValue { .object(["path": .array(path.map(JSONValue.int)), "offset": .int(offset)]) }

    init(json: JSONValue, context: String) throws {
        let f = try JSONFields(json, context)
        path = try f.intArray("path", in: 0...1_000_000, maxCount: Locator.maxPathDepth)
        offset = try f.int("offset", in: 0...Int(Int32.max))
    }
}

/// `highlights.anchor_json` (docs/SPEC.md «Data model» Text highlights): offsets + quote + geometry.
public enum HighlightAnchor: Hashable, Sendable {
    /// `{"kind":"pdf","page","start","end","exact","prefix","suffix","quads":[[8 numbers]…]}`.
    case pdfText(page: Int, start: Int, end: Int, exact: String, prefix: String, suffix: String, quads: [[Double]])
    /// `{"kind":"pdf-rect","page","rect":[x,y,w,h]}` (pages without text).
    case pdfRect(page: Int, rect: [Double])
    /// `{"kind":"epub","spine","start":{path,offset},"end":{…},"exact","prefix","suffix"}`.
    case epub(spine: Int, start: EPUBPoint, end: EPUBPoint, exact: String, prefix: String, suffix: String)

    /// Longest highlighted text (D32).
    public static let maxText = 4000
    /// Longest prefix / suffix kept.
    public static let maxContext = 32

    public init(json: JSONValue) throws {
        let f = try JSONFields(json, "resaltado")
        func quote(_ k: String, _ max: Int) throws -> String {
            let s = try f.string(k)
            guard s.unicodeScalars.count <= max else { throw f.fail(k, "es demasiado largo") }
            return s
        }
        switch try f.string("kind") {
        case "pdf":
            let start = try f.int("start", in: 0...Int(Int32.max)), end = try f.int("end", in: 0...Int(Int32.max))
            guard end > start else { throw f.fail("end", "debe ser mayor que start") }
            let quads = try f.array("quads").map { q -> [Double] in
                guard let a = q.arrayValue, a.count == 8 else { throw f.fail("quads", "debe tener 8 números por cuadrilátero") }
                return try a.map { v in
                    guard let d = v.doubleValue, d.isFinite, abs(d) <= Limits.maxCoordinate else { throw f.fail("quads", "fuera de rango") }
                    return d
                }
            }
            guard quads.count <= 1000 else { throw f.fail("quads", "tiene demasiados cuadriláteros") }
            self = .pdfText(page: try f.int("page", in: 1...10_000), start: start, end: end, exact: try quote("exact", Self.maxText),
                            prefix: try quote("prefix", Self.maxContext), suffix: try quote("suffix", Self.maxContext), quads: quads)
        case "pdf-rect":
            let r = try f.array("rect").map { v -> Double in
                guard let d = v.doubleValue, d.isFinite, abs(d) <= Limits.maxCoordinate else { throw f.fail("rect", "fuera de rango") }
                return d
            }
            guard r.count == 4, r[2] > 0, r[3] > 0 else { throw f.fail("rect", "debe ser [x, y, ancho, alto]") }
            self = .pdfRect(page: try f.int("page", in: 1...10_000), rect: r)
        case "epub":
            let start = try EPUBPoint(json: f.value("start") ?? .null, context: "resaltado.start")
            let end = try EPUBPoint(json: f.value("end") ?? .null, context: "resaltado.end")
            self = .epub(spine: try f.int("spine", in: 0...100_000), start: start, end: end, exact: try quote("exact", Self.maxText),
                         prefix: try quote("prefix", Self.maxContext), suffix: try quote("suffix", Self.maxContext))
        default:
            throw f.fail("kind", "debe ser «pdf», «pdf-rect» o «epub»")
        }
    }

    public var json: JSONValue {
        switch self {
        case let .pdfText(page, start, end, exact, prefix, suffix, quads):
            return .object(["kind": .string("pdf"), "page": .int(page), "start": .int(start), "end": .int(end), "exact": .string(exact),
                            "prefix": .string(prefix), "suffix": .string(suffix),
                            "quads": .array(quads.map { .array($0.map { .number(round2($0)) }) })])
        case let .pdfRect(page, rect):
            return .object(["kind": .string("pdf-rect"), "page": .int(page), "rect": .array(rect.map { .number(round2($0)) })])
        case let .epub(spine, start, end, exact, prefix, suffix):
            return .object(["kind": .string("epub"), "spine": .int(spine), "start": start.json, "end": end.json,
                            "exact": .string(exact), "prefix": .string(prefix), "suffix": .string(suffix)])
        }
    }

    /// PDF page (1-based), nil for EPUB.
    public var page: Int? {
        switch self {
        case .pdfText(let p, _, _, _, _, _, _), .pdfRect(let p, _): return p
        case .epub: return nil
        }
    }

    /// Re-anchoring on load against the page's current text (docs/SPEC.md «Data model» Text highlights): offsets
    /// whose text equals `exact` win (unchanged); else, among the occurrences of `exact` in the text, the one whose
    /// surroundings match `prefix` / `suffix` best (common UTF-16 units: the end of the text before it with the end of
    /// `prefix`, plus the start of the text after it with the start of `suffix`) when it is the only best one (the
    /// row should be updated: `changed`); else the stored anchor as is (its quads are drawn). Quads are kept: use
    /// `reanchored(in:)` with the positioned text to recompute them. Rectangles and EPUB anchors are returned as they
    /// are (EPUB: `reanchored(in: SanitizedDocument)`).
    public func reanchored(pageText: String) -> (anchor: HighlightAnchor, changed: Bool) {
        guard case let .pdfText(page, start, end, exact, prefix, suffix, quads) = self else { return (self, false) }
        guard let r = Self.relocate(text: pageText, start: start, end: end, exact: exact, prefix: prefix, suffix: suffix) else {
            return (self, false)
        }
        return (.pdfText(page: page, start: r.lowerBound, end: r.upperBound, exact: exact, prefix: prefix, suffix: suffix, quads: quads), true)
    }

    /// `reanchored(pageText:)` with the page's positioned text: a moved highlight also gets the quads of its new
    /// range (`TextSelection.lineQuads`).
    public func reanchored(in text: PositionedText) -> (anchor: HighlightAnchor, changed: Bool) {
        let (a, changed) = reanchored(pageText: text.text)
        guard changed, case let .pdfText(page, start, end, exact, prefix, suffix, _) = a else { return (a, changed) }
        return (.pdfText(page: page, start: start, end: end, exact: exact, prefix: prefix, suffix: suffix,
                         quads: TextSelection.lineQuads(in: text, range: start..<end)), true)
    }

    /// The new range of a quote, or nil when the stored offsets still hold or no unique best occurrence exists.
    static func relocate(text: String, start: Int, end: Int, exact: String, prefix: String, suffix: String) -> Range<Int>? {
        let units = Array(text.utf16), ex = Array(exact.utf16)
        guard !ex.isEmpty else { return nil }
        if start >= 0, end <= units.count, start < end, Array(units[start..<end]) == ex { return nil }
        let pre = Array(prefix.utf16), suf = Array(suffix.utf16)
        var best = -1, bestAt: [Int] = []
        var k = 0
        while k + ex.count <= units.count {
            if units[k] == ex[0], Array(units[k..<k + ex.count]) == ex {
                var a = 0
                while a < pre.count, a < k, units[k - 1 - a] == pre[pre.count - 1 - a] { a += 1 }
                var b = 0
                let after = k + ex.count
                while b < suf.count, after + b < units.count, units[after + b] == suf[b] { b += 1 }
                let score = a + b
                if score > best { best = score; bestAt = [k] } else if score == best { bestAt.append(k) }
            }
            k += 1
        }
        guard bestAt.count == 1 else { return nil }
        return bestAt[0]..<(bestAt[0] + ex.count)
    }

    /// Up to `maxContext` scalars before / after a UTF-16 range.
    static func context(_ text: String, _ r: Range<Int>) -> (prefix: String, suffix: String) {
        let u = Array(text.utf16)
        let before = String(decoding: u[0..<max(0, min(r.lowerBound, u.count))], as: UTF16.self)
        let after = String(decoding: u[min(u.count, r.upperBound)...], as: UTF16.self)
        var p = String.UnicodeScalarView(), s = String.UnicodeScalarView()
        p.append(contentsOf: before.unicodeScalars.suffix(maxContext))
        s.append(contentsOf: after.unicodeScalars.prefix(maxContext))
        return (String(p), String(s))
    }

    /// A text highlight of `range` (UTF-16 offsets of the positioned text) on PDF page `page`: the quote, its context
    /// and one quad per line. nil for an empty range.
    public static func pdf(page: Int, text: PositionedText, range: Range<Int>) -> HighlightAnchor? {
        let units = text.text.utf16.count
        let r = max(0, range.lowerBound)..<min(units, range.upperBound)
        guard !r.isEmpty else { return nil }
        let exact = TextSelection.substring(text.text, r)
        let (p, s) = context(text.text, r)
        return .pdfText(page: page, start: r.lowerBound, end: r.upperBound, exact: exact, prefix: p, suffix: s,
                        quads: TextSelection.lineQuads(in: text, range: r))
    }
}

extension HighlightAnchor {
    /// A text highlight of the body range `range` (UTF-16 offsets of `document.textMap.text`) of spine item `spine`:
    /// the quote, its context and the D26 points (start: the deepest element containing the first unit; end: the
    /// deepest element containing the last one). nil for an empty range.
    public static func epub(spine: Int, document: SanitizedDocument, range: Range<Int>) -> HighlightAnchor? {
        let text = document.textMap.text
        let r = max(0, range.lowerBound)..<min(text.utf16.count, range.upperBound)
        guard !r.isEmpty else { return nil }
        let (p, s) = context(text, r)
        return .epub(spine: spine, start: document.textMap.point(atOffset: r.lowerBound),
                     end: document.textMap.point(atOffset: r.upperBound, end: true),
                     exact: TextSelection.substring(text, r), prefix: p, suffix: s)
    }

    /// EPUB re-anchoring (D26): the stored points when they resolve and the text between them equals `exact`; else the
    /// unique best quote occurrence in the item's body text (as PDF, `changed`); else the anchor as it is.
    public func reanchored(in document: SanitizedDocument) -> (anchor: HighlightAnchor, changed: Bool) {
        guard case let .epub(spine, start, end, exact, prefix, suffix) = self else { return (self, false) }
        let map = document.textMap
        let a = map.offset(of: start) ?? -1, b = map.offset(of: end) ?? -1
        guard let r = Self.relocate(text: map.text, start: a, end: b, exact: exact, prefix: prefix, suffix: suffix) else {
            return (self, false)
        }
        return (.epub(spine: spine, start: map.point(atOffset: r.lowerBound), end: map.point(atOffset: r.upperBound, end: true),
                      exact: exact, prefix: prefix, suffix: suffix), true)
    }

    /// The body range of an EPUB anchor in a document (after re-anchoring), nil when its points do not resolve.
    public func bodyRange(in document: SanitizedDocument) -> Range<Int>? {
        guard case let .epub(_, start, end, _, _, _) = self, let a = document.textMap.offset(of: start),
              let b = document.textMap.offset(of: end), a < b else { return nil }
        return a..<b
    }
}

extension TextSelection {
    /// The selection rules of D32 on any text (UTF-16 offsets `a` = the drag start's unit, `b` = the current one):
    /// both ends extended to whole words, whitespace trimmed, clamped to 4 000 scalars keeping the drag-start side.
    public static func range(in text: String, from a: Int, to b: Int) -> Range<Int>? {
        let units = Array(text.utf16)
        guard !units.isEmpty else { return nil }
        let i = max(0, min(a, units.count - 1)), j = max(0, min(b, units.count - 1))
        let lo = min(i, j), hi = max(i, j) + 1
        var (x, y) = extendToWords(lo, hi, units: units)
        (x, y) = trim(x, y, units: units)
        guard x < y else { return nil }
        (x, y) = clamp(x, y, units: units, forward: i <= j)
        return x..<y
    }

    /// EPUB selection (D32): the paginator's hit-tested points, resolved against the item's text map, through
    /// `range(in:from:to:)` on its body text; the result as points. nil when a point does not resolve or the range is
    /// empty.
    public static func epubRange(in document: SanitizedDocument, from: EPUBPoint, to: EPUBPoint) -> (start: EPUBPoint, end: EPUBPoint, range: Range<Int>)? {
        let map = document.textMap
        guard let a = map.offset(of: from), let b = map.offset(of: to) else { return nil }
        // A caret point after the last unit of a drag towards the end selects up to it.
        let bb = b > a ? b - 1 : b
        guard let r = range(in: map.text, from: a, to: bb) else { return nil }
        return (map.point(atOffset: r.lowerBound), map.point(atOffset: r.upperBound, end: true), r)
    }
}
