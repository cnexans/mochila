import Foundation
@_spi(Lecturas) import LibretaCore

/// One hit of the in-book search with its geometry (docs/SPEC.md «Reader» Search in the book, D2).
public struct InBookHit: Hashable, Sendable {
    /// PDF page (1-based) or EPUB spine index (0-based).
    public var unit: Int
    /// The snippet (line breaks as spaces, «…» where cut).
    public var text: String
    /// The match inside `text` (UTF-16 ranges).
    public var matches: [Range<Int>]
    /// UTF-16 range of the match in the unit's text (positioned text / EPUB unit text); nil when it could not be
    /// placed (D2: the page is shown without a hit box).
    public var range: Range<Int>?
    /// PDF: quads of the match (displayed page space), one per line; empty when only the page is known.
    public var quads: [[Double]]
    /// EPUB: the match as text-map points (D26).
    public var start: EPUBPoint?
    public var end: EPUBPoint?
    /// PDF: «p. 47» with the printed label (D20); EPUB: the chapter's short label (D27) or nil.
    public var label: String?
    /// True for hits of the phrase pass.
    public var phrase: Bool

    public var json: JSONValue {
        var o: [String: JSONValue] = ["unit": .int(unit), "text": .string(text), "phrase": .bool(phrase),
                                      "matches": .array(matches.map { .array([.int($0.lowerBound), .int($0.upperBound)]) })]
        o["range"] = range.map { .array([.int($0.lowerBound), .int($0.upperBound)]) } ?? .null
        if !quads.isEmpty || start == nil { o["quads"] = .array(quads.map { .array($0.map(JSONValue.number)) }) }
        if let start, let end { o["start"] = start.json; o["end"] = end.json }
        if let label { o["label"] = .string(label) }
        return .object(o)
    }
}

/// Matching of query terms inside a text, shared by the in-book search and its conformance cases. Tokens are the
/// maximal runs of letters, digits and marks (as `SearchQueryBuilder.terms`); a token matches a term when its fold
/// starts with the term's fold (terms of ≥ 3 scalars) or equals it (shorter terms). Fold: NFD, nonspacing marks
/// removed, `TextKey.lower`; for a term containing ñ/Ñ, both sides fold with `TextKey.key` (keeps ñ, D15).
public enum TermMatcher {
    public struct Token: Hashable { public var range: Range<Int>; public var text: String }

    public static func tokens(_ s: String) -> [Token] {
        var out: [Token] = []
        var start: Int?
        var cur = String.UnicodeScalarView()
        var k = 0
        for u in s.unicodeScalars {
            let p = u.properties
            if p.isAlphabetic || p.numericType != nil || p.generalCategory.isMark {
                if start == nil { start = k }
                cur.append(u)
            } else if let st = start {
                out.append(Token(range: st..<k, text: String(cur))); start = nil; cur = String.UnicodeScalarView()
            }
            k += u.utf16.count
        }
        if let st = start { out.append(Token(range: st..<k, text: String(cur))) }
        return out
    }

    public static func fold(_ s: String) -> String {
        // ASCII fast path (same result: no marks to drop, lowercase is ASCII lowercase).
        if s.utf8.allSatisfy({ $0 < 0x80 }) {
            return String(decoding: s.utf8.map { $0 >= 0x41 && $0 <= 0x5A ? $0 + 32 : $0 }, as: UTF8.self)
        }
        var out = String.UnicodeScalarView()
        for u in s.decomposedStringWithCanonicalMapping.unicodeScalars where u.properties.generalCategory != .nonspacingMark {
            out.append(u)
        }
        return TextKey.lower(String(out).precomposedStringWithCanonicalMapping)
    }

    struct Term { var folded: String; var prefix: Bool; var enye: Bool }

    static func prepare(_ terms: [String]) -> [Term] {
        terms.map { t in
            let enye = SearchQueryBuilder.hasEnye(t)
            return Term(folded: enye ? TextKey.key(t) : fold(t), prefix: TextKey.scalarCount(t) >= 3, enye: enye)
        }
    }

    /// A token's two folds, computed once and only when a term needs them.
    final class Folded {
        let text: String
        lazy var plain: String = TermMatcher.fold(text)
        lazy var key: String = TextKey.key(text)
        init(_ text: String) { self.text = text }
    }

    static func matches(_ token: Folded, _ t: Term) -> Bool {
        let f = t.enye ? token.key : token.plain
        return t.prefix ? f.hasPrefix(t.folded) : f == t.folded
    }

    /// Phrase occurrences: runs of consecutive tokens matching the terms in order (2+ terms), from the first token's
    /// start to the last one's end, in text order, not overlapping.
    public static func phraseRanges(_ text: String, terms: [String]) -> [Range<Int>] {
        guard terms.count >= 2 else { return [] }
        let ts = prepare(terms), tok = tokens(text)
        let folded = tok.map { Folded($0.text) }
        var out: [Range<Int>] = []
        var i = 0
        while i + ts.count <= tok.count {
            if (0..<ts.count).allSatisfy({ matches(folded[i + $0], ts[$0]) }) {
                out.append(tok[i].range.lowerBound..<tok[i + ts.count - 1].range.upperBound)
                i += ts.count
            } else {
                i += 1
            }
        }
        return out
    }

