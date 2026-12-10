import Foundation

/// Cached MathJax SVG → display items (vector paths), used by renderers and PDF export. A small SVG subset is
/// understood — what MathJax 3 writes with `fontCache: "none"`: `svg` (viewBox; nested ones with x/y/width/height),
/// `g`, `path`, `rect`, `line`, `circle`, `ellipse`, `polygon`, `polyline` and `text` (glyphs MathJax has no path for,
/// drawn as labels), attributes `transform` (matrix, translate, scale, rotate, skewX, skewY), `fill`, `stroke`,
/// `stroke-width`. Identical in the Kotlin core (conformance `math.items`).
public enum MathSVG {
    /// Width, height above the baseline and depth below it, in points at `fontSize`, from the root `viewBox`
    /// (MathJax units are 1/1000 em): width = vbW/1000·size, height = −vbY/1000·size, depth = (vbH + vbY)/1000·size,
    /// each rounded to 0.01. Nil when the SVG has no usable viewBox.
    public static func metrics(svg: String, fontSize: Double) -> (width: Double, height: Double, depth: Double)? {
        guard let vb = rootViewBox(svg) else { return nil }
        let r = DisplayListJSON.round2
        return (r(vb.w / 1000 * fontSize), r(-vb.y / 1000 * fontSize), r((vb.h + vb.y) / 1000 * fontSize))
    }

    /// Whether the metrics are within what a stored text element accepts (`MathCache(json:)`: width and height in
    /// 0…`Limits.maxCoordinate`, depth within ±`Limits.maxCoordinate`).
    public static func storable(_ math: MathCache) -> Bool {
        (0...Limits.maxCoordinate).contains(math.width) && (0...Limits.maxCoordinate).contains(math.height)
            && (-Limits.maxCoordinate...Limits.maxCoordinate).contains(math.depth)
    }

    /// `math` with its metrics recomputed for `fontSize` (nil when its SVG has no viewBox).
    public static func rescaled(_ math: MathCache, fontSize: Double) -> MathCache? {
        guard let m = metrics(svg: math.svg, fontSize: fontSize) else { return nil }
        var out = math
        out.width = m.width; out.height = m.height; out.depth = m.depth
        return out
    }

    /// Display items of a cached formula placed with its top-left at `origin` (points), scaled so the viewBox
    /// spans `math.width` × (`math.height` + `math.depth`). `currentColor` (MathJax's default) is `color`; explicit
    /// colors (`\color{…}`) are kept.
    public static func items(_ math: MathCache, origin: Point, color: RGBAColor) -> [DisplayItem] {
        guard let doc = parsed(math.svg), doc.viewBox.w > 0 || doc.viewBox.h > 0 else { return [] }
        let vb = doc.viewBox
        let scale: Double
        if vb.w > 0 && math.width > 0 { scale = math.width / vb.w }
        else if vb.h > 0 { scale = (math.height + math.depth) / vb.h }
        else { return [] }
        let place = AffineTransform.translation(-vb.x, -vb.y)
            .concatenating(.scale(scale, scale))
            .concatenating(.translation(origin.x, origin.y))
        return doc.shapes.compactMap { shape in shape.item(placing: place, color: color, scale: scale) }
    }

    // MARK: Parsed SVG (cached: renderers ask for the same formulas every frame)

    struct Shape {
        enum Kind { case fill(VectorPath, String?), stroke(VectorPath, String?, Double), text(String, Point, Double, String?) }
        var kind: Kind

        var commandCount: Int {
            switch kind {
            case .fill(let p, _), .stroke(let p, _, _): return p.commands.count
            case .text: return 1
            }
        }

        func item(placing t: AffineTransform, color: RGBAColor, scale: Double) -> DisplayItem? {
            switch kind {
            case .fill(let path, let fill):
                return .fill(transformed(path, t), Paint(color: MathSVG.color(fill, current: color)))
            case .stroke(let path, let stroke, let width):
                return .stroke(transformed(path, t), LineStyle(color: MathSVG.color(stroke, current: color), width: width * scale))
            case .text(let text, let baseline, let size, let fill):
                let p = t.apply(baseline)
                let s = size * scale
                let w = Double(text.unicodeScalars.count) * 0.6 * s
                return .label(text: text, frame: Rect(x: p.x, y: p.y - s * 0.8, w: max(w, s), h: s),
                              size: s, color: MathSVG.color(fill, current: color), weight: 400)
            }
        }
    }

