import Foundation

// Covers (docs/SPEC.md "Covers"): 16 vector designs with color variants, deterministic (seeded) patterns, optional
// title label; look per the NewNotebook / Library mockups. Identical in the Kotlin core (conformance/covers/).
//
// Geometry is defined on the mockup's 190-pt-wide preview: `u = W / 190` scales every pattern, so a cover looks
// the same at any size (the pattern just repeats more or less vertically with the page's aspect ratio). Numbers
// that would need trigonometry are written as literals so both cores use the same doubles.

/// One selectable color of a cover design.
public struct CoverVariant: Hashable, Sendable {
    /// `#RRGGBB` stored in `CoverSpec.color`.
    public var color: String
    /// Spanish name (accessibility label), e.g. "Verde".
    public var name: String
    public init(color: String, name: String) { self.color = color; self.name = name }
}

/// Full palette of a variant (internal: base fill, accents).
struct CoverPalette: Hashable {
    var name: String
    /// `#RRGGBB` (the variant's `CoverSpec.color`).
    var color: String
    var base: RGBAColor
    var accents: [RGBAColor]
}

public enum CoverRenderer {
    /// Cover aspect used by the library grid and the new-notebook preview (width / height of the page size).
    public static func coverSize(for paper: PaperSpec, width: Double) -> Size {
        Size(width: width, height: width * paper.height / paper.width)
    }

    /// Color variants of a design, first = the default (classic designs: their single color; `photo` / `none`:
    /// none).
    public static func variants(for design: CoverDesign) -> [CoverVariant] {
        palettes(for: design).map { CoverVariant(color: $0.color, name: $0.name) }
    }

    /// Default color of a design (`CoverSpec.color` when the user picks it).
    public static func defaultColor(for design: CoverDesign) -> String {
        palettes(for: design).first?.color ?? "#4A4A4F"
    }

    /// Ink color of the title label: for classic designs and leather the cover color, `darkened` (up to 4 times) while
    /// its luma `2126 r + 7152 g + 722 b` exceeds 1 000 000 (≈ 100 of 255); else #2A2A2A.
    public static func titleColor(for cover: CoverSpec) -> RGBAColor {
        if cover.design.isClassic || cover.design == .leather {
            let base = palette(for: cover).base
            // Light covers (mustard, pink, custom pastels): the color darkened until it reads on the cream label.
            // Luma in integers: 2126 r + 7152 g + 722 b over 10000 (no linearization).
            var c = base
            for _ in 0..<4 where 2126 * Int(c.r) + 7152 * Int(c.g) + 722 * Int(c.b) > 1_000_000 { c = darkened(c) }
            return c
        }
        return RGBAColor(hex: "#2A2A2A")!
    }