    /// Term occurrences when every term occurs in the text: each token matching any term, in text order; [] when some
    /// term does not occur.
    public static func allTermRanges(_ text: String, terms: [String]) -> [Range<Int>] {
        let ts = prepare(terms), tok = tokens(text)
        var found = Array(repeating: false, count: ts.count)
        var out: [Range<Int>] = []
        for t in tok {
            var any = false
            let f = Folded(t.text)
            for (k, term) in ts.enumerated() where matches(f, term) { found[k] = true; any = true }
            if any { out.append(t.range) }
        }
        return found.allSatisfy { $0 } ? out : []
    }

    /// The snippet of a match: the unit text from up to 60 UTF-16 units before the match to up to 100 after it; a
    /// cut that falls inside a token moves inward to that token's edge (never into the match), whitespace runs outside
    /// the match become one space (none at the ends), whitespace inside it a space each, and «…» marks a cut where the
    /// text continues. The range is clamped to the text. Returns the text and the match range inside it.
    public static func snippet(_ text: String, _ range: Range<Int>) -> (String, Range<Int>) {
        let units = Array(text.utf16)
        let first = max(0, min(range.lowerBound, units.count))
        let r = first..<max(first, min(range.upperBound, units.count))
        func tokenChar(_ i: Int) -> Bool {
            guard let u = TextSelection.scalar(at: i, in: units) else { return false }
            let p = u.properties
            return p.isAlphabetic || p.numericType != nil || p.generalCategory.isMark
        }
        var a = max(0, r.lowerBound - 60), b = min(units.count, r.upperBound + 100)
        if a > 0, tokenChar(a - 1), tokenChar(a) { while a < r.lowerBound, tokenChar(a) { a += 1 } }
        if b < units.count, tokenChar(b - 1), tokenChar(b) { while b > r.upperBound, tokenChar(b - 1) { b -= 1 } }
        if a > 0, a < r.lowerBound, UTF16.isTrailSurrogate(units[a]) { a += 1 }
        if b > r.upperBound, b < units.count, UTF16.isTrailSurrogate(units[b]) { b -= 1 }
        func isSpace(_ u: UInt16) -> Bool { Unicode.Scalar(u).map(TextKey.isSpaceOrControl) ?? false }
        var out: [UInt16] = []
        var lo = 0, hi = 0
        var pending = false
        for k in a..<b {
            let u = units[k]
            let inside = r.contains(k)
            if isSpace(u) && !inside { pending = true; continue }
            if pending { if !out.isEmpty { out.append(32) }; pending = false }
            if k == r.lowerBound { lo = out.count }
            out.append(isSpace(u) ? 32 : u)
            if k + 1 == r.upperBound { hi = out.count }
        }
        if a > 0 { out.insert(0x2026, at: 0); lo += 1; hi += 1 }
        if b < units.count { out.append(0x2026) }
        return (String(decoding: out, as: UTF16.self), lo..<max(lo, hi))
    }
}

