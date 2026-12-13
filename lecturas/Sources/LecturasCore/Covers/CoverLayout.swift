import Foundation
import LibretaCore

/// Text clusters as the cover layout counts them (docs/SPEC.md «Generated covers», D10): a scalar plus the following
/// combining marks (M*), variation selectors (U+FE00–FE0F, U+E0100–E01EF), emoji skin-tone modifiers
/// (U+1F3FB–1F3FF) and ZWJ-joined scalars; a regional-indicator pair is one cluster. No platform segmentation.
public enum CoverClusters {
    public static func split(_ s: String) -> [String] {
        var out: [String] = []
        var current = String.UnicodeScalarView()
        var joinNext = false
        var regional = 0
        for u in s.unicodeScalars {
            let v = u.value
            let extend = u.properties.generalCategory.isMark || (0xFE00...0xFE0F).contains(v) || (0xE0100...0xE01EF).contains(v)
                || (0x1F3FB...0x1F3FF).contains(v) || v == 0x200D
            let isRegional = (0x1F1E6...0x1F1FF).contains(v)
            if current.isEmpty {
                current.append(u)
            } else if extend {
                current.append(u)
            } else if joinNext {
                current.append(u)
            } else if isRegional && regional == 1 && current.count == 1 {
                current.append(u)
                regional = 2
                joinNext = false
                continue
            } else {
                out.append(String(current))
                current = String.UnicodeScalarView([u])
                regional = 0
            }
            joinNext = v == 0x200D
            if isRegional && current.count == 1 { regional = 1 }
        }
        if !current.isEmpty { out.append(String(current)) }
        return out
    }

    /// Ideographs, kana, Hangul and fullwidth forms: drawn one em wide by the platform's fallback font and allowing a
    /// line break before and after them (Implementation decision L3).
    public static func isWide(_ v: UInt32) -> Bool {
        switch v {
        case 0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xA000...0xA4CF,
             0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x20000...0x2FFFD,
             0x30000...0x3FFFD:
            return true
        default:
            return false
        }
    }

    /// Emoji ranges drawn one em wide when the font lacks them (L3).
    public static func isEmoji(_ v: UInt32) -> Bool {
        (0x1F000...0x1FAFF).contains(v) || (0x2600...0x27BF).contains(v)
    }
}

/// A generated cover, laid out entirely in the core (docs/SPEC.md «Generated covers», D10): 1000 × 1500 units,
/// left-aligned text, every number rounded to 0.01. Platforms scale it uniformly and draw each cluster at its `x`
/// with kerning, ligatures and letter-spacing off.
public struct CoverLayout: Hashable, Sendable {
    public enum Variant: String, Hashable, Sendable, CaseIterable {
        /// Covers drawn ≥ 140 pt wide (Focus, ficha, large grid on Mac).
        case full
        /// Covers drawn < 140 pt wide (grid 104 pt, «Seguir leyendo», search rows, Android grid).
        case compact

        /// The variant for a cover drawn `width` points (or dp) wide.
        public static func forWidth(_ width: Double) -> Variant { width >= 140 ? .full : .compact }
    }

    public struct Cluster: Hashable, Sendable {
        public var text: String
        public var x: Double
    }

    public struct Line: Hashable, Sendable {
        public var text: String
        public var x: Double
        public var baseline: Double
        /// Advances (plus tracking between clusters) in cover units.
        public var width: Double
        public var clusters: [Cluster]
    }

    public struct Block: Hashable, Sendable {
        public var font: String
        public var size: Double
        public var lineHeight: Double
        /// Letter spacing after every cluster but a line's last (author only; 0 for the title).
        public var tracking: Double
        /// Opacity of the ink (title 1, author 0.85).
        public var alpha: Double
        public var lines: [Line]
    }

    public var variant: Variant
    public var width: Double = 1000
    public var height: Double = 1500
    /// The palette entry used and whether it came from the title (automatic).
    public var colorId: String
    public var automaticColor: Bool
    public var background: String
    public var ink: String
    public var cornerLeft: Double = 8
    public var cornerRight: Double = 16
    /// Spine: x 0…28 black at 12 % (`#0000001F`), then a line x 28…30 white at 10 % (`#FFFFFF1A`).
    public var spineWidth: Double = 28
    public var spineShade = "#0000001F"
    public var spineLineWidth: Double = 2
    public var spineLine = "#FFFFFF1A"
    public var title: Block
    public var author: Block?