    /// Display list of a cover at `size` (all items in the `content` layer, clipped to the cover shape: rounded
    /// corners, 4/190 W on the spine side and 10/190 W on the other):
    /// background color, pattern (seeded by design and color, never random), spine shading, elastic band (classic
    /// designs), stitched border (leather), title label when `cover.showTitle`.
    /// `photo` draws the image asset to fill the cover (cropped to its aspect when `imageSize`, in pixels, is
    /// given; stretched otherwise); `none` has a clear background and only the title label: the caller draws the
    /// first page below it.
    public static func displayList(cover: CoverSpec, title: String, size: Size, imageSize: Size? = nil) -> DisplayList {
        let w = size.width, h = size.height
        let u = w / 190
        if cover.design == .none {
            var items: [DisplayItem] = []
            if cover.showTitle, let label = titleLabel(cover: cover, title: title, size: size) { items += label }
            return DisplayList(size: size, background: .clear, layers: [.content: items])
        }
        let pal = palette(for: cover)
        var items: [DisplayItem] = []
        items.append(.fill(rectPath(Rect(x: 0, y: 0, w: w, h: h)), Paint(color: pal.base)))
        var rng = CoverRandom(seed: CoverRandom.seed("\(cover.design.rawValue)|\(pal.color)"))
        switch cover.design {
        case .classicGreen, .classicBlue, .classicRed, .classicMustard, .classicGray, .classicPink, .leather, .none:
            break
        case .photo:
            if let asset = cover.imageAssetId {
                items.append(.image(assetId: asset, frame: Rect(x: 0, y: 0, w: w, h: h), rotation: 0,
                                    crop: imageSize.map { aspectFillCrop(image: $0, target: size) }))
            }
        case .linen:
            items += linen(w: w, h: h, u: u)
        case .kraft:
            items += kraft(w: w, h: h, u: u, rng: &rng, fiber: pal.accents[0])
        case .geometric:
            items += geometric(w: w, h: h, u: u, a: pal.accents[0], b: pal.accents[1])
        case .waves:
            items += waves(w: w, h: h, u: u)
        case .dots:
            items += polkaDots(w: w, h: h, u: u, color: pal.accents[0])
        case .stripes:
            items += stripes(w: w, h: h, u: u, color: pal.accents[0])
        case .terrazzo:
            items += terrazzo(w: w, h: h, u: u, rng: &rng, colors: pal.accents)
        case .gingham:
            items += gingham(w: w, h: h, u: u, color: pal.accents[0])
        case .gradient:
            items += gradient(w: w, h: h, stops: pal.accents)
        }
        // Spine shading (inset 9 px of black at 20 % in the mockup).
        items.append(.fill(rectPath(Rect(x: 0, y: 0, w: 9 * u, h: h)), Paint(color: RGBAColor(r: 0, g: 0, b: 0, a: 51))))
        if cover.design.isClassic {
            // Elastic band: 7 px wide, 26 px from the right edge, the cover color darkened to 64 %.
            items.append(.fill(rectPath(Rect(x: w - 33 * u, y: 0, w: 7 * u, h: h)), Paint(color: darkened(pal.base))))
        }
        if cover.design == .leather {
            // Stitched border: a dashed line 5 px inside the edge.
            let inset = 5.5 * u
            let r = Rect(x: inset, y: inset, w: w - 2 * inset, h: h - 2 * inset)
            items.append(.stroke(rectPath(r), LineStyle(color: pal.accents[0], width: 1 * u, dash: [4 * u, 2.5 * u])))
        }
        if cover.showTitle, let label = titleLabel(cover: cover, title: title, size: size) { items += label }
        let shape = coverShape(size)
        return DisplayList(size: size, background: .clear, layers: [.content: [.clipped(shape, items)]])
    }

    // MARK: Palettes

    static func c(_ hex: String) -> RGBAColor { RGBAColor(hex: hex)! }

