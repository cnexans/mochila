import Foundation
import CoreGraphics
@_spi(Lecturas) import LibretaCore

/// PDF page labels (D20, LibretaCore A6). `books.page_labels_json` stores the ranges as canonical JSON
/// `[{"startIndex", "style": "D|R|r|A|a|none", "prefix", "first"}]`; locators, anchors and JSON outputs keep physical
/// 1-based pages, labels are only for display.
public enum PageLabels {
    /// The document's `/PageLabels` ranges (A6) as stored JSON; nil when the book has none or every page's label
    /// equals its physical number (nothing to show).
    public static func read(document: CGPDFDocument) -> JSONValue? {
        let ranges = PDFPageLabels.read(document: document)
        guard !ranges.isEmpty else { return nil }
        let count = document.numberOfPages
        var trivial = true
        for i in 0..<count where PDFPageLabels.label(ranges, pageIndex: i) != String(i + 1) {
            trivial = false
            break
        }
        return trivial ? nil : .array(ranges.map(\.json))
    }

    /// The ranges of stored JSON (invalid entries skipped).
    public static func ranges(_ json: JSONValue?) -> [PDFPageLabelRange] {
        json?.arrayValue?.compactMap(PDFPageLabelRange.init(json:)) ?? []
    }

    /// The printed label of physical page `page` (1-based) — «xii», «47», «A-3» — or the number itself when the book
    /// has no labels, no range covers the page, or its label is empty.
    public static func label(_ ranges: JSONValue?, page: Int) -> String {
        let r = self.ranges(ranges)
        guard !r.isEmpty, let l = PDFPageLabels.label(r, pageIndex: page - 1), !l.isEmpty else { return String(page) }
        return l
    }

    /// The first physical page (1-based, ≤ `pageCount`) whose label is `label` (exactly, else ignoring case with
    /// `TextKey.lower`); without labels, the number itself when it is a page. nil when none.
    public static func page(forLabel label: String, ranges: JSONValue?, pageCount: Int) -> Int? {
        let wanted = label.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty, pageCount >= 1 else { return nil }
        let r = self.ranges(ranges)
        if r.isEmpty {
            guard let n = Int(wanted), (1...pageCount).contains(n) else { return nil }
            return n
        }
        let labels = (1...pageCount).map { self.label(ranges, page: $0) }
        if let i = labels.firstIndex(of: wanted) { return i + 1 }
        let key = TextKey.lower(wanted)
        if let i = labels.firstIndex(where: { TextKey.lower($0) == key }) { return i + 1 }
        return nil
    }
}

/// «Ir a la página…» (D21).
public enum GoToPage {
    /// PDF: «#59» forces the physical page; else the first page with that label («xii», «47»); else a number 1…n
    /// (physical). nil when nothing matches.
    public static func resolve(_ input: String, ranges: JSONValue?, pageCount: Int) -> Int? {
        let s = input.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") {
            guard let n = Int(s.dropFirst().trimmingCharacters(in: .whitespaces)), n >= 1, n <= pageCount else { return nil }
            return n
        }
        if let p = PageLabels.page(forLabel: s, ranges: ranges, pageCount: pageCount) { return p }
        guard let n = Int(s), n >= 1, n <= pageCount else { return nil }
        return n
    }

    /// EPUB: a percentage («41 %», «41%», «41», «12,5 %») as a progression 0…1; nil when it is not a number in 0…100.
    public static func percent(_ input: String) -> Double? {
        var s = input.trimmingCharacters(in: .whitespaces)
        if s.hasSuffix("%") { s = String(s.dropLast()).trimmingCharacters(in: .whitespaces) }
        s = s.replacingOccurrences(of: ",", with: ".")
        guard !s.isEmpty, s.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }), let v = Double(s), v >= 0, v <= 100 else { return nil }
        return v / 100
    }
}

extension Format {
    /// «p. 47» / «p. xii» for a physical page (D20).
    public static func pageLabel(_ page: Int, ranges: JSONValue?) -> String {
        "p. " + PageLabels.label(ranges, page: page)
    }

    /// «p. 132 de 412» (top bar, scrubber): the label and the physical total.
    public static func pageOf(_ page: Int, pageCount: Int, ranges: JSONValue?) -> String {
        "\(pageLabel(page, ranges: ranges)) de \(number(pageCount))"
    }

    /// The scrubber bubble and «Ir a la página»: «p. 47 de 1 012» when the label is the number, else
    /// «p. xii (12 de 1 012)» (D20).
    public static func pageOfDetailed(_ page: Int, pageCount: Int, ranges: JSONValue?) -> String {
        let label = PageLabels.label(ranges, page: page)
        if label == String(page) { return "p. \(number(page)) de \(number(pageCount))" }
        return "p. \(label) (\(number(page)) de \(number(pageCount)))"
    }

