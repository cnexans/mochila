import Foundation

// Paper templates (docs/SPEC.md "Paper"): 16 templates × 4 colors × 4 sizes × 2 orientations, geometry in mm
// converted to points (1 mm = 72 / 25.4 pt), identical in both cores (conformance/paper/). The exact rules are in
// `PaperGeometry.layout(for:)` and docs/CORE_API.md "Paper".

/// Colors of one paper color (docs/SPEC.md table).
public struct PaperColors: Hashable, Sendable {
    public var paper: RGBAColor
    public var lines: RGBAColor
    public var margin: RGBAColor
    /// Default ink on this paper (white ink on black paper).
    public var defaultInk: RGBAColor

    public init(paper: RGBAColor, lines: RGBAColor, margin: RGBAColor, defaultInk: RGBAColor) {
        self.paper = paper; self.lines = lines; self.margin = margin; self.defaultInk = defaultInk
    }
}

public enum PaperPalette {
    /// The SPEC's color table.
    public static func colors(for color: PaperColor) -> PaperColors {
        func c(_ hex: String) -> RGBAColor { RGBAColor(hex: hex)! }
        switch color {
        case .white: return PaperColors(paper: c("#FFFFFF"), lines: c("#C9D3E0"), margin: c("#E8A3A0"), defaultInk: c("#1C1C1E"))
        case .organic: return PaperColors(paper: c("#F5EFE0"), lines: c("#D9CBB0"), margin: c("#E3A6A0"), defaultInk: c("#1C1C1E"))
        case .yellow: return PaperColors(paper: c("#FFF3C2"), lines: c("#A9C1DD"), margin: c("#D9534F"), defaultInk: c("#1C1C1E"))
        case .black: return PaperColors(paper: c("#1F1F21"), lines: c("#4A4A4E"), margin: c("#7A3B3B"), defaultInk: c("#F5F5F5"))
        }
    }

    /// The default inks of all papers (#1C1C1E, #F5F5F5): a stored color with one of these RGB values means
    /// «automático» and draws with the page's default ink.
    public static let automaticInks: [RGBAColor] = [RGBAColor(r: 0x1C, g: 0x1C, b: 0x1E), RGBAColor(r: 0xF5, g: 0xF5, b: 0xF5)]

    /// The color a stored stroke or text color draws with on `paper` (review round 3): a paper's default ink (any
    /// alpha) is «automático» and becomes this paper's default ink, alpha kept, so changing a page between light and
    /// «Negra» paper never hides the notes; every other color is drawn as stored.
    public static func resolved(_ color: RGBAColor, on paper: PaperColor) -> RGBAColor {
        guard automaticInks.contains(where: { $0.r == color.r && $0.g == color.g && $0.b == color.b }) else { return color }
        var out = colors(for: paper).defaultInk
        out.a = color.a
        return out
    }

    /// True for papers whose color is dark (relative luminance of the 8-bit sRGB values, 0.2126 R + 0.7152 G +
    /// 0.0722 B, below half): «Negra».
    public static func isDark(_ paper: PaperColor) -> Bool {
        let c = colors(for: paper).paper
        return (0.2126 * Double(c.r) + 0.7152 * Double(c.g) + 0.0722 * Double(c.b)) / 255 < 0.5
    }
}

/// Role of a paper line: decides its width and color (`PaperGeometry.lineWidth(for:)`, `lineColor`).
public enum PaperLineRole: String, Hashable, Sendable, CaseIterable {
    case rule, margin, grid, gridMinor, staff, cornell
}

public struct PaperLine: Hashable, Sendable {
    public var from: Point
    public var to: Point
    public var role: PaperLineRole
    public init(from: Point, to: Point, role: PaperLineRole) { self.from = from; self.to = to; self.role = role }
}

public struct PaperDot: Hashable, Sendable {
    public var center: Point
    public var radius: Double
    public init(center: Point, radius: Double) { self.center = center; self.radius = radius }
}

/// Template geometry of one paper.
public struct PaperLayout: Hashable, Sendable {
    public var size: Size
    public var lines: [PaperLine]
    public var dots: [PaperDot]
    public init(size: Size, lines: [PaperLine] = [], dots: [PaperDot] = []) { self.size = size; self.lines = lines; self.dots = dots }
}

