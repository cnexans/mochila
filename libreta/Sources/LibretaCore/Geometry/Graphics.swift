import Foundation

// Drawing primitives shared by Ink (stroke outlines), Render (display lists), Paper, Covers, Math and PDF export.
// Platform renderers (CoreGraphics, Android Canvas) translate them 1:1.

/// sRGB color with straight (non-premultiplied) alpha, written `#RRGGBBAA` (or `#RRGGBB` = opaque) in JSON.
public struct RGBAColor: Hashable, Sendable, CustomStringConvertible {
    public var r: UInt8, g: UInt8, b: UInt8, a: UInt8

    public init(r: UInt8, g: UInt8, b: UInt8, a: UInt8 = 255) { self.r = r; self.g = g; self.b = b; self.a = a }

    /// Parses `#RRGGBB` or `#RRGGBBAA` (hex digits in either case). Nil when malformed.
    public init?(hex: String) {
        let u = Array(hex.utf8)
        guard u.first == UInt8(ascii: "#"), u.count == 7 || u.count == 9 else { return nil }
        func byte(_ i: Int) -> UInt8? {
            func nib(_ c: UInt8) -> UInt8? {
                switch c {
                case 0x30...0x39: return c - 0x30
                case 0x41...0x46: return c - 0x41 + 10
                case 0x61...0x66: return c - 0x61 + 10
                default: return nil
                }
            }
            guard let h = nib(u[i]), let l = nib(u[i + 1]) else { return nil }
            return h << 4 | l
        }
        guard let r = byte(1), let g = byte(3), let b = byte(5) else { return nil }
        let a = u.count == 9 ? byte(7) : 255
        guard let a else { return nil }
        self.init(r: r, g: g, b: b, a: a)
    }

    /// `#RRGGBBAA`, uppercase hex (the canonical form stored by the core).
    public var hex: String { String(format: "#%02X%02X%02X%02X", r, g, b, a) }
    /// `#RRGGBB`, uppercase, alpha dropped.
    public var hexRGB: String { String(format: "#%02X%02X%02X", r, g, b) }
    public var description: String { hex }

    public static let black = RGBAColor(r: 0, g: 0, b: 0)
    public static let white = RGBAColor(r: 255, g: 255, b: 255)
    public static let clear = RGBAColor(r: 0, g: 0, b: 0, a: 0)

    /// True for `#RRGGBB` / `#RRGGBBAA`.
    public static func isValid(_ hex: String) -> Bool { RGBAColor(hex: hex) != nil }
}

/// One command of a vector path (absolute page coordinates).
public enum PathCommand: Hashable, Sendable {
    case move(Point)
    case line(Point)
    case quad(control: Point, to: Point)
    case cubic(control1: Point, control2: Point, to: Point)
    case close
}

/// Fill rule of a filled path.
public enum FillRule: String, Hashable, Sendable {
    case nonZero = "nonzero"
    case evenOdd = "evenodd"
}

/// A vector path: a list of subpaths built from `PathCommand`s.
public struct VectorPath: Hashable, Sendable {
    public var commands: [PathCommand]
    public var fillRule: FillRule

    public init(commands: [PathCommand] = [], fillRule: FillRule = .nonZero) {
        self.commands = commands
        self.fillRule = fillRule
    }

    /// Closed polygon through `points`.
    public static func polygon(_ points: [Point], fillRule: FillRule = .nonZero) -> VectorPath {
        guard let first = points.first else { return VectorPath(fillRule: fillRule) }
        var cmds: [PathCommand] = [.move(first)]
        cmds.reserveCapacity(points.count + 1)
        for p in points.dropFirst() { cmds.append(.line(p)) }
        cmds.append(.close)
        return VectorPath(commands: cmds, fillRule: fillRule)
    }

    public var isEmpty: Bool { commands.isEmpty }

    /// Bounding box of every point of the path, control points included (conservative).
    public var controlBounds: Rect? {
        Rect.bounding(commands.flatMap { c -> [Point] in
            switch c {
            case .move(let p), .line(let p): return [p]
            case .quad(let c1, let p): return [c1, p]
            case .cubic(let c1, let c2, let p): return [c1, c2, p]
            case .close: return []
            }
        })
    }
}

/// How a fill composes with what is below it.
public enum BlendMode: String, Hashable, Sendable {
    case normal
    /// Highlighter: drawn below all ink with multiply (docs/SPEC.md "Ink").
    case multiply
}

/// Procedural texture modulating a fill's alpha (the pencil grain). `seed` makes it deterministic per stroke; the
/// noise function itself is defined by the Ink part of the core (`InkGeometry.grainAlpha`).
public struct GrainTexture: Hashable, Sendable {
    public var seed: UInt64
    /// Grain cell size in points.
    public var scale: Double
    /// 0 = no grain, 1 = full grain.
    public var strength: Double
    /// Local pressure and shade of a pencil stroke (nil: uniform). Renderers need nothing else:
    /// `InkGeometry.grainAlpha` applies it.
    public var pressure: GrainPressure?

    public init(seed: UInt64, scale: Double, strength: Double, pressure: GrainPressure? = nil) {
        self.seed = seed; self.scale = scale; self.strength = strength; self.pressure = pressure
    }
}