    /// A spread: «p. 846–847 de 1 012».
    public static func spreadOf(_ left: Int, _ right: Int, pageCount: Int, ranges: JSONValue?) -> String {
        "p. \(PageLabels.label(ranges, page: left))–\(PageLabels.label(ranges, page: right)) de \(number(pageCount))"
    }

    static let chapterWords = ["capítulo", "capitulo", "chapter", "cap.", "chap.", "cap", "chap"]

    /// `Format.chapterLabel` (D27). The title's whitespace is collapsed; when it starts with a number — digits with
    /// optional «.digits» groups and an optional final «.» — or with «Capítulo / Capitulo / Cap. / Cap / Chapter /
    /// Chap. / Chap» (any case) followed by such a number or a roman numeral, the full form is «Cap. N · <rest>» (the
    /// rest after separators `:` `.` `-` `–` `—` `)` `·` and spaces; «Cap. N» alone when nothing is left), else the
    /// title. The number must end at a non-letter, non-digit; without the word, a first group of four or more digits
    /// («1984», «2001: odisea») is not a chapter number (R12). The full form is ellipsized to 80 scalars («…»); the
    /// short form is the part before « · », else the title ellipsized to 24 scalars.
    public static func chapterLabel(_ title: String) -> (full: String, short: String) {
        let t = TextKey.collapse(title)
        if let (n, rest) = chapterNumber(t) {
            let full = rest.isEmpty ? "Cap. \(n)" : "Cap. \(n) · \(rest)"
            return (ellipsize(full, 80), "Cap. \(n)")
        }
        let full = ellipsize(t, 80)
        if let r = full.range(of: " · ") { return (full, String(full[..<r.lowerBound])) }
        return (full, ellipsize(t, 24))
    }

    /// «Cap. 7 · 41 %» (or «41 %» without a chapter): the scrubber and «Seguir leyendo» for EPUBs. The percentage is
    /// ⌊progression × 100⌋.
    public static func epubPosition(chapterShort: String?, progression: Double) -> String {
        let pct = "\(Int((max(0, min(1, progression)) * 100).rounded(.down))) %"
        guard let c = chapterShort, !c.isEmpty else { return pct }
        return "\(c) · \(pct)"
    }

    static func chapterNumber(_ t: String) -> (String, String)? {
        let scalars = Array(t.unicodeScalars)
        var i = 0
        var hadWord = false
        let lower = TextKey.lower(t)
        for w in chapterWords where lower.hasPrefix(w) {
            let wl = w.unicodeScalars.count
            guard wl < scalars.count else { continue }
            if scalars[wl] == " " || w.hasSuffix(".") {
                i = wl
                while i < scalars.count, scalars[i] == " " { i += 1 }
                hadWord = true
                break
            }
        }
        func isDigit(_ k: Int) -> Bool { k < scalars.count && ("0"..."9").contains(scalars[k]) }
        let start = i
        var number = ""
        if isDigit(i) {
            while isDigit(i) { i += 1 }
            // A bare number of four or more digits is a year or a title («1984», «2001: odisea»), not a chapter.
            if !hadWord, i - start >= 4 { return nil }
            while i + 1 < scalars.count, scalars[i] == ".", isDigit(i + 1) {
                i += 1
                while isDigit(i) { i += 1 }
            }
            number = String(String.UnicodeScalarView(scalars[start..<i]))
            if i < scalars.count, scalars[i] == "." { i += 1 }
        } else if hadWord {
            let roman = Set("IVXLCDMivxlcdm".unicodeScalars)
            while i < scalars.count, roman.contains(scalars[i]) { i += 1 }
            number = String(String.UnicodeScalarView(scalars[start..<i])).uppercased()
        }
        guard !number.isEmpty else { return nil }
        if i < scalars.count, TextSelection.isWord(scalars[i]) { return nil }
        let separators = Set(":.-–—)·".unicodeScalars).union([" "])
        while i < scalars.count, separators.contains(scalars[i]) { i += 1 }
        let rest = String(String.UnicodeScalarView(scalars[i...])).trimmingCharacters(in: .whitespaces)
        return (number, rest)
    }

    /// `s` cut to at most `max` Unicode scalars, ending in «…» when cut (never between a scalar and its combining
    /// marks; trailing spaces before the «…» removed).
    public static func ellipsize(_ s: String, _ max: Int) -> String {
        let sc = Array(s.unicodeScalars)
        guard sc.count > max, max >= 1 else { return s }
        var n = max - 1
        while n > 0, sc[n].properties.generalCategory.isMark { n -= 1 }
        var out = String(String.UnicodeScalarView(sc[0..<n]))
        while out.hasSuffix(" ") { out.removeLast() }
        return out + "…"
    }
}