    static func palettes(for design: CoverDesign) -> [CoverPalette] {
        func p(_ name: String, _ color: String, _ base: String, _ accents: [String] = []) -> CoverPalette {
            CoverPalette(name: name, color: color, base: c(base), accents: accents.map(c))
        }
        switch design {
        case .classicGreen: return [p("Verde", "#2F4A3A", "#2F4A3A")]
        case .classicBlue: return [p("Azul", "#23395B", "#23395B")]
        case .classicRed: return [p("Rojo", "#8E2C2C", "#8E2C2C")]
        case .classicMustard: return [p("Mostaza", "#C99A2E", "#C99A2E")]
        case .classicGray: return [p("Gris", "#4A4A4F", "#4A4A4F")]
        case .classicPink: return [p("Rosa", "#D99AA5", "#D99AA5")]
        case .linen: return [
            p("Natural", "#CBBFA6", "#CBBFA6"), p("Salvia", "#A9B8A4", "#A9B8A4"),
            p("Cielo", "#B4C3D3", "#B4C3D3"), p("Rosado", "#D9B8AC", "#D9B8AC"),
        ]
        case .kraft: return [
            p("Kraft", "#B8875A", "#B8875A", ["#3C1E0A2E"]), p("Tostado", "#8C6A4F", "#8C6A4F", ["#2414082E"]),
            p("Claro", "#CDB48F", "#CDB48F", ["#5A3C1E2E"]), p("Gris", "#8E8B84", "#8E8B84", ["#2020202E"]),
        ]
        case .leather: return [
            p("Marrón", "#6B3E26", "#6B3E26", ["#C9A27E"]), p("Negro", "#2B2B2E", "#2B2B2E", ["#A8A29A"]),
            p("Borgoña", "#5A1F24", "#5A1F24", ["#C99A8E"]), p("Azul marino", "#22364F", "#22364F", ["#A9B6C6"]),
        ]
        case .geometric: return [
            p("Azul noche", "#1F3B4D", "#1F3B4D", ["#E0B25A", "#5E8C8A"]), p("Ciruela", "#3B2A40", "#3B2A40", ["#E0B25A", "#C8553D"]),
            p("Bosque", "#2B3D2F", "#2B3D2F", ["#D9C27A", "#7FA07A"]), p("Grafito", "#333336", "#333336", ["#E0B25A", "#8A9AA8"]),
        ]
        case .waves: return [
            p("Petróleo", "#2E5E6E", "#2E5E6E"), p("Índigo", "#3C4F7A", "#3C4F7A"),
            p("Malva", "#6E4A5E", "#6E4A5E"), p("Musgo", "#4F6B4A", "#4F6B4A"),
        ]
        case .dots: return [
            p("Teja", "#B4533C", "#E8D9C4", ["#B4533C"]), p("Azul", "#2B59C3", "#E6E9EF", ["#2B59C3"]),
            p("Verde", "#2F4A3A", "#E4E6DA", ["#2F4A3A"]), p("Negro", "#1C1C1E", "#F1EDE4", ["#1C1C1E"]),
        ]
        case .stripes: return [
            p("Azul", "#2B59C3", "#F1EDE4", ["#2B59C3"]), p("Teja", "#C8553D", "#F1EDE4", ["#C8553D"]),
            p("Verde", "#2F4A3A", "#F1EDE4", ["#2F4A3A"]), p("Negro", "#1C1C1E", "#F1EDE4", ["#1C1C1E"]),
        ]
        case .terrazzo: return [
            p("Claro", "#ECE6DC", "#ECE6DC", ["#C8553D", "#2F4A3A", "#E0B25A", "#5E6E8C"]),
            p("Rosado", "#F2E2D9", "#F2E2D9", ["#C8553D", "#8E2C2C", "#E0B25A", "#6B3E26"]),
            p("Menta", "#DDE7E1", "#DDE7E1", ["#2F4A3A", "#5E8C8A", "#E0B25A", "#23395B"]),
            p("Oscuro", "#3A3A3C", "#3A3A3C", ["#E0B25A", "#C8553D", "#ECE6DC", "#5E8C8A"]),
        ]
        case .gingham: return [
            p("Rojo", "#8E2C2C", "#F4F1EA", ["#8E2C2C73"]), p("Azul", "#23395B", "#F4F1EA", ["#23395B73"]),
            p("Verde", "#2F4A3A", "#F4F1EA", ["#2F4A3A73"]), p("Negro", "#1C1C1E", "#F4F1EA", ["#1C1C1E73"]),
        ]
        case .gradient: return [
            p("Atardecer", "#C8553D", "#C8553D", ["#F2B880", "#C8553D", "#5B2A45"]),
            p("Océano", "#2E6E8E", "#2E6E8E", ["#9AD1D4", "#2E6E8E", "#1B2A49"]),
            p("Bosque", "#3F7A4F", "#3F7A4F", ["#D8E2A0", "#3F7A4F", "#1E3326"]),
            p("Lavanda", "#7A5EA8", "#7A5EA8", ["#F0C6D8", "#7A5EA8", "#2C2546"]),
        ]
        case .photo: return []
        case .none: return []
        }
    }

    /// The palette of a cover: the variant whose color matches `cover.color` (case-insensitive), else the default
    /// variant with `cover.color` as its base (custom colors). `photo` / `none`: a dark gray base.
    static func palette(for cover: CoverSpec) -> CoverPalette {
        let all = palettes(for: cover.design)
        let color = (RGBAColor(hex: cover.color) ?? c("#4A4A4F")).hexRGB
        if let p = all.first(where: { $0.color == color }) { return p }
        guard var p = all.first else {
            return CoverPalette(name: "", color: color, base: cover.design == .photo ? c("#3A3A3C") : c(color), accents: [])
        }
        let custom = c(color)
        p.color = color
        switch cover.design {
        case .dots, .stripes:
            p.accents[0] = custom
        case .gingham:
            p.accents[0] = RGBAColor(r: custom.r, g: custom.g, b: custom.b, a: 0x73)
        case .gradient:
            p.base = custom
            p.accents[1] = custom
        default:
            p.base = custom
        }
        return p
    }