    // MARK: Constants (D10)

    static let margin: Double = 100
    static let textWidth: Double = 800
    static let bottom: Double = 1400
    static let titleSizesFull: [Double] = [120, 104, 92, 80, 70, 62, 54]
    static let titleSizesCompact: [Double] = [130, 115, 100, 88, 76, 66]
    static let titleLineFactor = 1.15
    static let authorAlpha = 0.85
    static let authorGap: Double = 60

    public static var titleFont: FontMetrics { FontMetrics.stixTwoTextSemiBold }
    public static var authorFont: FontMetrics { FontMetrics.interMedium }

    // MARK: Measuring

    /// Width of one cluster in font units: the first scalar's advance (a code point missing from the table measures
    /// as «o», or one em when wide or emoji, L3) plus the advances of the others that the font has.
    static func units(_ cluster: String, _ font: FontMetrics) -> Double {
        var total = 0
        for (k, u) in cluster.unicodeScalars.enumerated() {
            if let a = font.advance(u.value) { total += a; continue }
            guard k == 0 else { continue }
            if CoverClusters.isWide(u.value) || CoverClusters.isEmoji(u.value) { total += font.unitsPerEm } else {
                total += font.advance(0x6F) ?? font.unitsPerEm / 2
            }
        }
        return Double(total)
    }

    static func width(_ clusters: [String], _ font: FontMetrics, size: Double, tracking: Double = 0) -> Double {
        guard !clusters.isEmpty else { return 0 }
        let scale = size / Double(font.unitsPerEm)
        return clusters.reduce(0) { $0 + units($1, font) * scale } + tracking * Double(clusters.count - 1)
    }

    static func line(_ clusters: [String], _ font: FontMetrics, size: Double, tracking: Double, baseline: Double) -> Line {
        let scale = size / Double(font.unitsPerEm)
        var x = margin
        var out: [Cluster] = []
        for (k, c) in clusters.enumerated() {
            out.append(Cluster(text: c, x: round2(x)))
            x += units(c, font) * scale
            if k < clusters.count - 1 { x += tracking }
        }
        return Line(text: clusters.joined(), x: margin, baseline: round2(baseline),
                    width: round2(width(clusters, font, size: size, tracking: tracking)), clusters: out)
    }

    // MARK: Layout

    /// The layout for a book: `title` (empty → «Sin título»), `author` (shown when `showAuthor` and not empty),
    /// `colorId` (nil = automatic from the title).
    public static func make(title rawTitle: String, author rawAuthor: String, showAuthor: Bool = true, colorId: String? = nil,
                            variant: Variant = .full) -> CoverLayout {
        var titleText = TextKey.collapse(rawTitle.precomposedStringWithCanonicalMapping)
        if titleText.isEmpty { titleText = MetadataRules.untitled }
        let color = CoverPalette.color(title: titleText, colorId: colorId)
        let automatic = colorId.flatMap(CoverPalette.entry(id:)) == nil
        let authorBlock = showAuthor ? makeAuthor(rawAuthor.precomposedStringWithCanonicalMapping, variant: variant) : nil
        var titleBottom = bottom
        if let a = authorBlock, let first = a.lines.first {
            titleBottom = first.baseline - authorFont.ascent * a.size - authorGap
        }
        let titleBlock = makeTitle(titleText, variant: variant, bottomLimit: titleBottom)
        return CoverLayout(variant: variant, colorId: color.id, automaticColor: automatic, background: color.background,
                           ink: color.ink, title: titleBlock, author: authorBlock)
    }

    // MARK: Author

    static func upper(_ s: String) -> String { s.precomposedStringWithCanonicalMapping.uppercased().precomposedStringWithCanonicalMapping }