public enum InBookSearch {
    /// Hits of `query` in one book (docs/SPEC.md «Reader» Search in the book, D2, D15). Queries without a term of ≥ 3
    /// scalars give no hits. Indexed units are preselected with `text_fts` (the phrase query, then the all-terms
    /// query, like the library); units without a `page_text` row are extracted on the fly through the same session /
    /// sanitizer (`progress(done, total)` over them; `isCancelled` checked between units). Within the selected units
    /// the `TermMatcher` finds one hit per occurrence: phrase occurrences first (units in order), then, on units with
    /// no phrase occurrence, every term occurrence. At most `limit` hits. Geometry (D2, defensive): the match is
    /// looked up in the positioned text / sanitized unit text at the same offsets, else at the nearest occurrence of
    /// the matched text, else the hit keeps only its unit.
    public static func run(library: Library, bookId: String, query: String, limit: Int = 500, geometry: Bool = true,
                           progress: (Int, Int) -> Void = { _, _ in }, isCancelled: () -> Bool = { false }) throws -> [InBookHit] {
        let book = try library.requireBook(bookId)
        let terms = SearchQueryBuilder.terms(query)
        guard SearchQueryBuilder.searchesText(terms) else { return [] }
        let pdf: PDFBook? = book.format == .pdf ? try PDFBook(library: library, bookId: bookId) : nil
        let epub: EPUBBook? = book.format == .epub ? try EPUBBook(library: library, bookId: bookId) : nil
        let units: [Int] = pdf.map { $0.pageCount > 0 ? Array(1...$0.pageCount) : [] } ?? Array(0..<(epub?.spine.count ?? 0))
        // Indexed units, and the text of those the FTS queries select.
        var indexedUnits = Set<Int>()
        var stored: [Int: String] = [:]
        var phraseUnits = Set<Int>(), allUnits = Set<Int>()
        try library.read {
            for r in try library.db.query("SELECT unit FROM page_text WHERE book_id = ?", [bookId]) {
                if let u = r.int("unit") { indexedUnits.insert(u) }
            }
            func select(_ q: String?) throws -> Set<Int> {
                guard let q else { return [] }
                var out = Set<Int>()
                for r in try library.db.query("""
                    SELECT pt.unit AS unit, pt.text AS text FROM text_fts JOIN page_text pt ON pt.rowid = text_fts.rowid
                    WHERE text_fts MATCH ? AND pt.book_id = ?
                    """, [q, bookId]) {
                    guard let u = r.int("unit") else { continue }
                    out.insert(u)
                    stored[u] = r.string("text") ?? ""
                }
                return out
            }
            phraseUnits = try select(SearchQueryBuilder.phrase(terms))
            allUnits = try select(SearchQueryBuilder.allTerms(terms))
        }
        let pending = units.filter { !indexedUnits.contains($0) }
        var texts: [Int: String] = [:]
        for (k, u) in pending.enumerated() {
            if isCancelled() { break }
            progress(k, pending.count)
            texts[u] = pdf?.text(page: u) ?? epub?.document(u).unitText ?? ""
        }
        if !pending.isEmpty { progress(pending.count, pending.count) }
        func text(_ u: Int) -> String? { stored[u] ?? texts[u] }
        // Ranges per unit.
        // Phrase occurrences first (every candidate unit), then term occurrences of the other units until `limit`.
        var phraseHits: [(Int, Range<Int>, Bool)] = []
        var withPhrase = Set<Int>()
        if terms.count >= 2 {
            for u in units where !indexedUnits.contains(u) || phraseUnits.contains(u) {
                guard let t = text(u) else { continue }
                let p = TermMatcher.phraseRanges(t, terms: terms)
                if !p.isEmpty { phraseHits += p.map { (u, $0, true) }; withPhrase.insert(u) }
            }
        }
        var termHits: [(Int, Range<Int>, Bool)] = []
        for u in units where phraseHits.count + termHits.count < limit && !withPhrase.contains(u) {
            guard let t = text(u), !indexedUnits.contains(u) || allUnits.contains(u) || phraseUnits.contains(u) else { continue }
            termHits += TermMatcher.allTermRanges(t, terms: terms).map { (u, $0, false) }
        }
        let outline = epub?.outline() ?? []
        var out: [InBookHit] = []
        for (u, r, phrase) in (phraseHits + termHits).prefix(limit) {
            if isCancelled() { break }
            let t = text(u) ?? ""
            let (snip, m) = TermMatcher.snippet(t, r)
            var hit = InBookHit(unit: u, text: snip, matches: [m], range: r, quads: [], start: nil, end: nil, label: nil, phrase: phrase)
            if let pdf {
                hit.label = Format.pageLabel(u, ranges: book.pageLabels)
                if geometry {
                    let pt = pdf.positionedText(page: u)
                    hit.range = place(TextSelection.substring(t, r), at: r, in: pt.text)
                    if let pr = hit.range { hit.quads = TextSelection.lineQuads(in: pt, range: pr) }
                }
            } else if let epub {
                let d = epub.document(u)
                if geometry {
                    hit.range = place(TextSelection.substring(t, r), at: r, in: d.unitText)
                    if let pr = hit.range, let body = d.bodyRange(ofUnitRange: pr) {
                        hit.start = d.textMap.point(atOffset: body.lowerBound)
                        hit.end = d.textMap.point(atOffset: body.upperBound, end: true)
                    }
                }
                let g = hit.range.flatMap { d.bodyRange(ofUnitRange: $0) }?.lowerBound ?? 0
                if let c = BookOutline.chapter(outline, at: epub.locator(spine: u, bodyOffset: g)) {
                    hit.label = Format.chapterLabel(c.title).short
                }
            }
            out.append(hit)
        }
        return out
    }

    /// D2's defensive mapping: `r` when `text` has `exact` there; else the occurrence of `exact` nearest to
    /// `r.lowerBound` (the earlier one on a tie); else nil.
    public static func place(_ exact: String, at r: Range<Int>, in text: String) -> Range<Int>? {
        let units = Array(text.utf16), ex = Array(exact.utf16)
        guard !ex.isEmpty else { return nil }
        if r.lowerBound >= 0, r.upperBound <= units.count, Array(units[r]) == ex { return r }
        var best: Int?
        var k = 0
        while k + ex.count <= units.count {
            if units[k] == ex[0], Array(units[k..<k + ex.count]) == ex {
                if best == nil || abs(k - r.lowerBound) < abs(best! - r.lowerBound) { best = k }
            }
            k += 1
        }
        return best.map { $0..<($0 + ex.count) }
    }
}