    /// `c` with each channel at 64 % (integer rounding: `(v · 64 + 50) / 100`).
    static func darkened(_ c: RGBAColor) -> RGBAColor {
        func d(_ v: UInt8) -> UInt8 { UInt8((Int(v) * 64 + 50) / 100) }
        return RGBAColor(r: d(c.r), g: d(c.g), b: d(c.b), a: c.a)
    }

    // MARK: Shapes

    static func rectPath(_ r: Rect) -> VectorPath {
        VectorPath(commands: [.move(Point(r.minX, r.minY)), .line(Point(r.maxX, r.minY)), .line(Point(r.maxX, r.maxY)),
                              .line(Point(r.minX, r.maxY)), .close])
    }

    static func appendRect(_ cmds: inout [PathCommand], _ r: Rect) {
        cmds += [.move(Point(r.minX, r.minY)), .line(Point(r.maxX, r.minY)), .line(Point(r.maxX, r.maxY)),
                 .line(Point(r.minX, r.maxY)), .close]
    }

    /// Rounded rectangle with radius `rl` on the left corners and `rr` on the right ones (cubic corners).
    public static func roundedRect(_ r: Rect, left rl: Double, right rr: Double) -> VectorPath {
        let k = 1 - PaperGeometry.kappa
        let x0 = r.minX, y0 = r.minY, x1 = r.maxX, y1 = r.maxY
        return VectorPath(commands: [
            .move(Point(x0 + rl, y0)),
            .line(Point(x1 - rr, y0)),
            .cubic(control1: Point(x1 - rr * k, y0), control2: Point(x1, y0 + rr * k), to: Point(x1, y0 + rr)),
            .line(Point(x1, y1 - rr)),
            .cubic(control1: Point(x1, y1 - rr * k), control2: Point(x1 - rr * k, y1), to: Point(x1 - rr, y1)),
            .line(Point(x0 + rl, y1)),
            .cubic(control1: Point(x0 + rl * k, y1), control2: Point(x0, y1 - rl * k), to: Point(x0, y1 - rl)),
            .line(Point(x0, y0 + rl)),
            .cubic(control1: Point(x0, y0 + rl * k), control2: Point(x0 + rl * k, y0), to: Point(x0 + rl, y0)),
            .close,
        ])
    }

    /// The cover outline (spine on the left).
    public static func coverShape(_ size: Size) -> VectorPath {
        let u = size.width / 190
        return roundedRect(Rect(x: 0, y: 0, w: size.width, h: size.height), left: 4 * u, right: 10 * u)
    }

    /// Crop (image px) that fills `target` with an image of `image` px, centered.
    public static func aspectFillCrop(image: Size, target: Size) -> Rect {
        guard image.width > 0, image.height > 0, target.width > 0, target.height > 0 else {
            return Rect(x: 0, y: 0, w: max(0, image.width), h: max(0, image.height))
        }
        let ta = target.width / target.height, ia = image.width / image.height
        if ia > ta {
            let w = image.height * ta
            return Rect(x: (image.width - w) / 2, y: 0, w: w, h: image.height)
        }
        let h = image.width / ta
        return Rect(x: 0, y: (image.height - h) / 2, w: image.width, h: h)
    }

    // MARK: Title label

    /// Cream label (#F5EFE0, radius 3 px) at x 28 px, y 44/254 of the height, 118 px wide, with the title centered in
    /// it (weight 600). The font shrinks before the title is cut (review round 4): the first size of 13, 12.5, … 10 px
    /// at which the title wraps at spaces into at most two lines with no word wider than a line (estimated widths:
    /// 0.55 em per Unicode scalar) — so words are not broken in the middle; at 10 px it takes two lines and platforms
    /// wrap and ellipsize within the frame.
    static func titleLabel(cover: CoverSpec, title: String, size: Size) -> [DisplayItem]? {
        guard let text = Titles.sanitize(title), !text.isEmpty else { return nil }
        let u = size.width / 190
        let pad = 9 * u
        let inner = 118 * u - 2 * 8 * u
        let (fontSize, lines) = titleFit(text, inner: inner, u: u)
        let lineHeight = fontSize * 1.25
        let box = Rect(x: 28 * u, y: size.height * 44 / 254, w: 118 * u, h: lines * lineHeight + 2 * pad)
        let frame = Rect(x: box.x + 8 * u, y: box.y + pad, w: inner, h: lines * lineHeight)
        return [
            .fill(roundedRect(box, left: 3 * u, right: 3 * u), Paint(color: c("#F5EFE0"))),
            .label(text: text, frame: frame, size: fontSize, color: titleColor(for: cover), weight: 600),
        ]
    }