    struct Document {
        var viewBox: Rect
        var shapes: [Shape]
    }

    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cache: [String: Document] = [:]
    nonisolated(unsafe) private static var cacheOrder: [String] = []

    static func parsed(_ svg: String) -> Document? {
        cacheLock.lock()
        if let d = cache[svg] { cacheLock.unlock(); return d }
        cacheLock.unlock()
        guard let d = parse(svg) else { return nil }
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if cache[svg] == nil {
            cache[svg] = d
            cacheOrder.append(svg)
            if cacheOrder.count > 256 { cache[cacheOrder.removeFirst()] = nil }
        }
        return d
    }

    static func transformed(_ path: VectorPath, _ t: AffineTransform) -> VectorPath {
        VectorPath(commands: path.commands.map { c in
            switch c {
            case .move(let p): return .move(t.apply(p))
            case .line(let p): return .line(t.apply(p))
            case .quad(let c1, let p): return .quad(control: t.apply(c1), to: t.apply(p))
            case .cubic(let c1, let c2, let p): return .cubic(control1: t.apply(c1), control2: t.apply(c2), to: t.apply(p))
            case .close: return .close
            }
        }, fillRule: path.fillRule)
    }

    /// `#rgb`, `#rrggbb`, `rgb(r,g,b)`, a few named colors; nil, `currentColor` or anything else → `current`.
    static func color(_ value: String?, current: RGBAColor) -> RGBAColor {
        guard var v = value?.trimmingCharacters(in: .whitespaces).lowercased(), !v.isEmpty, v != "currentcolor" else { return current }
        if v.hasPrefix("#") {
            if v.count == 4 { v = "#" + v.dropFirst().map { "\($0)\($0)" }.joined() }
            return RGBAColor(hex: v) ?? current
        }
        if v.hasPrefix("rgb(") && v.hasSuffix(")") {
            let parts = v.dropFirst(4).dropLast().split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) ?? -1 }
            if parts.count == 3, parts.allSatisfy({ (0...255).contains($0) }) {
                return RGBAColor(r: UInt8(parts[0]), g: UInt8(parts[1]), b: UInt8(parts[2]))
            }
            return current
        }
        if let hex = namedColors[v] { return RGBAColor(hex: hex)! }
        return current
    }

    /// The color names of TeX's `color` package (MathJax writes them verbatim) plus CSS basics.
    static let namedColors: [String: String] = [
        "black": "#000000", "white": "#FFFFFF", "red": "#FF0000", "green": "#008000", "blue": "#0000FF",
        "cyan": "#00FFFF", "magenta": "#FF00FF", "yellow": "#FFFF00", "gray": "#808080", "grey": "#808080",
        "orange": "#FFA500", "purple": "#800080", "brown": "#A52A2A", "lime": "#00FF00", "navy": "#000080",
        "teal": "#008080", "olive": "#808000", "maroon": "#800000", "silver": "#C0C0C0", "pink": "#FFC0CB",
        "violet": "#EE82EE", "darkgray": "#A9A9A9", "lightgray": "#D3D3D3",
    ]

    // MARK: Parsing

    struct Style {
        var transform: AffineTransform = .identity
        var fill: String? = "currentColor"
        var stroke: String? = nil
        var strokeWidth: Double = 1
    }

    static func rootViewBox(_ svg: String) -> Rect? {
        var scanner = XMLScanner(svg)
        while let token = scanner.next() {
            if case .open(let name, let attrs, _) = token, name == "svg" { return attrs["viewBox"].flatMap(parseViewBox) }
        }
        return nil
    }

    static func parseViewBox(_ s: String) -> Rect? {
        let n = SVGNumbers.list(s)
        guard n.count == 4, n[2] >= 0, n[3] >= 0 else { return nil }
        return Rect(x: n[0], y: n[1], w: n[2], h: n[3])
    }

    /// Budget of one SVG (hostile caches arrive in `.libreta` files; MathJax's own output stays far below): nesting
    /// depth, elements and path commands. An SVG over any of them is not drawn (`parse` gives nil) and is dropped from
    /// a text box's `math` when the element is stored or imported (`withinBudget`), so it is typeset again or shown
    /// as TeX. Parsing is linear in the SVG's size.
    public static let maxDepth = 512
    public static let maxElements = 100_000
    public static let maxPathCommands = 1_000_000

    enum ParseFailure: Error { case noViewBox, overBudget }

    /// False when `svg` exceeds the parsing budget (`maxDepth`, `maxElements`, `maxPathCommands`). An SVG without a
    /// root viewBox is within budget (it simply draws nothing).
    public static func withinBudget(_ svg: String) -> Bool {
        if case .failure(.overBudget) = parseChecked(svg) { return false }
        return true
    }

    static func parse(_ svg: String) -> Document? {
        if case .success(let d) = parseChecked(svg) { return d }
        return nil
    }

    static func parseChecked(_ svg: String) -> Result<Document, ParseFailure> {
        var scanner = XMLScanner(svg)
        var stack: [(name: String, style: Style)] = []
        // Open elements per name: a close tag that matches nothing open is ignored in O(1), and one that matches pops
        // what it closes (each element is popped once), so closing is linear overall.
        var openCount: [String: Int] = [:]
        var shapes: [Shape] = []
        var root: Rect?
        var textStart: (style: Style, attrs: [String: String])?
        var textContent = ""
        var elements = 0
        var commands = 0
        while let token = scanner.next() {
            switch token {
            case .open(let name, let attrs, let selfClosing):
                elements += 1
                guard elements <= maxElements else { return .failure(.overBudget) }
                var style = stack.last?.style ?? Style()
                if name == "svg" {
                    let vb = attrs["viewBox"].flatMap(parseViewBox)
                    if root == nil {
                        guard let vb else { return .failure(.noViewBox) }
                        root = vb
                    } else if let vb, vb.w > 0, vb.h > 0 {
                        // Nested viewport: x, y, width, height (user units) showing viewBox.
                        let x = SVGNumbers.length(attrs["x"]) ?? 0, y = SVGNumbers.length(attrs["y"]) ?? 0
                        let w = SVGNumbers.length(attrs["width"]) ?? vb.w, h = SVGNumbers.length(attrs["height"]) ?? vb.h
                        let local = AffineTransform.translation(-vb.x, -vb.y).concatenating(.scale(w / vb.w, h / vb.h))
                            .concatenating(.translation(x, y))
                        style.transform = local.concatenating(style.transform)
                    }
                }
                apply(attrs, to: &style)
                if name == "text" {
                    textStart = (style, attrs)
                    textContent = ""
                } else {
                    let added = shapesOf(name, attrs, style)
                    for shape in added { commands += shape.commandCount }
                    guard commands <= maxPathCommands else { return .failure(.overBudget) }
                    shapes += added
                }
                if !selfClosing {
                    guard stack.count < maxDepth else { return .failure(.overBudget) }
                    stack.append((name, style))
                    openCount[name, default: 0] += 1
                } else if name == "text" { textStart = nil }
            case .close(let name):
                if name == "text", let t = textStart {
                    let content = textContent.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !content.isEmpty {
                        let x = SVGNumbers.length(t.attrs["x"]) ?? 0, y = SVGNumbers.length(t.attrs["y"]) ?? 0
                        let size = SVGNumbers.length(t.attrs["font-size"]) ?? 1000
                        // Scale of the text's transform (glyphs keep their aspect).
                        let s = t.style.transform.scaleFactor
                        shapes.append(Shape(kind: .text(content, t.style.transform.apply(Point(x, y)), size * s, t.style.fill)))
                    }
                    textStart = nil
                }
                // Pops up to and including the innermost open element of that name (none open: ignored).
                if openCount[name, default: 0] > 0 {
                    while let top = stack.popLast() {
                        openCount[top.name, default: 1] -= 1
                        if top.name == name { break }
                    }
                }
            case .text(let s):
                if textStart != nil { textContent += s }
            }
        }
        guard let root else { return .failure(.noViewBox) }
        return .success(Document(viewBox: root, shapes: shapes))
    }

    static func apply(_ attrs: [String: String], to style: inout Style) {
        if let t = attrs["transform"], let m = SVGNumbers.transform(t) { style.transform = m.concatenating(style.transform) }
        if let f = attrs["fill"] { style.fill = f == "none" ? nil : f }
        if let s = attrs["stroke"] { style.stroke = s == "none" ? nil : s }
        if let w = attrs["stroke-width"], let v = SVGNumbers.length(w) { style.strokeWidth = v }
    }

    static func shapesOf(_ name: String, _ a: [String: String], _ style: Style) -> [Shape] {
        var path: VectorPath?
        var fillable = true
        switch name {
        case "path":
            path = a["d"].map { SVGPathParser.parse($0) }
        case "rect":
            let x = SVGNumbers.length(a["x"]) ?? 0, y = SVGNumbers.length(a["y"]) ?? 0
            let w = SVGNumbers.length(a["width"]) ?? 0, h = SVGNumbers.length(a["height"]) ?? 0
            if w > 0, h > 0 { path = VectorPath.polygon([Point(x, y), Point(x + w, y), Point(x + w, y + h), Point(x, y + h)]) }
        case "line":
            let p0 = Point(SVGNumbers.length(a["x1"]) ?? 0, SVGNumbers.length(a["y1"]) ?? 0)
            let p1 = Point(SVGNumbers.length(a["x2"]) ?? 0, SVGNumbers.length(a["y2"]) ?? 0)
            path = VectorPath(commands: [.move(p0), .line(p1)])
            fillable = false
        case "circle", "ellipse":
            let cx = SVGNumbers.length(a["cx"]) ?? 0, cy = SVGNumbers.length(a["cy"]) ?? 0
            let rx = SVGNumbers.length(a["rx"] ?? a["r"]) ?? 0, ry = SVGNumbers.length(a["ry"] ?? a["r"]) ?? 0
            if rx > 0, ry > 0 {
                let k = PaperGeometry.kappa
                path = VectorPath(commands: [
                    .move(Point(cx + rx, cy)),
                    .cubic(control1: Point(cx + rx, cy + k * ry), control2: Point(cx + k * rx, cy + ry), to: Point(cx, cy + ry)),
                    .cubic(control1: Point(cx - k * rx, cy + ry), control2: Point(cx - rx, cy + k * ry), to: Point(cx - rx, cy)),
                    .cubic(control1: Point(cx - rx, cy - k * ry), control2: Point(cx - k * rx, cy - ry), to: Point(cx, cy - ry)),
                    .cubic(control1: Point(cx + k * rx, cy - ry), control2: Point(cx + rx, cy - k * ry), to: Point(cx + rx, cy)),
                    .close,
                ])
            }
        case "polygon", "polyline":
            let n = SVGNumbers.list(a["points"] ?? "")
            var pts: [Point] = []
            var i = 0
            while i + 1 < n.count { pts.append(Point(n[i], n[i + 1])); i += 2 }
            if pts.count >= 2 {
                if name == "polygon" { path = VectorPath.polygon(pts) } else {
                    path = VectorPath(commands: [.move(pts[0])] + pts.dropFirst().map { .line($0) })
                }
            }
        default:
            return []
        }
        guard let p = path, !p.isEmpty else { return [] }
        let placed = transformed(p, style.transform)
        var out: [Shape] = []
        if fillable, style.fill != nil { out.append(Shape(kind: .fill(placed, style.fill))) }
        if let s = style.stroke, style.strokeWidth > 0 {
            out.append(Shape(kind: .stroke(placed, s, style.strokeWidth * style.transform.scaleFactor)))
        }
        return out
    }
}