public enum PaperGeometry {
    public static let pointsPerMillimeter = 72.0 / 25.4

    /// Spacing in mm of the templates with writing rules (role `rule`): typed and converted text sits on them.
    public static func ruleSpacing(_ t: PaperTemplate) -> Double? {
        switch t {
        case .ruledNarrow: return 6
        case .ruledMedium: return 7.1
        case .ruledWide: return 8.7
        case .columns2, .columns3: return 7.1
        case .legalPad: return 8.7
        default: return nil
        }
    }

    /// Templates with the optional margin line («Línea de margen»).
    public static func allowsMargin(_ t: PaperTemplate) -> Bool {
        switch t {
        case .ruledNarrow, .ruledMedium, .ruledWide: return true
        default: return false
        }
    }

    /// mm constants of the templates.
    public enum Metrics {
        public static let ruleTop = 25.0
        public static let ruleBottomMin = 12.0
        public static let marginX = 25.0
        public static let gridMinor = 5.0
        public static let dotSpacing = 5.0
        public static let dotRadius = 0.35 // points
        public static let cornellCue = 63.0
        public static let cornellSummary = 50.0
        public static let cornellHeader = 25.0
        public static let staffGap = 2.0
        public static let staffTop = 20.0
        public static let staffBottom = 15.0
        public static let staffSide = 15.0
        public static let stavesPortrait = 10
        public static let stavesLandscape = 6
        /// sqrt(3) / 2: row spacing factor of the isometric lattice.
        public static let isoRow = 0.8660254037844386
        /// Flashcards: columns × rows per orientation, heading line and its side inset in each card.
        public static let cardColumnsPortrait = 2, cardRowsPortrait = 4
        public static let cardColumnsLandscape = 3, cardRowsLandscape = 3
        public static let cardHeading = 14.0
        public static let cardInset = 6.0
        /// Legal pad: the double margin line (1¼ in from the left, 1.5 mm apart).
        public static let legalMarginX = 31.75
        public static let legalMarginGap = 1.5
        /// Calligraphy: x-height, ascender / descender height, pitch of the writing lines, slant guides (55°, every 10 mm).
        public static let calligraphyXHeight = 6.0
        public static let calligraphyExtender = 9.0
        public static let calligraphyPitch = 28.0
        public static let calligraphySlantStep = 10.0
        /// 1 / tan 55°.
        public static let calligraphySlant = 0.7002075382097097
        /// Guitar tablature: string spacing and systems per page (margins as `staff`).
        public static let tabGap = 3.0
        public static let tabsPortrait = 8
        public static let tabsLandscape = 5
    }

    /// Stroke width (points) of a line role.
    public static func lineWidth(for role: PaperLineRole) -> Double {
        switch role {
        case .rule: return 0.5
        case .margin: return 0.75
        case .grid: return 0.4
        case .gridMinor: return 0.25
        case .staff: return 0.5
        case .cornell: return 0.75
        }
    }

    /// Color of a line role on a paper color: `lines` (minor grid lines: `lines` at alpha 128), `margin` for the
    /// margin line.
    public static func lineColor(for role: PaperLineRole, colors: PaperColors) -> RGBAColor {
        switch role {
        case .margin: return colors.margin
        case .gridMinor:
            var c = colors.lines
            c.a = 128
            return c
        default: return colors.lines
        }
    }