    static func makeAuthor(_ raw: String, variant: Variant) -> Block? {
        let names = AuthorList.split(raw).map(upper)
        guard !names.isEmpty else { return nil }
        let font = authorFont
        let size: Double = variant == .full ? 58 : 85
        let tracking = round2((variant == .full ? 0.04 : 0.035) * size)
        let lineHeight: Double = variant == .full ? 72.5 : 106.25
        func w(_ c: [String]) -> Double { width(c, font, size: size, tracking: tracking) }
        func fits(_ text: String) -> Bool { w(CoverClusters.split(text)) <= textWidth }
        func ellipsize(_ text: String) -> String {
            var c = CoverClusters.split(text)
            if w(c) <= textWidth { return text }
            while !c.isEmpty && w(c + ["…"]) > textWidth { c.removeLast() }
            while let last = c.last, last == " " { c.removeLast() }
            return c.joined() + "…"
        }
        var lines: [String] = []
        let etAl = " · ET AL."
        if variant == .compact {
            // Never a name cut mid-word when a shorter form fits (Implementation decisions «Compact cover authors»):
            // one author → the whole name, else the surname, else its last word; two or three → surnames joined
            // « · », trailing names dropped for « ET AL.» while too wide; four or more → first surname + « ET AL.».
            // Each surname falls back to its last word («GARCÍA MÁRQUEZ» → «MÁRQUEZ») before anything is cut.
            func shortest(_ name: String) -> String {
                let s = AuthorList.surname(name)
                if fits(s) { return s }
                let last = s.split(separator: " ").last.map(String.init) ?? s
                return AuthorList.isCorporate(s) ? s : last
            }
            // What still does not fit loses whole trailing words first («WIZARDS…», never «WIZARDS OF TH…»); a
            // first word wider than the line is cut.
            func wordEllipsize(_ text: String) -> String {
                if fits(text) { return text }
                var words = text.split(separator: " ").map(String.init)
                let weak: Set<String> = ["·", "OF", "THE", "FOR", "DE", "DEL", "LA", "LAS", "LOS", "Y", "&", "AND"]
                while words.count > 1 {
                    words.removeLast()
                    while words.count > 1, let w = words.last, weak.contains(w) { words.removeLast() }
                    let candidate = words.joined(separator: " ") + "…"
                    if fits(candidate) { return candidate }
                }
                return ellipsize(text)
            }
            if names.count == 1 {
                lines = [wordEllipsize(fits(names[0]) ? names[0] : shortest(names[0]))]
            } else {
                let surnames = names.map(AuthorList.surname)
                let short = names.map(shortest)
                var text = names.count >= 4 ? surnames[0] + " ET AL." : surnames.joined(separator: " · ")
                if !fits(text), names.count < 4, fits(short.joined(separator: " · ")) { text = short.joined(separator: " · ") }
                if !fits(text) {
                    var keep = names.count >= 4 ? 1 : names.count - 1
                    text = short[0..<keep].joined(separator: " · ") + " ET AL."
                    while keep > 1 && !fits(text) { keep -= 1; text = short[0..<keep].joined(separator: " · ") + " ET AL." }
                    if !fits(text) { text = short[0] }
                }
                lines = [wordEllipsize(text)]
            }
        } else if names.count == 1 {
            // Wrapped at spaces into at most two lines; what does not fit the second line is ellipsized.
            let words = names[0].split(separator: " ").map(String.init)
            var first = ""
            var rest = words[...]
            while let word = rest.first {
                let candidate = first.isEmpty ? word : first + " " + word
                if fits(candidate) || first.isEmpty { first = candidate; rest = rest.dropFirst() } else { break }
            }
            lines = [ellipsize(first)]
            if !rest.isEmpty { lines.append(ellipsize(rest.joined(separator: " "))) }
        } else if names.count == 2 {
            lines = names.map(ellipsize)
        } else {
            let surnames = names.map(AuthorList.surname)
            var idx = 0
            var built: [String] = []
            while idx < surnames.count && built.count < 2 {
                var line = surnames[idx]
                idx += 1
                while idx < surnames.count, fits(line + " · " + surnames[idx]) {
                    line += " · " + surnames[idx]
                    idx += 1
                }
                built.append(line)
            }
            if idx < surnames.count, var last = built.popLast() {
                // Names remain: the second line ends in « · ET AL.», dropping names until it fits.
                var parts = last.components(separatedBy: " · ")
                last = parts.joined(separator: " · ") + etAl
                while parts.count > 1 && !fits(last) {
                    parts.removeLast()
                    last = parts.joined(separator: " · ") + etAl
                }
                built.append(last)
            }
            lines = built.map(ellipsize)
        }
        let lastBaseline = bottom - font.descent * size
        let n = lines.count
        let out = lines.enumerated().map { k, text in
            line(CoverClusters.split(text), font, size: size, tracking: tracking, baseline: lastBaseline - Double(n - 1 - k) * lineHeight)
        }
        return Block(font: font.name, size: size, lineHeight: lineHeight, tracking: tracking, alpha: authorAlpha, lines: out)
    }