/// Number lists, lengths and transforms of SVG attributes.
enum SVGNumbers {
    /// Numbers separated by whitespace and/or commas (SVG number syntax, e.g. `1e-3`, `.5.5`, `-1-2`).
    static func list(_ s: String) -> [Double] {
        var p = SVGPathParser.Cursor(Array(s.utf8))
        var out: [Double] = []
        while true {
            p.skipSeparators()
            guard let n = p.number() else { break }
            out.append(n)
        }
        return out
    }

    /// A length in user units (`px` / no unit); nil for other units or garbage.
    static func length(_ s: String?) -> Double? {
        guard var v = s?.trimmingCharacters(in: .whitespaces), !v.isEmpty else { return nil }
        if v.hasSuffix("px") { v.removeLast(2) }
        var c = SVGPathParser.Cursor(Array(v.utf8))
        guard let n = c.number(), c.atEnd else { return nil }
        return n
    }

    /// An SVG transform list (applied right to left, as SVG does).
    static func transform(_ s: String) -> AffineTransform? {
        var result = AffineTransform.identity
        var rest = Substring(s)
        while let open = rest.firstIndex(of: "(") {
            let name = rest[..<open].trimmingCharacters(in: CharacterSet(charactersIn: " ,\t\n\r"))
            guard let close = rest[open...].firstIndex(of: ")") else { return nil }
            let args = list(String(rest[rest.index(after: open)..<close]))
            rest = rest[rest.index(after: close)...]
            let m: AffineTransform
            switch name {
            case "matrix":
                guard args.count == 6 else { return nil }
                m = AffineTransform(a: args[0], b: args[1], c: args[2], d: args[3], tx: args[4], ty: args[5])
            case "translate":
                guard !args.isEmpty else { return nil }
                m = .translation(args[0], args.count > 1 ? args[1] : 0)
            case "scale":
                guard !args.isEmpty else { return nil }
                m = .scale(args[0], args.count > 1 ? args[1] : args[0])
            case "rotate":
                guard !args.isEmpty else { return nil }
                let r = AffineTransform.rotation(args[0] * .pi / 180)
                if args.count == 3 {
                    m = AffineTransform.translation(-args[1], -args[2]).concatenating(r).concatenating(.translation(args[1], args[2]))
                } else { m = r }
            case "skewX":
                guard args.count == 1 else { return nil }
                m = AffineTransform(a: 1, b: 0, c: tan(args[0] * .pi / 180), d: 1, tx: 0, ty: 0)
            case "skewY":
                guard args.count == 1 else { return nil }
                m = AffineTransform(a: 1, b: tan(args[0] * .pi / 180), c: 0, d: 1, tx: 0, ty: 0)
            default:
                return nil
            }
            // "A B" means apply B first, then A.
            result = m.concatenating(result)
        }
        return result
    }
}