    /// Lines and dots of the template for this paper. All positions are computed in mm and converted once
    /// (`mm × 72 / 25.4`), in this order and with these exact expressions, so both cores get the same doubles:
    ///
    /// - `blank`: nothing.
    /// - `ruled-*`: horizontal rules (x 0…W) at `y = (25 + k·s) mm`, k = 0, 1, … while `y ≤ H − 12 mm`
    ///   (s = 6 / 7.1 / 8.7); with `margin`, then a vertical margin line at `x = 25 mm` (y 0…H).
    /// - `grid-5` / `grid-10`: lines through the page center every 5 mm: vertical lines (y 0…H) at
    ///   `x = W/2 + k·5 mm` for k = −n…n, n = ⌊(W/2) / 5 mm⌋, then horizontal lines likewise; `grid-10` marks odd k
    ///   as `gridMinor` (faint 5 mm subdivision), even k as `grid`.
    /// - `dots`: dots of radius 0.35 pt at the same 5 mm lattice (rows top to bottom, then left to right).
    /// - `cornell`: header line at `y = 25 mm` (x 0…W), summary line at `y = H − 50 mm` (x 0…W), cue column line at
    ///   `x = 63 mm` from the header to the summary line.
    /// - `staff`: 10 staves on portrait pages (H ≥ W), 6 on landscape; five lines 2 mm apart each, from x = 15 mm to
    ///   W − 15 mm; the first staff's top line at 20 mm, the last staff's bottom line at H − 15 mm, staves evenly
    ///   spaced: `top_i = 20 mm + i · (H − 20 mm − 15 mm − 8 mm) / (n − 1)`.
    /// - `isometric`: dots (r 0.35 pt) of a triangular lattice with 5 mm sides through the page center: rows at
    ///   `y = H/2 + r · 5 mm · √3/2` (r = −m…m, m = ⌊(H/2) / (5 mm · √3/2)⌋); odd rows shifted by 2.5 mm; in each row
    ///   `x = W/2 + (k + shift) · 5 mm` for k = −n−1…n+1 kept when 0 ≤ x ≤ W.
    ///
    /// - `flashcards`: cut lines (role `cornell`) of 2 × 4 cards on portrait pages (H ≥ W), 3 × 3 on landscape: vertical at
    ///   `x = i · W / columns`, then horizontal at `y = j · H / rows`; then per card (rows, then columns) a heading line
    ///   (role `margin`) 14 mm below the card's top, 6 mm inside its sides.
    /// - `columns-2` / `columns-3`: the rules of `ruled-medium`, then column lines (role `margin`) at `x = i · W / n` from
    ///   y = 25 mm to H.
    /// - `legal-pad`: the rules of `ruled-wide`, then a double margin line at x = 31.75 mm and 33.25 mm (y 0…H).
    /// - `calligraphy`: writing lines every 28 mm from y = 20 mm while the descender line is ≤ H − 12 mm, x 15 mm…W − 15 mm:
    ///   ascender (`gridMinor`), waist 9 mm below (`grid`), baseline 6 mm below (`cornell`), descender 9 mm below
    ///   (`gridMinor`); then its 55° slant guides (`gridMinor`), from the descender at `x = (15 + 10·k) mm` up to the
    ///   ascender, while they end inside the right margin.
    /// - `guitar-tab`: as `staff` with 8 systems (5 on landscape) of six lines 3 mm apart.
    ///
    /// `visibleRect` (tiles) keeps only what can touch that rect: lines whose segment, grown by half the widest
    /// line, intersects it, and the dot rows and columns within one lattice step of it (same doubles as the whole
    /// page). Whatever the rect, at most `maxDots` dots are generated: past that (only custom pages of several
    /// meters with `dots` or `isometric`, drawn whole), only rows and columns whose index is a multiple of
    /// f = ⌈√(count / maxDots)⌉ are kept (f increased until the count fits), so the lattice stays regular.
    public static func layout(for paper: PaperSpec) -> PaperLayout { layout(for: paper, visibleRect: nil) }

    /// Dots generated for one paper at most (see `layout(for:visibleRect:)`).
    public static let maxDots = 100_000

    /// Index range `lo…hi` (clamped to `minIndex…maxIndex`) of lattice positions `origin + i · step` within one step
    /// of `from…to`.
    static func latticeRange(origin: Double, step: Double, from: Double, to: Double, minIndex: Int, maxIndex: Int) -> (Int, Int) {
        let lo = ((from - origin) / step).rounded(.down) - 1
        let hi = ((to - origin) / step).rounded(.up) + 1
        let l = lo < Double(minIndex) ? minIndex : (lo > Double(maxIndex) ? maxIndex + 1 : Int(lo))
        let h = hi > Double(maxIndex) ? maxIndex : (hi < Double(minIndex) ? minIndex - 1 : Int(hi))
        return (l, h)
    }