    /// Font size and line count of a cover title (`titleLabel`).
    static func titleFit(_ text: String, inner: Double, u: Double) -> (size: Double, lines: Double) {
        // Unicode scalars per word (split at U+0020).
        var words: [Int] = []
        var current = 0
        for s in text.unicodeScalars {
            if s == " " { if current > 0 { words.append(current) }; current = 0 } else { current += 1 }
        }
        if current > 0 { words.append(current) }
        for k in 0...6 {
            let fontSize = (13 - 0.5 * Double(k)) * u
            let em = 0.55 * fontSize
            var lines = 1
            var line = 0.0
            var fits = true
            for w in words {
                let width = Double(w) * em
                if width > inner { fits = false; break }
                if line == 0 {
                    line = width
                } else if line + em + width <= inner {
                    line += em + width
                } else {
                    lines += 1
                    line = width
                }
            }
            if fits && lines <= 2 { return (fontSize, Double(lines)) }
        }
        return (10 * u, 2)
    }

    // MARK: Patterns

    /// Linen: 1 px white (18 %) rows and 1 px black (8 %) columns every 3 px.
    static func linen(w: Double, h: Double, u: Double) -> [DisplayItem] {
        var rows: [PathCommand] = [], cols: [PathCommand] = []
        var k = 0
        while Double(k) * 3 * u < h { appendRect(&rows, Rect(x: 0, y: Double(k) * 3 * u, w: w, h: u)); k += 1 }
        k = 0
        while Double(k) * 3 * u < w { appendRect(&cols, Rect(x: Double(k) * 3 * u, y: 0, w: u, h: h)); k += 1 }
        return [.fill(VectorPath(commands: rows), Paint(color: RGBAColor(r: 255, g: 255, b: 255, a: 46))),
                .fill(VectorPath(commands: cols), Paint(color: RGBAColor(r: 0, g: 0, b: 0, a: 20)))]
    }

    /// Kraft: fiber specks (r 1.1 px) on a 5 × 7 px grid, each jittered by up to ±1.5 px (seeded).
    static func kraft(w: Double, h: Double, u: Double, rng: inout CoverRandom, fiber: RGBAColor) -> [DisplayItem] {
        var cmds: [PathCommand] = []
        var j = 0
        while Double(j) * 7 * u < h {
            var k = 0
            while Double(k) * 5 * u < w {
                let x = (Double(k) * 5 + 2.5 + (rng.next() * 3 - 1.5)) * u
                let y = (Double(j) * 7 + 3.5 + (rng.next() * 3 - 1.5)) * u
                PaperGeometry.appendCircle(&cmds, center: Point(x, y), radius: 1.1 * u)
                k += 1
            }
            j += 1
        }
        return [.fill(VectorPath(commands: cmds), Paint(color: fiber))]
    }

    /// Geometric: 22 px tiles; in each, the right triangle (center → right corners) in accent A and the left one in
    /// accent B (the mockup's conic gradient).
    static func geometric(w: Double, h: Double, u: Double, a: RGBAColor, b: RGBAColor) -> [DisplayItem] {
        let t = 22 * u
        var right: [PathCommand] = [], left: [PathCommand] = []
        var j = 0
        while Double(j) * t < h {
            var k = 0
            while Double(k) * t < w {
                let x0 = Double(k) * t, y0 = Double(j) * t
                let cx = x0 + t / 2, cy = y0 + t / 2
                right += [.move(Point(cx, cy)), .line(Point(x0 + t, y0)), .line(Point(x0 + t, y0 + t)), .close]
                left += [.move(Point(cx, cy)), .line(Point(x0, y0 + t)), .line(Point(x0, y0)), .close]
                k += 1
            }
            j += 1
        }
        return [.fill(VectorPath(commands: right), Paint(color: a)), .fill(VectorPath(commands: left), Paint(color: b))]
    }