/// SVG path data (`d`) → `VectorPath` (absolute coordinates; H/V/S/T expanded; arcs as cubic Béziers).
enum SVGPathParser {
    struct Cursor {
        let b: [UInt8]
        var i = 0
        init(_ b: [UInt8]) { self.b = b }

        var atEnd: Bool { i >= b.count }

        mutating func skipSeparators() {
            while i < b.count, b[i] == 0x20 || b[i] == 0x2C || b[i] == 0x09 || b[i] == 0x0A || b[i] == 0x0D || b[i] == 0x0C { i += 1 }
        }

        /// One SVG number at the cursor, or nil (cursor unchanged).
        mutating func number() -> Double? {
            let start = i
            var j = i
            if j < b.count, b[j] == 0x2B || b[j] == 0x2D { j += 1 }
            var digits = 0
            while j < b.count, (0x30...0x39).contains(b[j]) { j += 1; digits += 1 }
            if j < b.count, b[j] == 0x2E {
                j += 1
                while j < b.count, (0x30...0x39).contains(b[j]) { j += 1; digits += 1 }
            }
            guard digits > 0 else { return nil }
            if j < b.count, b[j] == 0x65 || b[j] == 0x45 {
                var k = j + 1
                if k < b.count, b[k] == 0x2B || b[k] == 0x2D { k += 1 }
                var ed = 0
                while k < b.count, (0x30...0x39).contains(b[k]) { k += 1; ed += 1 }
                if ed > 0 { j = k }
            }
            guard let v = Double(String(decoding: b[start..<j], as: UTF8.self)), v.isFinite else { return nil }
            i = j
            return v
        }