    // MARK: Title

    /// A piece of the title between break opportunities: its clusters and whether a space followed it (dropped at a
    /// line break, kept inside a line).
    struct Segment {
        var clusters: [String]
        var spaceAfter: Bool
    }

    static func segments(_ text: String) -> [Segment] {
        let clusters = CoverClusters.split(text)
        var out: [Segment] = []
        var cur: [String] = []
        func wide(_ c: String) -> Bool { c.unicodeScalars.first.map { CoverClusters.isWide($0.value) } ?? false }
        for c in clusters {
            if c == " " {
                if !cur.isEmpty { out.append(Segment(clusters: cur, spaceAfter: true)); cur = [] }
                else if var last = out.popLast() { last.spaceAfter = true; out.append(last) }
                continue
            }
            if wide(c) && !cur.isEmpty { out.append(Segment(clusters: cur, spaceAfter: false)); cur = [] }
            cur.append(c)
            if ["-", "–", "—", "/"].contains(c) || wide(c) { out.append(Segment(clusters: cur, spaceAfter: false)); cur = [] }
        }
        if !cur.isEmpty { out.append(Segment(clusters: cur, spaceAfter: false)) }
        // A dash between spaces («5e — Manual») stays at the end of the line before it (Implementation decisions
        // «Compact cover authors»): it is glued to the previous segment.
        var glued: [Segment] = []
        for seg in out {
            if seg.clusters.count == 1, ["-", "–", "—"].contains(seg.clusters[0]), let prev = glued.last, prev.spaceAfter {
                glued[glued.count - 1] = Segment(clusters: prev.clusters + [" "] + seg.clusters, spaceAfter: seg.spaceAfter)
            } else {
                glued.append(seg)
            }
        }
        return glued
    }

    /// Greedy wrap; `overflow` when a segment alone is wider than the line.
    static func wrap(_ segs: [Segment], font: FontMetrics, size: Double) -> (lines: [[String]], overflow: Bool) {
        var lines: [[String]] = []
        var cur: [String] = []
        var pendingSpace = false
        var overflow = false
        for s in segs {
            let candidate = cur.isEmpty ? s.clusters : cur + (pendingSpace ? [" "] : []) + s.clusters
            if cur.isEmpty || width(candidate, font, size: size) <= textWidth {
                cur = candidate
            } else {
                lines.append(cur)
                cur = s.clusters
            }
            if width(s.clusters, font, size: size) > textWidth { overflow = true }
            pendingSpace = s.spaceAfter
        }
        if !cur.isEmpty { lines.append(cur) }
        return (lines, overflow)
    }

    static func maxLines(size: Double, variant: Variant, bottomLimit: Double, font: FontMetrics) -> Int {
        let cap = variant == .full ? 5 : 4
        let lh = titleLineFactor * size
        var m = 1
        while m < cap && margin + font.ascent * size + Double(m) * lh + font.descent * size <= bottomLimit { m += 1 }
        return m
    }

    /// Larger first steps for a title of one or two short words («Ulises», «El mar»; review round 2).
    static let titleBoostFull: [Double] = [150, 135]
    static let titleBoostCompact: [Double] = [165, 148]
    static let boostMaxClusters = 8