    /// Thinning factor for a lattice of `rows × cols` positions (1 when it fits `maxDots`).
    static func thinning(rows: Int, cols: Int) -> Int {
        func count(_ f: Int) -> Int { rows <= 0 || cols <= 0 ? 0 : ((rows + f - 1) / f) * ((cols + f - 1) / f) }
        guard count(1) > maxDots else { return 1 }
        var f = Int((Double(rows) * Double(cols) / Double(maxDots)).squareRoot().rounded(.up))
        while count(f) > maxDots { f += 1 }
        return f
    }

    public static func layout(for paper: PaperSpec, visibleRect: Rect?) -> PaperLayout {
        let mm = pointsPerMillimeter
        let w = paper.width, h = paper.height
        var lines: [PaperLine] = []
        var dots: [PaperDot] = []
        func addRules(_ s: Double) {
            let limit = h - Metrics.ruleBottomMin * mm
            var k = 0
            while true {
                let y = (Metrics.ruleTop + Double(k) * s) * mm
                if y > limit { break }
                lines.append(PaperLine(from: Point(0, y), to: Point(w, y), role: .rule))
                k += 1
            }
        }
        /// `n` systems of `count` lines `gap` mm apart, evenly spaced between the staff margins.
        func addStaves(_ n: Int, lines count: Int, gap: Double) {
            let top = Metrics.staffTop * mm
            let staffHeight = Double(count - 1) * gap * mm
            let pitch = (h - top - Metrics.staffBottom * mm - staffHeight) / Double(n - 1)
            let x0 = Metrics.staffSide * mm, x1 = w - Metrics.staffSide * mm
            for i in 0..<n {
                let t = top + Double(i) * pitch
                for j in 0..<count {
                    let y = t + Double(j) * gap * mm
                    lines.append(PaperLine(from: Point(x0, y), to: Point(x1, y), role: .staff))
                }
            }
        }
        switch paper.template {
        case .blank:
            break
        case .ruledNarrow, .ruledMedium, .ruledWide:
            addRules(ruleSpacing(paper.template)!)
            if paper.margin {
                let x = Metrics.marginX * mm
                lines.append(PaperLine(from: Point(x, 0), to: Point(x, h), role: .margin))
            }
        case .grid5, .grid10:
            let step = Metrics.gridMinor * mm
            let minor = paper.template == .grid10
            let cx = w / 2, cy = h / 2
            let nx = Int((cx / step).rounded(.down)), ny = Int((cy / step).rounded(.down))
            for k in -nx...nx {
                let x = cx + Double(k) * step
                lines.append(PaperLine(from: Point(x, 0), to: Point(x, h), role: minor && k % 2 != 0 ? .gridMinor : .grid))
            }
            for k in -ny...ny {
                let y = cy + Double(k) * step
                lines.append(PaperLine(from: Point(0, y), to: Point(w, y), role: minor && k % 2 != 0 ? .gridMinor : .grid))
            }
        case .dots:
            let step = Metrics.dotSpacing * mm
            let cx = w / 2, cy = h / 2
            let nx = Int((cx / step).rounded(.down)), ny = Int((cy / step).rounded(.down))
            var (j0, j1, k0, k1) = (-ny, ny, -nx, nx)
            if let v = visibleRect {
                (j0, j1) = latticeRange(origin: cy, step: step, from: v.minY, to: v.maxY, minIndex: -ny, maxIndex: ny)
                (k0, k1) = latticeRange(origin: cx, step: step, from: v.minX, to: v.maxX, minIndex: -nx, maxIndex: nx)
            }
            let f = thinning(rows: j1 - j0 + 1, cols: k1 - k0 + 1)
            if j0 <= j1 && k0 <= k1 {
                for j in j0...j1 where j % f == 0 {
                    let y = cy + Double(j) * step
                    for k in k0...k1 where k % f == 0 {
                        dots.append(PaperDot(center: Point(cx + Double(k) * step, y), radius: Metrics.dotRadius))
                    }
                }
            }
        case .cornell:
            let header = Metrics.cornellHeader * mm
            let summary = h - Metrics.cornellSummary * mm
            lines.append(PaperLine(from: Point(0, header), to: Point(w, header), role: .cornell))
            lines.append(PaperLine(from: Point(0, summary), to: Point(w, summary), role: .cornell))
            let cue = Metrics.cornellCue * mm
            lines.append(PaperLine(from: Point(cue, header), to: Point(cue, summary), role: .cornell))
        case .staff:
            addStaves(h >= w ? Metrics.stavesPortrait : Metrics.stavesLandscape, lines: 5, gap: Metrics.staffGap)
        case .guitarTab:
            addStaves(h >= w ? Metrics.tabsPortrait : Metrics.tabsLandscape, lines: 6, gap: Metrics.tabGap)
        case .flashcards:
            let cols = h >= w ? Metrics.cardColumnsPortrait : Metrics.cardColumnsLandscape
            let rows = h >= w ? Metrics.cardRowsPortrait : Metrics.cardRowsLandscape
            let cw = w / Double(cols), ch = h / Double(rows)
            for i in 1..<cols { lines.append(PaperLine(from: Point(Double(i) * cw, 0), to: Point(Double(i) * cw, h), role: .cornell)) }
            for j in 1..<rows { lines.append(PaperLine(from: Point(0, Double(j) * ch), to: Point(w, Double(j) * ch), role: .cornell)) }
            let inset = Metrics.cardInset * mm
            for j in 0..<rows {
                let y = Double(j) * ch + Metrics.cardHeading * mm
                for i in 0..<cols {
                    lines.append(PaperLine(from: Point(Double(i) * cw + inset, y), to: Point(Double(i + 1) * cw - inset, y), role: .margin))
                }
            }
        case .columns2, .columns3:
            addRules(ruleSpacing(paper.template)!)
            let n = paper.template == .columns2 ? 2 : 3
            for i in 1..<n {
                let x = Double(i) * w / Double(n)
                lines.append(PaperLine(from: Point(x, Metrics.ruleTop * mm), to: Point(x, h), role: .margin))
            }
        case .legalPad:
            addRules(ruleSpacing(paper.template)!)
            for x in [Metrics.legalMarginX * mm, (Metrics.legalMarginX + Metrics.legalMarginGap) * mm] {
                lines.append(PaperLine(from: Point(x, 0), to: Point(x, h), role: .margin))
            }
        case .calligraphy:
            let height = 2 * Metrics.calligraphyExtender + Metrics.calligraphyXHeight
            let x0 = Metrics.staffSide * mm, x1 = w - Metrics.staffSide * mm
            let run = height * Metrics.calligraphySlant * mm
            let limit = h - Metrics.ruleBottomMin * mm
            var i = 0
            while true {
                let top = Metrics.staffTop + Double(i) * Metrics.calligraphyPitch
                let y0 = top * mm, y1 = (top + height) * mm
                if y1 > limit { break }
                i += 1
                // Tiles: skip the writing lines out of reach (the filter below would drop them one by one).
                if let v = visibleRect, y1 < v.minY - 1 || y0 > v.maxY + 1 { continue }
                let waist = (top + Metrics.calligraphyExtender) * mm
                let base = (top + Metrics.calligraphyExtender + Metrics.calligraphyXHeight) * mm
                for (y, role) in [(y0, PaperLineRole.gridMinor), (waist, .grid), (base, .cornell), (y1, .gridMinor)] {
                    lines.append(PaperLine(from: Point(x0, y), to: Point(x1, y), role: role))
                }
                var k = 0
                while true {
                    let x = (Metrics.staffSide + Double(k) * Metrics.calligraphySlantStep) * mm
                    if x + run > x1 { break }
                    lines.append(PaperLine(from: Point(x, y1), to: Point(x + run, y0), role: .gridMinor))
                    k += 1
                }
            }
        case .isometric:
            let step = Metrics.dotSpacing * mm
            let row = step * Metrics.isoRow
            let cx = w / 2, cy = h / 2
            let m = Int((cy / row).rounded(.down)), n = Int((cx / step).rounded(.down))
            var (r0, r1, k0, k1) = (-m, m, -n - 1, n + 1)
            if let v = visibleRect {
                (r0, r1) = latticeRange(origin: cy, step: row, from: v.minY, to: v.maxY, minIndex: -m, maxIndex: m)
                (k0, k1) = latticeRange(origin: cx, step: step, from: v.minX, to: v.maxX, minIndex: -n - 1, maxIndex: n + 1)
            }
            let f = thinning(rows: r1 - r0 + 1, cols: k1 - k0 + 1)
            if r0 <= r1 && k0 <= k1 {
                for r in r0...r1 where r % f == 0 {
                    let y = cy + Double(r) * row
                    let shift = r % 2 != 0 ? 0.5 : 0
                    for k in k0...k1 where k % f == 0 {
                        let x = cx + (Double(k) + shift) * step
                        if x >= 0 && x <= w { dots.append(PaperDot(center: Point(x, y), radius: Metrics.dotRadius)) }
                    }
                }
            }
        }
        if let v = visibleRect {
            let reach = 0.5 * PaperLineRole.allCases.map(lineWidth(for:)).max()!
            let (minX, maxX, minY, maxY) = (v.minX - reach, v.maxX + reach, v.minY - reach, v.maxY + reach)
            lines = lines.filter { l in
                min(l.from.x, l.to.x) <= maxX && max(l.from.x, l.to.x) >= minX
                    && min(l.from.y, l.to.y) <= maxY && max(l.from.y, l.to.y) >= minY
            }
        }
        return PaperLayout(size: paper.pageSize, lines: lines, dots: dots)
    }