        /// An arc flag (`0` / `1`, may be followed directly by the next number).
        mutating func flag() -> Bool? {
            skipSeparators()
            guard i < b.count, b[i] == 0x30 || b[i] == 0x31 else { return nil }
            defer { i += 1 }
            return b[i] == 0x31
        }
    }

    static func parse(_ d: String) -> VectorPath {
        var c = Cursor(Array(d.utf8))
        var cmds: [PathCommand] = []
        var cur = Point.zero, start = Point.zero
        var lastCubic: Point?, lastQuad: Point?
        var command: UInt8 = 0
        func nums(_ n: Int) -> [Double]? {
            var out: [Double] = []
            for _ in 0..<n {
                c.skipSeparators()
                guard let v = c.number() else { return nil }
                out.append(v)
            }
            return out
        }
        while true {
            c.skipSeparators()
            if c.atEnd { break }
            let ch = c.b[c.i]
            if (0x41...0x5A).contains(ch) || (0x61...0x7A).contains(ch) {
                command = ch
                c.i += 1
                if ch == 0x5A || ch == 0x7A { // Z
                    cmds.append(.close); cur = start; lastCubic = nil; lastQuad = nil
                    continue
                }
            } else if command == 0 || command == 0x5A || command == 0x7A {
                break
            }
            let rel = command >= 0x61
            func pt(_ x: Double, _ y: Double) -> Point { rel ? Point(cur.x + x, cur.y + y) : Point(x, y) }
            switch command | 0x20 {
            case 0x6D: // m
                guard let n = nums(2) else { return VectorPath(commands: cmds) }
                cur = pt(n[0], n[1]); start = cur
                cmds.append(.move(cur))
                command = rel ? 0x6C : 0x4C // subsequent pairs are lines
                lastCubic = nil; lastQuad = nil
            case 0x6C: // l
                guard let n = nums(2) else { return VectorPath(commands: cmds) }
                cur = pt(n[0], n[1]); cmds.append(.line(cur)); lastCubic = nil; lastQuad = nil
            case 0x68: // h
                guard let n = nums(1) else { return VectorPath(commands: cmds) }
                cur = Point(rel ? cur.x + n[0] : n[0], cur.y); cmds.append(.line(cur)); lastCubic = nil; lastQuad = nil
            case 0x76: // v
                guard let n = nums(1) else { return VectorPath(commands: cmds) }
                cur = Point(cur.x, rel ? cur.y + n[0] : n[0]); cmds.append(.line(cur)); lastCubic = nil; lastQuad = nil
            case 0x63: // c
                guard let n = nums(6) else { return VectorPath(commands: cmds) }
                let c1 = pt(n[0], n[1]), c2 = pt(n[2], n[3]), p = pt(n[4], n[5])
                cmds.append(.cubic(control1: c1, control2: c2, to: p)); cur = p; lastCubic = c2; lastQuad = nil
            case 0x73: // s
                guard let n = nums(4) else { return VectorPath(commands: cmds) }
                let c1 = lastCubic.map { Point(2 * cur.x - $0.x, 2 * cur.y - $0.y) } ?? cur
                let c2 = pt(n[0], n[1]), p = pt(n[2], n[3])
                cmds.append(.cubic(control1: c1, control2: c2, to: p)); cur = p; lastCubic = c2; lastQuad = nil
            case 0x71: // q
                guard let n = nums(4) else { return VectorPath(commands: cmds) }
                let c1 = pt(n[0], n[1]), p = pt(n[2], n[3])
                cmds.append(.quad(control: c1, to: p)); cur = p; lastQuad = c1; lastCubic = nil
            case 0x74: // t
                guard let n = nums(2) else { return VectorPath(commands: cmds) }
                let c1 = lastQuad.map { Point(2 * cur.x - $0.x, 2 * cur.y - $0.y) } ?? cur
                let p = pt(n[0], n[1])
                cmds.append(.quad(control: c1, to: p)); cur = p; lastQuad = c1; lastCubic = nil
            case 0x61: // a
                guard let r = nums(3), let large = c.flag(), let sweep = c.flag(), let e = nums(2) else { return VectorPath(commands: cmds) }
                let p = pt(e[0], e[1])
                cmds += arc(from: cur, to: p, rx: r[0], ry: r[1], rotation: r[2], large: large, sweep: sweep)
                cur = p; lastCubic = nil; lastQuad = nil
            default:
                return VectorPath(commands: cmds)
            }
        }
        return VectorPath(commands: cmds)
    }