    /// Waves: white (22 %) rings 2 px wide every 10 px, centered on the bottom-left corner.
    static func waves(w: Double, h: Double, u: Double) -> [DisplayItem] {
        let reach = w + h
        var cmds: [PathCommand] = []
        var k = 0
        while (9 + Double(k) * 10) * u < reach {
            PaperGeometry.appendCircle(&cmds, center: Point(0, h), radius: (9 + Double(k) * 10) * u)
            k += 1
        }
        return [.stroke(VectorPath(commands: cmds), LineStyle(color: RGBAColor(r: 255, g: 255, b: 255, a: 56), width: 2 * u))]
    }

    /// Polka dots: r 3 px every 14 px.
    static func polkaDots(w: Double, h: Double, u: Double, color: RGBAColor) -> [DisplayItem] {
        var cmds: [PathCommand] = []
        var j = 0
        while Double(j) * 14 * u < h {
            var k = 0
            while Double(k) * 14 * u < w {
                PaperGeometry.appendCircle(&cmds, center: Point((Double(k) * 14 + 7) * u, (Double(j) * 14 + 7) * u), radius: 3 * u)
                k += 1
            }
            j += 1
        }
        return [.fill(VectorPath(commands: cmds), Paint(color: color))]
    }

    /// Diagonal stripes ("\" direction) 5 px wide every 12 px, measured across the stripes.
    static func stripes(w: Double, h: Double, u: Double, color: RGBAColor) -> [DisplayItem] {
        // Along the x axis a band of width d across is d·√2 wide.
        let sqrt2 = 1.4142135623730951
        let period = 12 * u * sqrt2, band = 5 * u * sqrt2
        var cmds: [PathCommand] = []
        var k = Int((-h / period).rounded(.down)) - 1
        while Double(k) * period < w {
            let a0 = Double(k) * period, a1 = a0 + band
            cmds += [.move(Point(a0, 0)), .line(Point(a1, 0)), .line(Point(a1 + h, h)), .line(Point(a0 + h, h)), .close]
            k += 1
        }
        return [.fill(VectorPath(commands: cmds), Paint(color: color))]
    }

    /// Terrazzo: irregular chips (5–7 vertices, radius 1.5–4.5 px), about one per 290 px², seeded; colors cycle
    /// through the accents by a seeded choice.
    static func terrazzo(w: Double, h: Double, u: Double, rng: inout CoverRandom, colors: [RGBAColor]) -> [DisplayItem] {
        var byColor = Array(repeating: [PathCommand](), count: colors.count)
        let cell = 17.0 * u
        var j = 0
        while Double(j) * cell < h {
            var k = 0
            while Double(k) * cell < w {
                let cx = (Double(k) + rng.next()) * cell
                let cy = (Double(j) + rng.next()) * cell
                let radius = (1.5 + rng.next() * 3) * u
                let n = 5 + Int(rng.next() * 3)
                let which = Int(rng.next() * Double(colors.count)) % colors.count
                let rot = rng.next()
                var pts: [Point] = []
                for v in 0..<n {
                    let t = (Double(v) + rot) / Double(n)
                    let (s, c) = CoverRandom.unitCircle(t)
                    let r = radius * (0.65 + rng.next() * 0.35)
                    pts.append(Point(cx + c * r, cy + s * r))
                }
                byColor[which].append(.move(pts[0]))
                for p in pts.dropFirst() { byColor[which].append(.line(p)) }
                byColor[which].append(.close)
                k += 1
            }
            j += 1
        }
        return zip(byColor, colors).compactMap { cmds, color in
            cmds.isEmpty ? nil : .fill(VectorPath(commands: cmds), Paint(color: color))
        }
    }

    /// Gingham: 12 px cells; the top half of each row and the left half of each column in the check color
    /// (translucent, so crossings are darker).
    static func gingham(w: Double, h: Double, u: Double, color: RGBAColor) -> [DisplayItem] {
        let cell = 12 * u
        var rows: [PathCommand] = [], cols: [PathCommand] = []
        var k = 0
        while Double(k) * cell < h { appendRect(&rows, Rect(x: 0, y: Double(k) * cell, w: w, h: cell / 2)); k += 1 }
        k = 0
        while Double(k) * cell < w { appendRect(&cols, Rect(x: Double(k) * cell, y: 0, w: cell / 2, h: h)); k += 1 }
        return [.fill(VectorPath(commands: rows), Paint(color: color)), .fill(VectorPath(commands: cols), Paint(color: color))]
    }