    static func makeTitle(_ text: String, variant: Variant, bottomLimit: Double) -> Block {
        let font = titleFont
        let segs = segments(text)
        let short = segs.count <= 2 && segs.allSatisfy { $0.clusters.count <= boostMaxClusters }
        let sizes = (short ? (variant == .full ? titleBoostFull : titleBoostCompact) : [])
            + (variant == .full ? titleSizesFull : titleSizesCompact)
        var chosen: (size: Double, lines: [[String]])?
        // A line that is one short word («to», «de») under a longer one looks orphaned: the largest size that fits
        // without one wins, else the largest that fits (Implementation decisions «Cover title orphans»).
        func hasOrphan(_ lines: [[String]]) -> Bool {
            lines.count > 1 && lines.contains { $0.count <= 3 && !$0.contains(" ") }
        }
        var firstFit: (size: Double, lines: [[String]])?
        for size in sizes {
            let (lines, overflow) = wrap(segs, font: font, size: size)
            if !overflow && lines.count <= maxLines(size: size, variant: variant, bottomLimit: bottomLimit, font: font) {
                if firstFit == nil { firstFit = (size, lines) }
                if !hasOrphan(lines) { chosen = (size, lines); break }
            }
        }
        if chosen == nil { chosen = firstFit }
        // Words wider than the line are broken with «-» at the last Spanish syllable boundary that fits
        // (`SpanishHyphenation`); with `syllablesOnly` false, at the last cluster that fits when no boundary does
        // (≥ 3 clusters before it). nil when `syllablesOnly` and some word has no boundary that fits.
        func breakWords(_ size: Double, syllablesOnly: Bool) -> [Segment]? {
            var broken: [Segment] = []
            for s in segs {
                var rest = s.clusters
                var allowed = SpanishHyphenation.breaks(s.clusters)
                var offset = 0
                while width(rest, font, size: size) > textWidth && rest.count > 3 {
                    let fitting = allowed.map { $0 - offset }.filter { $0 >= 3 && $0 < rest.count }
                        .last { width(Array(rest[0..<$0]) + ["-"], font, size: size) <= textWidth }
                    var k: Int
                    if let fitting {
                        k = fitting
                    } else {
                        if syllablesOnly { return nil }
                        k = rest.count - 1
                        while k > 3 && width(Array(rest[0..<k]) + ["-"], font, size: size) > textWidth { k -= 1 }
                    }
                    broken.append(Segment(clusters: Array(rest[0..<k]) + ["-"], spaceAfter: false))
                    rest = Array(rest[k...])
                    offset += k
                    allowed = allowed.filter { $0 > offset }
                }
                broken.append(Segment(clusters: rest, spaceAfter: s.spaceAfter))
            }
            return broken
        }
        // The largest size whose broken words fit the lines (a long compound fills the cover instead of sitting small
        // at the top): first breaking only at syllables (shrinking until they work), then anywhere.
        for syllablesOnly in [true, false] where chosen == nil {
            for size in sizes {
                guard let broken = breakWords(size, syllablesOnly: syllablesOnly) else { continue }
                let lines = wrap(broken, font: font, size: size).lines
                if lines.count <= maxLines(size: size, variant: variant, bottomLimit: bottomLimit, font: font) {
                    chosen = (size, lines)
                    break
                }
            }
        }
        if chosen == nil {
            let size = sizes.last!
            let limit = maxLines(size: size, variant: variant, bottomLimit: bottomLimit, font: font)
            var lines = wrap(breakWords(size, syllablesOnly: false)!, font: font, size: size).lines
            if lines.count > limit {
                lines = Array(lines.prefix(limit))
                var last = lines[limit - 1]
                while !last.isEmpty && width(last + ["…"], font, size: size) > textWidth { last.removeLast() }
                while let c = last.last, [" ", ",", ".", ";", ":"].contains(c) { last.removeLast() }
                lines[limit - 1] = last + ["…"]
            }
            chosen = (size, lines)
        }
        let (size, lines) = chosen!
        let lh = round2(titleLineFactor * size)
        let first = margin + font.ascent * size
        let out = lines.enumerated().map { k, c in
            line(c, font, size: size, tracking: 0, baseline: first + Double(k) * titleLineFactor * size)
        }
        return Block(font: font.name, size: size, lineHeight: lh, tracking: 0, alpha: 1, lines: out)
    }

    // MARK: JSON (the conformance form)

    public var json: JSONValue {
        func block(_ b: Block) -> JSONValue {
            .object(["font": .string(b.font), "size": .number(b.size), "lineHeight": .number(b.lineHeight),
                     "tracking": .number(b.tracking), "alpha": .number(b.alpha),
                     "lines": .array(b.lines.map { l in
                         .object(["text": .string(l.text), "x": .number(l.x), "baseline": .number(l.baseline),
                                  "width": .number(l.width),
                                  "clusters": .array(l.clusters.map { .object(["text": .string($0.text), "x": .number($0.x)]) })])
                     })])
        }
        return .object([
            "variant": .string(variant.rawValue), "width": .number(width), "height": .number(height),
            "color": .string(colorId), "automaticColor": .bool(automaticColor), "background": .string(background),
            "ink": .string(ink), "corners": .object(["left": .number(cornerLeft), "right": .number(cornerRight)]),
            "spine": .object(["width": .number(spineWidth), "shade": .string(spineShade), "lineWidth": .number(spineLineWidth),
                              "line": .string(spineLine)]),
            "title": block(title), "author": author.map(block) ?? .null,
        ])
    }
}