    /// SVG elliptical arc (endpoint parameterization, F.6 of the SVG spec) as cubic Béziers (≤ 90° each).
    static func arc(from p0: Point, to p1: Point, rx rxIn: Double, ry ryIn: Double, rotation: Double, large: Bool, sweep: Bool) -> [PathCommand] {
        var rx = abs(rxIn), ry = abs(ryIn)
        if p0 == p1 { return [] }
        if rx == 0 || ry == 0 { return [.line(p1)] }
        let phi = rotation * .pi / 180
        let cphi = cos(phi), sphi = sin(phi)
        let dx = (p0.x - p1.x) / 2, dy = (p0.y - p1.y) / 2
        let x1 = cphi * dx + sphi * dy, y1 = -sphi * dx + cphi * dy
        let lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
        if lambda > 1 { let s = sqrt(lambda); rx *= s; ry *= s }
        let num = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        let den = rx * rx * y1 * y1 + ry * ry * x1 * x1
        var coef = den == 0 ? 0 : sqrt(max(0, num / den))
        if large == sweep { coef = -coef }
        let cxp = coef * rx * y1 / ry, cyp = -coef * ry * x1 / rx
        let cx = cphi * cxp - sphi * cyp + (p0.x + p1.x) / 2
        let cy = sphi * cxp + cphi * cyp + (p0.y + p1.y) / 2
        func angle(_ ux: Double, _ uy: Double, _ vx: Double, _ vy: Double) -> Double {
            atan2(ux * vy - uy * vx, ux * vx + uy * vy)
        }
        let theta1 = angle(1, 0, (x1 - cxp) / rx, (y1 - cyp) / ry)
        var delta = angle((x1 - cxp) / rx, (y1 - cyp) / ry, (-x1 - cxp) / rx, (-y1 - cyp) / ry)
        if !sweep && delta > 0 { delta -= 2 * .pi } else if sweep && delta < 0 { delta += 2 * .pi }
        let segments = max(1, Int((abs(delta) / (.pi / 2)).rounded(.up)))
        let step = delta / Double(segments)
        let t = 4.0 / 3.0 * tan(step / 4)
        var out: [PathCommand] = []
        var a = theta1
        func point(_ ang: Double) -> Point {
            let x = rx * cos(ang), y = ry * sin(ang)
            return Point(cx + cphi * x - sphi * y, cy + sphi * x + cphi * y)
        }
        func deriv(_ ang: Double) -> Point {
            let x = -rx * sin(ang), y = ry * cos(ang)
            return Point(cphi * x - sphi * y, sphi * x + cphi * y)
        }
        for i in 0..<segments {
            let b = a + step
            let pa = point(a), pb = i == segments - 1 ? p1 : point(b)
            let da = deriv(a), db = deriv(b)
            out.append(.cubic(control1: Point(pa.x + t * da.x, pa.y + t * da.y), control2: Point(pb.x - t * db.x, pb.y - t * db.y), to: pb))
            a = b
        }
        return out
    }
}