/// A factor along a stroke's centerline (the pencil's local pressure and shade, `InkGeometry.pencilPressure`), looked
/// up at a page point: the factor of the nearest point of the nearest centerline segment (interpolated between its
/// two samples; the lowest segment index wins ties), among the segments whose box grown by `reach` holds the point;
/// 1 where none does. With `shades`, the local shade is looked up the same way (nil where no segment is near). Segments are bucketed in a grid of square cells (side `max(4, 2 × reach)`, doubled until there
/// are at most 256 a side) over the samples' box grown by `reach`, so a lookup costs a few segments.
public final class GrainPressure: Hashable, @unchecked Sendable {
    public let xs: [Double], ys: [Double], factors: [Double]
    /// Pencil shade (0…1) per sample, or nil when the grain strength is uniform.
    public let shades: [Double]?
    public let reach: Double
    let minX: Double, minY: Double, cell: Double
    let cols: Int, rows: Int
    let buckets: [[Int32]]

    public init(xs: [Double], ys: [Double], factors: [Double], shades: [Double]? = nil, reach: Double) {
        self.xs = xs; self.ys = ys; self.factors = factors; self.shades = shades
        let r = reach.isFinite ? max(reach, 0) : 0
        self.reach = r
        var lx = Double.infinity, ly = Double.infinity, hx = -Double.infinity, hy = -Double.infinity
        for i in 0..<xs.count { lx = min(lx, xs[i]); ly = min(ly, ys[i]); hx = max(hx, xs[i]); hy = max(hy, ys[i]) }
        guard !xs.isEmpty, lx.isFinite, ly.isFinite, hx.isFinite, hy.isFinite else {
            minX = 0; minY = 0; cell = 1; cols = 0; rows = 0; buckets = []
            return
        }
        minX = lx - r; minY = ly - r
        let w = hx - lx + 2 * r, h = hy - ly + 2 * r
        var c = max(4, 2 * r)
        while (w / c).rounded(.down) + 1 > 256 || (h / c).rounded(.down) + 1 > 256 { c *= 2 }
        cell = c
        cols = Int((w / c).rounded(.down)) + 1; rows = Int((h / c).rounded(.down)) + 1
        var b = [[Int32]](repeating: [], count: cols * rows)
        let segments = max(xs.count - 1, 1)
        for s in 0..<segments {
            let e = min(s + 1, xs.count - 1)
            let c0 = Int(((min(xs[s], xs[e]) - r - minX) / c).rounded(.down)), c1 = Int(((max(xs[s], xs[e]) + r - minX) / c).rounded(.down))
            let r0 = Int(((min(ys[s], ys[e]) - r - minY) / c).rounded(.down)), r1 = Int(((max(ys[s], ys[e]) + r - minY) / c).rounded(.down))
            for row in max(0, r0)...min(rows - 1, r1) {
                for col in max(0, c0)...min(cols - 1, c1) { b[row * cols + col].append(Int32(s)) }
            }
        }
        buckets = b
    }

    /// The factor at a page point (see the type's documentation).
    public func factor(x: Double, y: Double) -> Double { sample(x: x, y: y).factor }

    /// The factor and, with `shades`, the shade at a page point (shade nil where no segment is near).
    public func sample(x: Double, y: Double) -> (factor: Double, shade: Double?) {
        guard cols > 0, x.isFinite, y.isFinite else { return (1, nil) }
        let col = ((x - minX) / cell).rounded(.down), row = ((y - minY) / cell).rounded(.down)
        guard col >= 0, row >= 0, col < Double(cols), row < Double(rows) else { return (1, nil) }
        var best = Double.infinity, value = 1.0
        var shade: Double?
        for s32 in buckets[Int(row) * cols + Int(col)] {
            let s = Int(s32), e = min(s + 1, xs.count - 1)
            let ax = xs[s], ay = ys[s], dx = xs[e] - ax, dy = ys[e] - ay
            let l2 = dx * dx + dy * dy
            var t = 0.0
            if l2 > 0 { t = InkMath.clamp(((x - ax) * dx + (y - ay) * dy) / l2, 0, 1) }
            let px = ax + dx * t - x, py = ay + dy * t - y
            let d = px * px + py * py
            if d < best {
                best = d
                value = factors[s] + (factors[e] - factors[s]) * t
                if let sh = shades { shade = sh[s] + (sh[e] - sh[s]) * t }
            }
        }
        return (value, shade)
    }

    public static func == (a: GrainPressure, b: GrainPressure) -> Bool {
        a === b || (a.xs == b.xs && a.ys == b.ys && a.factors == b.factors && a.shades == b.shades && a.reach == b.reach)
    }

    public func hash(into h: inout Hasher) {
        h.combine(xs.count)
        h.combine(xs.first); h.combine(ys.first); h.combine(factors.first)
    }
}

/// Paint of a filled path.
public struct Paint: Hashable, Sendable {
    public var color: RGBAColor
    /// Extra opacity multiplied with `color.a` (0…1).
    public var opacity: Double
    public var blend: BlendMode
    public var grain: GrainTexture?

    public init(color: RGBAColor, opacity: Double = 1, blend: BlendMode = .normal, grain: GrainTexture? = nil) {
        self.color = color; self.opacity = opacity; self.blend = blend; self.grain = grain
    }
}

/// Stroke (outline) style for lines drawn by width rather than filled (paper rules, cover details).
public struct LineStyle: Hashable, Sendable {
    public var color: RGBAColor
    public var width: Double
    /// Dash pattern lengths in points (empty = solid).
    public var dash: [Double]

    public init(color: RGBAColor, width: Double, dash: [Double] = []) {
        self.color = color; self.width = width; self.dash = dash
    }
}