    /// Display items of the paper layer, in the paper's colors: one `stroke` per line role (all lines of that role
    /// as subpaths, roles in order of their first line), then one `fill` with every dot (circles as four cubic
    /// Béziers, `circlePath`). The paper fill itself is the display list's `background`.
    public static func items(for paper: PaperSpec, visibleRect: Rect? = nil) -> [DisplayItem] {
        let layout = layout(for: paper, visibleRect: visibleRect)
        let colors = PaperPalette.colors(for: paper.color)
        var order: [PaperLineRole] = []
        var paths: [PaperLineRole: [PathCommand]] = [:]
        for l in layout.lines {
            if paths[l.role] == nil { order.append(l.role); paths[l.role] = [] }
            paths[l.role]!.append(.move(l.from))
            paths[l.role]!.append(.line(l.to))
        }
        var items: [DisplayItem] = order.map { role in
            .stroke(VectorPath(commands: paths[role]!), LineStyle(color: lineColor(for: role, colors: colors), width: lineWidth(for: role)))
        }
        if !layout.dots.isEmpty {
            var cmds: [PathCommand] = []
            cmds.reserveCapacity(layout.dots.count * 6)
            for d in layout.dots { appendCircle(&cmds, center: d.center, radius: d.radius) }
            items.append(.fill(VectorPath(commands: cmds), Paint(color: colors.lines)))
        }
        return items
    }