/// A minimal XML tokenizer for MathJax's SVG (elements, attributes, text, the five entities and numeric references;
/// comments, CDATA and processing instructions are skipped).
struct XMLScanner {
    enum Token { case open(String, [String: String], selfClosing: Bool), close(String), text(String) }

    let s: [UInt8]
    var i = 0

    init(_ text: String) { s = Array(text.utf8) }

    mutating func next() -> Token? {
        while i < s.count {
            if s[i] == 0x3C { // <
                if hasPrefix("<!--") { skip(past: "-->"); continue }
                if hasPrefix("<![CDATA[") { skip(past: "]]>"); continue }
                if hasPrefix("<?") || hasPrefix("<!") { skip(past: ">"); continue }
                if i + 1 < s.count, s[i + 1] == 0x2F { // </
                    i += 2
                    let name = readName()
                    skip(past: ">")
                    return .close(name)
                }
                i += 1
                let name = readName()
                var attrs: [String: String] = [:]
                var selfClosing = false
                while i < s.count {
                    skipSpace()
                    guard i < s.count else { break }
                    if s[i] == 0x3E { i += 1; break }
                    if s[i] == 0x2F { selfClosing = true; i += 1; continue }
                    let key = readName()
                    if key.isEmpty { i += 1; continue }
                    skipSpace()
                    var value = ""
                    if i < s.count, s[i] == 0x3D {
                        i += 1
                        skipSpace()
                        if i < s.count, s[i] == 0x22 || s[i] == 0x27 {
                            let q = s[i]
                            i += 1
                            let start = i
                            while i < s.count, s[i] != q { i += 1 }
                            value = Self.decodeEntities(String(decoding: s[start..<min(i, s.count)], as: UTF8.self))
                            i += 1
                        }
                    }
                    attrs[key] = value
                }
                return .open(name, attrs, selfClosing: selfClosing)
            }
            let start = i
            while i < s.count, s[i] != 0x3C { i += 1 }
            return .text(Self.decodeEntities(String(decoding: s[start..<i], as: UTF8.self)))
        }
        return nil
    }