    /// Bands of the gradient (no gradient primitive: 64 bands across the gradient line, each the color at its
    /// middle).
    static let gradientBands = 64

    /// Linear gradient at 160° (CSS: toward the bottom, slightly right) through three stops at 0, 55 % and 100 %.
    static func gradient(w: Double, h: Double, stops: [RGBAColor]) -> [DisplayItem] {
        // Direction (sin 160°, −cos 160°) in y-down coordinates.
        let dx = 0.3420201433256687, dy = 0.9396926207859084
        let length = abs(w * dx) + abs(h * dy)
        let cx = w / 2, cy = h / 2
        let px = -dy, py = dx // perpendicular
        let far = w + h
        var items: [DisplayItem] = []
        let n = gradientBands
        for i in 0..<n {
            let t0 = Double(i) / Double(n), t1 = Double(i + 1) / Double(n)
            let tm = (t0 + t1) / 2
            let color = gradientColor(stops: stops, positions: [0, 0.55, 1], t: tm)
            // Overlap bands by a hair so no seams show between them.
            let a = (t0 - 0.5) * length - (i == 0 ? far : 0.25)
            let b = (t1 - 0.5) * length + (i == n - 1 ? far : 0.25)
            let p0 = Point(cx + dx * a + px * far, cy + dy * a + py * far)
            let p1 = Point(cx + dx * a - px * far, cy + dy * a - py * far)
            let p2 = Point(cx + dx * b - px * far, cy + dy * b - py * far)
            let p3 = Point(cx + dx * b + px * far, cy + dy * b + py * far)
            items.append(.fill(VectorPath.polygon([p0, p1, p2, p3]), Paint(color: color)))
        }
        return items
    }

    /// sRGB interpolation, each channel `⌊v + 0.5⌋`.
    static func gradientColor(stops: [RGBAColor], positions: [Double], t: Double) -> RGBAColor {
        var i = 0
        while i < positions.count - 2 && t > positions[i + 1] { i += 1 }
        let f = max(0, min(1, (t - positions[i]) / (positions[i + 1] - positions[i])))
        func mix(_ a: UInt8, _ b: UInt8) -> UInt8 { UInt8((Double(a) + (Double(b) - Double(a)) * f + 0.5).rounded(.down)) }
        let a = stops[i], b = stops[i + 1]
        return RGBAColor(r: mix(a.r, b.r), g: mix(a.g, b.g), b: mix(a.b, b.b), a: mix(a.a, b.a))
    }
}

/// SplitMix64: the seeded generator of cover patterns (identical in the Kotlin core).
struct CoverRandom {
    var state: UInt64

    init(seed: UInt64) { state = seed }

    /// FNV-1a 64 of the UTF-8 bytes of `text`.
    static func seed(_ text: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in text.utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
        return h
    }

    mutating func nextUInt64() -> UInt64 {
        state = state &+ 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    /// Uniform in [0, 1): the top 53 bits.
    mutating func next() -> Double { Double(nextUInt64() >> 11) * 0x1.0p-53 }

    /// (sin, cos) of 2π·t from a 16-entry table with linear interpolation (no platform trigonometry, so both cores
    /// produce the same chips).
    static func unitCircle(_ t: Double) -> (Double, Double) {
        let f = (t - t.rounded(.down)) * 16
        let i = Int(f.rounded(.down)) % 16
        let r = f - Double(i)
        let a = table[i], b = table[(i + 1) % 16]
        return (a.0 + (b.0 - a.0) * r, a.1 + (b.1 - a.1) * r)
    }

    /// (sin, cos) of k · 22.5°.
    static let table: [(Double, Double)] = [
        (0, 1), (0.3826834323650898, 0.9238795325112867), (0.7071067811865476, 0.7071067811865476),
        (0.9238795325112867, 0.3826834323650898), (1, 0), (0.9238795325112867, -0.3826834323650898),
        (0.7071067811865476, -0.7071067811865476), (0.3826834323650898, -0.9238795325112867), (0, -1),
        (-0.3826834323650898, -0.9238795325112867), (-0.7071067811865476, -0.7071067811865476),
        (-0.9238795325112867, -0.3826834323650898), (-1, 0), (-0.9238795325112867, 0.3826834323650898),
        (-0.7071067811865476, 0.7071067811865476), (-0.3826834323650898, 0.9238795325112867),
    ]
}