    /// The paper of a page as a display list (background = paper color, paper layer = `items(for:)`).
    public static func displayList(for paper: PaperSpec) -> DisplayList {
        DisplayList(size: paper.pageSize, background: PaperPalette.colors(for: paper.color).paper, layers: [.paper: items(for: paper)])
    }

    /// Cubic Bézier circle constant (4/3 · (√2 − 1)).
    public static let kappa = 0.5522847498307936

    /// Appends a circle (move, four cubics clockwise from the rightmost point, close).
    public static func appendCircle(_ cmds: inout [PathCommand], center c: Point, radius r: Double) {
        let k = kappa * r
        cmds.append(.move(Point(c.x + r, c.y)))
        cmds.append(.cubic(control1: Point(c.x + r, c.y + k), control2: Point(c.x + k, c.y + r), to: Point(c.x, c.y + r)))
        cmds.append(.cubic(control1: Point(c.x - k, c.y + r), control2: Point(c.x - r, c.y + k), to: Point(c.x - r, c.y)))
        cmds.append(.cubic(control1: Point(c.x - r, c.y - k), control2: Point(c.x - k, c.y - r), to: Point(c.x, c.y - r)))
        cmds.append(.cubic(control1: Point(c.x + k, c.y - r), control2: Point(c.x + r, c.y - k), to: Point(c.x + r, c.y)))
        cmds.append(.close)
    }

    /// A circle path.
    public static func circlePath(center: Point, radius: Double) -> VectorPath {
        var cmds: [PathCommand] = []
        appendCircle(&cmds, center: center, radius: radius)
        return VectorPath(commands: cmds)
    }
}