    func hasPrefix(_ p: String) -> Bool {
        var k = i
        for c in p.utf8 {
            guard k < s.count, s[k] == c else { return false }
            k += 1
        }
        return true
    }

    mutating func skip(past p: String) {
        let u = Array(p.utf8)
        while i < s.count {
            if s[i] == u[0], i + u.count <= s.count {
                var k = 1
                while k < u.count, s[i + k] == u[k] { k += 1 }
                if k == u.count { i += u.count; return }
            }
            i += 1
        }
    }

    mutating func skipSpace() { while i < s.count, s[i] == 0x20 || s[i] == 0x09 || s[i] == 0x0A || s[i] == 0x0D { i += 1 } }

    mutating func readName() -> String {
        let start = i
        while i < s.count {
            let c = s[i]
            if c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x3E || c == 0x2F || c == 0x3D { break }
            i += 1
        }
        return String(decoding: s[start..<i], as: UTF8.self)
    }

    /// `&name;` → its character for the five XML entities and numeric references (`&#65;`, `&#x41;`); anything else
    /// stays literal. Names are at most 10 characters, so a `;` is looked for only that far (linear in the text).
    static func decodeEntities(_ t: String) -> String {
        guard t.utf8.contains(0x26) else { return t }
        let b = Array(t.utf8)
        var out: [UInt8] = []
        out.reserveCapacity(b.count)
        var i = 0
        while i < b.count {
            guard b[i] == 0x26 else { out.append(b[i]); i += 1; continue }
            var semi = -1
            var j = i + 1
            while j < b.count, j <= i + 11 {
                if b[j] == 0x3B { semi = j; break }
                j += 1
            }
            if semi >= 0, let r = entity(String(decoding: b[(i + 1)..<semi], as: UTF8.self)) {
                out += r.utf8
                i = semi + 1
            } else {
                out.append(0x26)
                i += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    static func entity(_ name: String) -> String? {
        switch name {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        default:
            if name.hasPrefix("#x") || name.hasPrefix("#X"), let v = UInt32(name.dropFirst(2), radix: 16), let u = Unicode.Scalar(v) {
                return String(Character(u))
            } else if name.hasPrefix("#"), let v = UInt32(name.dropFirst()), let u = Unicode.Scalar(v) {
                return String(Character(u))
            }
            return nil
        }
    }
}
