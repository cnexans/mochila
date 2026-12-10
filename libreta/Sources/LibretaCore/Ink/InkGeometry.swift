import Foundation

// Ink geometry of docs/SPEC.md "Ink" (contract: docs/CORE_API.md "Ink"). Points → outline polygon by tool → paint.
// Everything here is deterministic double-precision math (IEEE + sin/cos/atan2/sqrt/hypot only) so the Kotlin port
// gives the same outlines (conformance/ink: outlines rounded to 0.01 pt, tolerance 0.02 pt). When porting, keep the
// order of operations and the constants exactly.

/// Where an outline is drawn relative to other ink.
public enum InkLayer: String, Hashable, Sendable {
    /// Highlighter strokes: below every other ink stroke of the page, multiply blend.
    case highlighter
    /// Every other tool.
    case ink
}

/// The renderable result of one stroke: filled path(s) + paint.
public struct InkOutline: Hashable, Sendable {
    /// Filled outline in page coordinates, non-zero fill. Always ONE path (possibly made of several subpaths, all
    /// with the same orientation) so a translucent paint fills the union of the subpaths exactly once.
    public var paths: [VectorPath]
    public var paint: Paint
    public var layer: InkLayer
    /// Bounds of the inked area: the nib swept along the samples (contains every path point; only the control
    /// points of the round caps' cubic arcs may lie outside it).
    public var bounds: Rect

    public init(paths: [VectorPath], paint: Paint, layer: InkLayer, bounds: Rect) {
        self.paths = paths; self.paint = paint; self.layer = layer; self.bounds = bounds
    }

    public static let empty = InkOutline(paths: [], paint: Paint(color: .black), layer: .ink, bounds: .zero)
}

/// Per-tool parameters of the outline pipeline (docs/SPEC.md tool table).
public struct InkToolProfile: Hashable, Sendable {
    /// 0…1: how much pressure changes the width ((max − min) / 2 of the width factor; informative).
    public var thinning: Double
    /// 0…1: final smoothing on commit; `InkSmoothing` runs `round(smoothing × 4)` passes of a [1 2 1] / 4 filter.
    public var smoothing: Double
    /// 0…1: live streamline (input low-pass) of `InkStabilizer` at the default strength 0.5.
    public var streamline: Double
    /// Start/end taper lengths in multiples of the stroke width (0 = none). Applied only to strokes without
    /// pressure (mouse / finger): with a stylus the pressure ramp shapes the ends, and an erased stroke's cut ends
    /// keep their width.
    public var taperStart: Double
    public var taperEnd: Double
    /// Rounded caps at both ends (every tool but the chisel highlighter).
    public var roundCaps: Bool
    /// Width multiplier at pressure 0 and 1 (linear in between; 0.5 when the device reports no pressure).
    public var minWidthFactor: Double
    public var maxWidthFactor: Double

    public init(thinning: Double, smoothing: Double, streamline: Double, taperStart: Double, taperEnd: Double,
                roundCaps: Bool, minWidthFactor: Double, maxWidthFactor: Double) {
        self.thinning = thinning; self.smoothing = smoothing; self.streamline = streamline
        self.taperStart = taperStart; self.taperEnd = taperEnd; self.roundCaps = roundCaps
        self.minWidthFactor = minWidthFactor; self.maxWidthFactor = maxWidthFactor
    }
}

/// Stroke outline geometry (the heart of the ink pipeline: points → outline polygon by tool → paint).
///
/// Outline algorithm (perfect-freehand style, but local: the width at a sample depends only on that sample, so a
/// stroke split by the precise eraser or moved by the lasso keeps exactly the same ink):
/// 0. Non-finite samples are dropped. Pressure-less strokes of tools with taper get a synthetic pressure ramp
///    (`taperedPressures`), so their ends thin to the tool's minimum width exactly as a stylus stroke's would, and a
///    piece the precise eraser cuts keeps them. Sparse samples are filled in with a centripetal Catmull–Rom curve
///    (`densify`), so mouse, finger and fast strokes are not faceted.
/// 1. Each sample gets a nib: round tools a radius
///    `r = width / 2 × (min + (max − min) × pressure)` (pressure 0.5 when absent), pencil `r = width / 2 ×
///    (1 + 2 × shade(tilt))`; the highlighter a chisel rectangle (half length `width / 2`, half thickness
///    `width × chiselThickness / 2`) whose long axis is vertical, rotated clockwise by the sample's azimuth (for
///    highlighter strokes the azimuth slot holds the Pencil Pro barrel-roll angle, 0 without one).
/// 2. Samples closer than `minStep` to the previous kept sample are merged into it (radius = max).
/// 3. (No taper step: step 0 turned it into pressure.)
/// 4. The polyline is cut into pieces at turns of ≥ `splitTurnDegrees` and where an offset side would fold back
///    (curvature tighter than the nib). Each piece is a closed subpath: left offsets forward, end cap, right
///    offsets backward, start cap. Offsets use the bisector of the adjacent segment directions (one-sided at piece
///    ends). Round tools: on the convex side of a turn the vertex is rounded by a quadratic curve between the
///    midpoints of its two edges, on the concave side sides are straight chords (so the outline never leaves the
///    swept nib); caps are half circles (two cubic quarter arcs, κ = 0.5522847498307936). Chisel: offsets are the rectangle's support corners (an edge is
///    inserted when the support corner changes), sides and caps are straight lines.
/// 5. A single sample (or all merged into one) is a dot: a circle, or the chisel rectangle.
public enum InkGeometry {
    /// Samples closer than this (points) to the previous kept sample merge into it.
    public static let minStep = 0.025
    /// Turns of at least this angle (between consecutive segment directions) split the outline into pieces with
    /// round (or chisel) caps, which makes the join exact. Compared as `cos(turn) < 0.8660254037844387`.
    public static let splitTurnDegrees = 30.0
    static let splitTurnCos = 0.8660254037844387
    /// Smallest nib radius (points).
    public static let minRadius = 0.02
    /// Chisel thickness as a fraction of the highlighter width.
    public static let chiselThickness = 0.3
    /// Alpha byte of highlighter colors (0x59 ≈ 0.35, docs/SPEC.md tool table).
    public static let highlighterAlpha: UInt8 = 0x59
    /// Pencil shading: tilt (degrees from upright) where shading starts and where it is full (smoothstep between).
    public static let pencilShadeStart = 45.0
    public static let pencilShadeFull = 75.0
    /// Pencil grain cell size (points).
    public static let pencilGrainScale = 0.75
    static let kappa = 0.5522847498307936

    /// Three width presets per tool (points), shown in the contextual toolbar row ("Grosor fino / medio / grueso").
    public static func widthPresets(for tool: InkTool) -> [Double] {
        switch tool {
        case .ballpoint: return [0.8, 1.4, 2.2]
        case .fountain: return [1.0, 1.8, 2.8]
        case .pencil: return [1.0, 1.6, 2.6]
        case .marker: return [3, 5, 8]
        case .highlighter: return [8, 12, 18]
        }
    }

    /// Width range of the toolbar slider (points).
    public static let widthSliderRange: ClosedRange<Double> = 0.2...24

    /// Outline parameters of a tool.
    public static func profile(for tool: InkTool) -> InkToolProfile {
        switch tool {
        case .ballpoint:
            return InkToolProfile(thinning: 0.15, smoothing: 0.5, streamline: 0.35, taperStart: 0, taperEnd: 0,
                                  roundCaps: true, minWidthFactor: 0.85, maxWidthFactor: 1.15)
        case .fountain:
            return InkToolProfile(thinning: 0.6, smoothing: 0.5, streamline: 0.45, taperStart: 4, taperEnd: 6,
                                  roundCaps: true, minWidthFactor: 0.4, maxWidthFactor: 1.6)
        case .pencil:
            return InkToolProfile(thinning: 0, smoothing: 0.5, streamline: 0.3, taperStart: 0, taperEnd: 0,
                                  roundCaps: true, minWidthFactor: 1, maxWidthFactor: 1)
        case .marker:
            return InkToolProfile(thinning: 0.1, smoothing: 0.5, streamline: 0.4, taperStart: 0, taperEnd: 0,
                                  roundCaps: true, minWidthFactor: 0.9, maxWidthFactor: 1.1)
        case .highlighter:
            return InkToolProfile(thinning: 0, smoothing: 0.75, streamline: 0.5, taperStart: 0, taperEnd: 0,
                                  roundCaps: false, minWidthFactor: 1, maxWidthFactor: 1)
        }
    }

    /// The `#RRGGBBAA` to store for a color picked for `tool`: highlighters get alpha `highlighterAlpha` (0.35),
    /// other tools keep the color's alpha.
    public static func storedColor(_ color: RGBAColor, for tool: InkTool) -> String {
        var c = color
        if tool == .highlighter { c.a = highlighterAlpha }
        return c.hex
    }

    /// Pencil shading amount 0…1 for a tilt in degrees (0 = upright): smoothstep from `pencilShadeStart` to
    /// `pencilShadeFull`.
    public static func pencilShade(tilt: Double) -> Double {
        guard tilt.isFinite else { return 0 }
        return InkMath.smoothstep((tilt - pencilShadeStart) / (pencilShadeFull - pencilShadeStart))
    }

    /// Nib radius of a round tool at a sample, taper excluded (points).
    static func roundRadius(_ p: StrokePoint, width: Double, tool: InkTool, profile: InkToolProfile) -> Double {
        let half = width / 2
        var r: Double
        if tool == .pencil {
            r = half * (1 + 2 * pencilShade(tilt: p.tilt))
        } else {
            var pressure = 0.5
            if let pr = p.pressure, pr.isFinite { pressure = InkMath.clamp(pr, 0, 1) }
            r = half * (profile.minWidthFactor + (profile.maxWidthFactor - profile.minWidthFactor) * pressure)
        }
        return r < minRadius ? minRadius : r
    }

    /// Chisel half axes at a sample: A = half long axis vector, B = half thickness vector.
    static func chiselAxes(_ p: StrokePoint, width: Double) -> (ax: Double, ay: Double, bx: Double, by: Double) {
        let a = max(width / 2, minRadius), b = max(width * chiselThickness / 2, minRadius)
        let azimuth = p.azimuth.isFinite ? p.azimuth : 0
        let rad = azimuth * Double.pi / 180
        let s = sin(rad), c = cos(rad)
        return (-s * a, c * a, c * b, s * b)
    }

    /// How far from the centerline a stroke's ink can reach at a sample (taper ignored): the round nib's radius,
    /// or the chisel's half length. Used for hit-testing, the stroke eraser and lasso edge crossing.
    public static func reach(_ p: StrokePoint, style: StrokeStyle) -> Double {
        if style.tool == .highlighter { return max(style.width / 2, minRadius) }
        return roundRadius(p, width: style.width, tool: style.tool, profile: profile(for: style.tool))
    }

    // MARK: Outline

    struct Sample {
        var x: Double, y: Double, r: Double
        var ax: Double, ay: Double, bx: Double, by: Double
    }

    /// The outline of a stroke: nib per tool (pressure/tilt per the tool table), pieces and caps (see the type's
    /// documentation), paint (color, pencil grain/opacity, highlighter multiply, layer). `seed` drives the pencil
    /// grain (`seed(forElementId:)` for stored strokes). Deterministic; never throws (no finite sample →
    /// `InkOutline.empty`).
    public static func outline(points: [StrokePoint], style: StrokeStyle, seed: UInt64 = 0) -> InkOutline {
        let tool = style.tool
        guard style.width.isFinite, style.width > 0 else { return .empty }
        let finite = points.filter { $0.x.isFinite && $0.y.isFinite }
        guard !finite.isEmpty else { return .empty }
        let (dense, builder, _) = budgetedOutline(taperedPressures(finite, style: style), style: style)
        let path = VectorPath(commands: builder.commands, fillRule: .nonZero)
        var paint = paint(for: style, points: finite, seed: seed)
        if tool == .pencil, paint.grain != nil, let local = pencilPressure(dense, style: style) {
            paint.grain?.pressure = local.field
            paint.opacity = local.opacity
        }
        return InkOutline(paths: [path], paint: paint,
                          layer: tool == .highlighter ? .highlighter : .ink, bounds: builder.bounds.rect ?? .zero)
    }

    // MARK: Render budget

    /// Budget of one stroke's outline: `cost` = max(Σ|Δx|, Σ|Δy|)² / area, the edges' total extent along an axis
    /// (summed over the path's control polygon) squared over the outline's bounding area (each side at least 1 pt).
    /// It measures how many edges a rasterizer meets per scanline and how densely they overlap, which is what makes
    /// filling a non-zero path slow (review round 4: a 2000-sample scribble with large per-sample jumps took minutes
    /// in CoreGraphics). Real writing stays far below (a long hatching stroke ~5 000); a stroke over the budget is
    /// drawn from every k-th sample (`budgetedOutline`).
    public static let outlineCostBudget = 200_000.0

    /// `outlineCostBudget`'s cost of the commands of an outline with bounds `bounds`.
    static func outlineCost(_ commands: [PathCommand], bounds: Rect?) -> Double {
        guard let b = bounds else { return 0 }
        var ex = 0.0, ey = 0.0
        var cx = 0.0, cy = 0.0, sx = 0.0, sy = 0.0
        @inline(__always) func to(_ x: Double, _ y: Double) {
            ex += abs(x - cx); ey += abs(y - cy)
            cx = x; cy = y
        }
        for c in commands {
            switch c {
            case .move(let p): cx = p.x; cy = p.y; sx = p.x; sy = p.y
            case .line(let p): to(p.x, p.y)
            case .quad(let c1, let p): to(c1.x, c1.y); to(p.x, p.y)
            case .cubic(let c1, let c2, let p): to(c1.x, c1.y); to(c2.x, c2.y); to(p.x, p.y)
            case .close: to(sx, sy)
            }
        }
        let e = max(ex, ey)
        return e * e / (max(b.w, 1) * max(b.h, 1))
    }

    /// The outline of (tapered) points within `outlineCostBudget`: the whole stroke when its outline fits (always for
    /// real writing); otherwise the outline of every k-th sample (and the last), k = max(2, ⌈√(cost / budget)⌉), doubled
    /// until it fits or only the two ends are left. Returns the densified samples drawn (also the pencil's grain
    /// field), the built outline and k (1 = the whole stroke).
    static func budgetedOutline(_ tapered: [StrokePoint], style: StrokeStyle) -> (dense: [StrokePoint], builder: OutlineBuilder, step: Int) {
        let roll = style.tool == .highlighter
        func build(_ pts: [StrokePoint]) -> ([StrokePoint], OutlineBuilder) {
            let dense = densify(pts, roll: roll)
            var builder = OutlineBuilder(samples: outlineSamples(dense, style: style), chisel: roll)
            builder.build()
            return (dense, builder)
        }
        var (dense, builder) = build(tapered)
        let cost = outlineCost(builder.commands, bounds: builder.bounds.rect)
        guard cost > outlineCostBudget, tapered.count > 2 else { return (dense, builder, 1) }
        var k = max(2, Int((cost / outlineCostBudget).squareRoot().rounded(.up)))
        while true {
            var kept: [StrokePoint] = []
            kept.reserveCapacity(tapered.count / k + 2)
            var i = 0
            while i < tapered.count - 1 { kept.append(tapered[i]); i += k }
            kept.append(tapered[tapered.count - 1])
            (dense, builder) = build(kept)
            if kept.count <= 2 || outlineCost(builder.commands, bounds: builder.bounds.rect) <= outlineCostBudget {
                return (dense, builder, k)
            }
            k *= 2
        }
    }

    // MARK: Taper and sparse samples

    /// A pressure-less stroke (every sample without pressure) of a tool with taper, as the synthetic pressures that
    /// draw its taper: `pressure = 0.5 × ease(min(fStart, fEnd))`, `ease(t) = t(2 − t)`, `f = distance along the
    /// samples from that end / (taper × width)` (both tapers scaled down to fit strokes shorter than their sum). The
    /// nib then goes from the tool's minimum width at the ends to its pressure-less width (fountain: 0.4× → 1×).
    /// Other strokes are returned unchanged. The outline applies it before anything else, and the precise eraser
    /// stores it in the pieces it cuts, so erasing never re-tapers the remaining ink.
    public static func taperedPressures(_ points: [StrokePoint], style: StrokeStyle) -> [StrokePoint] {
        let prof = profile(for: style.tool)
        guard style.tool != .highlighter, prof.taperStart > 0 || prof.taperEnd > 0, points.count > 1,
              points.allSatisfy({ $0.pressure == nil }) else { return points }
        let width = style.width
        var dist = [Double](repeating: 0, count: points.count)
        for i in 1..<points.count {
            let dx = points[i].x - points[i - 1].x, dy = points[i].y - points[i - 1].y
            dist[i] = dist[i - 1] + ((dx.isFinite && dy.isFinite) ? InkMath.length(dx, dy) : 0)
        }
        let total = dist[points.count - 1]
        var ts = prof.taperStart * width, te = prof.taperEnd * width
        if ts + te > total, ts + te > 0 {
            let k = total / (ts + te)
            ts *= k; te *= k
        }
        var out = points
        for i in 0..<points.count {
            let fs = ts > 0 ? min(1, dist[i] / ts) : 1
            let fe = te > 0 ? min(1, (total - dist[i]) / te) : 1
            let f = min(fs, fe)
            out[i].pressure = 0.5 * (f * (2 - f))
        }
        return out
    }

    /// cos 8°, 2°, 15°, 30°: turn thresholds of `densify`.
    static let densifyTurnCos = 0.9902680687415704
    static let densifyGentleCos = 0.9993908270190958
    static let cos15 = 0.9659258262890683
    /// Turns of at least 60° are corners: `densify` keeps them sharp.
    static let cornerCos = 0.5
    /// `densify`: segments shorter than this (1 pt) are never filled in; longer than `densifyMaxGap` count gentler turns.
    static let densifyMinLength = 1.0
    public static let densifyMaxGap = 2.0
    static let densifyMaxSteps = 32

    /// Sparse samples filled in (step 0): a segment at least 1 pt long whose ends turn by more than 8° (more than
    /// 2° when it is longer than `densifyMaxGap` = 2 pt) becomes `n` pieces of the centripetal Catmull–Rom curve
    /// (α = 0.5, Barry–Goldman) through its samples P1, P2 and their neighbours P0, P3 (so each part of the curve
    /// depends on 4 samples only). A neighbour that is missing (stroke end), closer than `minStep`, or beyond a turn of
    /// 60° or more (a corner, kept sharp) is replaced by the mirror image of the segment's other sample. `n =
    /// min(32, max(2, ceil(length / 2), turn steps))`, turn steps 2 when every turn is under 15°, 4 under 30°, else 8
    /// (turns compared by their cosines). Inserted samples interpolate pressure (when both ends have one), tilt,
    /// azimuth (the shorter way round) and time linearly. Other segments are kept as they are. With `roll`
    /// (highlighter strokes, whose azimuth is the chisel's roll) a segment at least `2 × minStep` long whose roll
    /// changes by more than 8° also gets at least `ceil(|change| / 8°)` pieces (≤ 32), so the chisel turns gradually.
    public static func densify(_ pts: [StrokePoint], roll: Bool = false) -> [StrokePoint] {
        guard pts.count > 1 else { return pts }
        var out: [StrokePoint] = []
        out.reserveCapacity(pts.count)
        let minStep2 = minStep * minStep
        func far(_ a: StrokePoint, _ b: StrokePoint) -> Bool {
            let dx = b.x - a.x, dy = b.y - a.y
            return dx * dx + dy * dy >= minStep2
        }
        for i in 0..<(pts.count - 1) {
            let p1 = pts[i], p2 = pts[i + 1]
            out.append(p1)
            let len = InkMath.length(p2.x - p1.x, p2.y - p1.y)
            var dAz = p2.azimuth - p1.azimuth
            if dAz.isFinite { dAz -= 360 * ((dAz + 180) / 360).rounded(.down) }
            let rollSteps = roll && len >= 2 * minStep && abs(dAz) > 8 ? min(densifyMaxSteps, Int((abs(dAz) / 8).rounded(.up))) : 1
            guard len >= densifyMinLength || rollSteps > 1 else { continue }
            let vx = (p2.x - p1.x) / len, vy = (p2.y - p1.y) / len
            // Neighbours: real ones on smooth turns, mirrored ones at ends and corners.
            var c1 = 1.0, c2 = 1.0
            var q0: (x: Double, y: Double) = (2 * p1.x - p2.x, 2 * p1.y - p2.y)
            var q3: (x: Double, y: Double) = (2 * p2.x - p1.x, 2 * p2.y - p1.y)
            if i > 0, far(pts[i - 1], p1) {
                let p0 = pts[i - 1]
                let l = InkMath.length(p1.x - p0.x, p1.y - p0.y)
                let c = ((p1.x - p0.x) * vx + (p1.y - p0.y) * vy) / l
                if c > cornerCos { c1 = c; q0 = (p0.x, p0.y) }
            }
            if i + 2 < pts.count, far(p2, pts[i + 2]) {
                let p3 = pts[i + 2]
                let l = InkMath.length(p3.x - p2.x, p3.y - p2.y)
                let c = (vx * (p3.x - p2.x) + vy * (p3.y - p2.y)) / l
                if c > cornerCos { c2 = c; q3 = (p3.x, p3.y) }
            }
            let turn = min(c1, c2)
            var n = 1
            if len >= densifyMinLength && (turn < densifyTurnCos || (len > densifyMaxGap && turn < densifyGentleCos)) {
                let turnSteps = turn >= cos15 ? 2 : (turn >= splitTurnCos ? 4 : 8)
                n = min(densifyMaxSteps, max(2, max(Int((len / densifyMaxGap).rounded(.up)), turnSteps)))
            }
            n = max(n, rollSteps)
            guard n > 1 else { continue }
            let t0 = 0.0
            let t1 = t0 + InkMath.length(p1.x - q0.x, p1.y - q0.y).squareRoot()
            let t2 = t1 + len.squareRoot()
            let t3 = t2 + InkMath.length(q3.x - p2.x, q3.y - p2.y).squareRoot()
            for k in 1..<n {
                let u = Double(k) / Double(n)
                let t = t1 + (t2 - t1) * u
                let a1x = (t1 - t) / (t1 - t0) * q0.x + (t - t0) / (t1 - t0) * p1.x
                let a1y = (t1 - t) / (t1 - t0) * q0.y + (t - t0) / (t1 - t0) * p1.y
                let a2x = (t2 - t) / (t2 - t1) * p1.x + (t - t1) / (t2 - t1) * p2.x
                let a2y = (t2 - t) / (t2 - t1) * p1.y + (t - t1) / (t2 - t1) * p2.y
                let a3x = (t3 - t) / (t3 - t2) * p2.x + (t - t2) / (t3 - t2) * q3.x
                let a3y = (t3 - t) / (t3 - t2) * p2.y + (t - t2) / (t3 - t2) * q3.y
                let b1x = (t2 - t) / (t2 - t0) * a1x + (t - t0) / (t2 - t0) * a2x
                let b1y = (t2 - t) / (t2 - t0) * a1y + (t - t0) / (t2 - t0) * a2y
                let b2x = (t3 - t) / (t3 - t1) * a2x + (t - t1) / (t3 - t1) * a3x
                let b2y = (t3 - t) / (t3 - t1) * a2y + (t - t1) / (t3 - t1) * a3y
                let x = (t2 - t) / (t2 - t1) * b1x + (t - t1) / (t2 - t1) * b2x
                let y = (t2 - t) / (t2 - t1) * b1y + (t - t1) / (t2 - t1) * b2y
                var pressure: Double?
                if let a = p1.pressure, let b = p2.pressure { pressure = a + (b - a) * u }
                out.append(StrokePoint(x: x, y: y, pressure: pressure, tilt: p1.tilt + (p2.tilt - p1.tilt) * u,
                                       azimuth: p1.azimuth + dAz * u, time: p1.time + (p2.time - p1.time) * u))
            }
        }
        out.append(pts[pts.count - 1])
        return out
    }

    /// The pencil's local pressure and shade (nil when no sample has a pressure and the shade is uniform), with the
    /// opacity the outline's paint takes. Each (densified) sample draws its own opacity `o = (0.35 + 0.65 × p) ×
    /// (1 − 0.4 × s)` (p its pressure, 0.5 when absent; s its shade): the paint's opacity is the highest o, the field's
    /// factor at each sample is o / that opacity (≤ 1, so `grainAlpha` never clips it) and its shade gives the grain
    /// strength `0.4 + 0.3 × s` there. Every point thus draws with its own pressure and tilt, and the pieces left by
    /// the precise eraser draw exactly what they drew before (review round 3: the shade used to be the stroke's mean
    /// and the factors were relative to the mean, clipped at 1, so erasing re-shaded the remaining ink).
    static func pencilPressure(_ dense: [StrokePoint], style: StrokeStyle) -> (field: GrainPressure, opacity: Double)? {
        let hasPressure = dense.contains(where: { $0.pressure != nil })
        var shades: [Double] = []
        shades.reserveCapacity(dense.count)
        for p in dense { shades.append(pencilShade(tilt: p.tilt)) }
        let uniformShade = shades.allSatisfy { $0 == shades.first }
        guard !dense.isEmpty, hasPressure || !uniformShade else { return nil }
        var local: [Double] = []
        local.reserveCapacity(dense.count)
        var reach = 0.0, top = 0.0
        for (i, p) in dense.enumerated() {
            var pr = 0.5
            if let v = p.pressure, v.isFinite { pr = InkMath.clamp(v, 0, 1) }
            let o = (0.35 + 0.65 * pr) * (1 - 0.4 * shades[i])
            local.append(o)
            top = max(top, o)
            reach = max(reach, roundRadius(p, width: style.width, tool: .pencil, profile: profile(for: .pencil)))
        }
        let field = GrainPressure(xs: dense.map(\.x), ys: dense.map(\.y), factors: local.map { $0 / top },
                                  shades: uniformShade ? nil : shades, reach: reach)
        return (field, top)
    }

    /// Outline of a stored stroke element (nil for text/images). Throws when the blob is damaged.
    public static func outline(of element: Element) throws -> InkOutline? {
        guard case .stroke(let style, _) = element.content else { return nil }
        return outline(points: try element.strokePoints(), style: style, seed: grainSeed(of: element))
    }

    /// Nib samples after merging (steps 1–2 of the algorithm; `points` already tapered and densified).
    static func outlineSamples(_ points: [StrokePoint], style: StrokeStyle) -> [Sample] {
        let tool = style.tool, width = style.width
        let prof = profile(for: tool)
        let chisel = tool == .highlighter
        var out: [Sample] = []
        out.reserveCapacity(points.count)
        let minStep2 = minStep * minStep
        for p in points {
            var s = Sample(x: p.x, y: p.y, r: 0, ax: 0, ay: 0, bx: 0, by: 0)
            if chisel {
                let a = chiselAxes(p, width: width)
                s.ax = a.ax; s.ay = a.ay; s.bx = a.bx; s.by = a.by
                s.r = max(width / 2, minRadius)
            } else {
                s.r = roundRadius(p, width: width, tool: tool, profile: prof)
            }
            if let last = out.last {
                let dx = s.x - last.x, dy = s.y - last.y
                if dx * dx + dy * dy < minStep2 {
                    if s.r > last.r { out[out.count - 1].r = s.r }
                    continue
                }
            }
            out.append(s)
        }
        return out
    }

    // MARK: Paint

    /// Paint of a stroke: ink tools opaque in the stroke color; pencil with opacity `(0.35 + 0.65 × mean pressure)
    /// × (1 − 0.4 × mean shade)` and grain `{seed, scale: pencilGrainScale, strength: 0.4 + 0.3 × mean shade}`
    /// (an outline with a local field takes the field's opacity instead, `pencilPressure`);
    /// highlighter in its stored color (alpha included) with multiply blend.
    public static func paint(for style: StrokeStyle, points: [StrokePoint], seed: UInt64) -> Paint {
        switch style.tool {
        case .ballpoint, .fountain, .marker:
            return Paint(color: style.rgba, opacity: 1, blend: .normal)
        case .highlighter:
            return Paint(color: style.rgba, opacity: 1, blend: .multiply)
        case .pencil:
            let (meanP, meanS) = pencilMeans(points)
            let opacity = (0.35 + 0.65 * meanP) * (1 - 0.4 * meanS)
            return Paint(color: style.rgba, opacity: opacity, blend: .normal,
                         grain: GrainTexture(seed: seed, scale: pencilGrainScale, strength: 0.4 + 0.3 * meanS))
        }
    }

    /// Mean pressure (0.5 for samples without one; 0.5 for no samples) and mean shade of a pencil stroke's samples.
    static func pencilMeans(_ points: [StrokePoint]) -> (pressure: Double, shade: Double) {
        var sumP = 0.0, sumS = 0.0
        for p in points {
            var pr = 0.5
            if let v = p.pressure, v.isFinite { pr = InkMath.clamp(v, 0, 1) }
            sumP += pr
            sumS += pencilShade(tilt: p.tilt)
        }
        let n = Double(max(points.count, 1))
        return (points.isEmpty ? 0.5 : sumP / n, sumS / n)
    }

    /// Pencil grain seed of a stored element: its style's `grain` (copies keep the original's), else its id's seed.
    public static func grainSeed(of element: Element) -> UInt64 {
        if case .stroke(let style, _) = element.content, let g = style.grain { return g }
        return seed(forElementId: element.id)
    }

    /// Deterministic 64-bit seed of an element id (FNV-1a over its UTF-8 bytes), used for pencil grain.
    public static func seed(forElementId id: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in id.utf8 {
            h ^= UInt64(b)
            h = h &* 0x100000001b3
        }
        return h
    }

    /// Pencil grain: alpha multiplier (0…1) at page point (x, y) — a procedural value noise defined here so both
    /// platforms texture identically:
    /// `alpha = clamp(1 − strength × (0.65 × noise(x / scale, y / scale, seed) + 0.35 × noise(x / (scale × 0.5),
    /// y / (scale × 0.5), seed ^ 0x9E3779B97F4A7C15)), 0, 1)`, where `noise` is bilinear value noise with smoothstep
    /// fade over lattice values `hash(ix, iy, seed)` (splitmix64 finalizer of `seed + ix × 0x9E3779B97F4A7C15 ^
    /// iy × 0xC2B2AE3D27D4EB4F`, top 53 bits / 2^53). Lattice coordinates are clamped to ±1e15.
    /// With a `pressure` field (pencil strokes with pressure or varying tilt), `strength` is `0.4 + 0.3 × shade` of
    /// the field where it has a shade, and the result is multiplied by its local factor and clamped to 0…1 again.
    public static func grainAlpha(x: Double, y: Double, texture: GrainTexture) -> Double {
        guard x.isFinite, y.isFinite else { return 1 }
        let local = texture.pressure?.sample(x: x, y: y)
        let strength = local?.shade.map { 0.4 + 0.3 * $0 } ?? texture.strength
        var alpha = 1.0
        if strength > 0, texture.scale > 0, texture.scale.isFinite {
            let n1 = valueNoise(x / texture.scale, y / texture.scale, texture.seed)
            let s2 = texture.scale * 0.5
            let n2 = valueNoise(x / s2, y / s2, texture.seed ^ 0x9E3779B97F4A7C15)
            let n = 0.65 * n1 + 0.35 * n2
            alpha = InkMath.clamp(1 - InkMath.clamp(strength, 0, 1) * n, 0, 1)
        }
        if let local { alpha = InkMath.clamp(alpha * local.factor, 0, 1) }
        return alpha
    }

    static func valueNoise(_ u: Double, _ v: Double, _ seed: UInt64) -> Double {
        let cu = InkMath.clamp(u, -1e15, 1e15), cv = InkMath.clamp(v, -1e15, 1e15)
        let fu = cu.rounded(.down), fv = cv.rounded(.down)
        let ix = Int64(fu), iy = Int64(fv)
        let tx = InkMath.smoothstep(cu - fu), ty = InkMath.smoothstep(cv - fv)
        let h00 = latticeValue(ix, iy, seed), h10 = latticeValue(ix &+ 1, iy, seed)
        let h01 = latticeValue(ix, iy &+ 1, seed), h11 = latticeValue(ix &+ 1, iy &+ 1, seed)
        let a = h00 + (h10 - h00) * tx
        let b = h01 + (h11 - h01) * tx
        return a + (b - a) * ty
    }

    static func latticeValue(_ ix: Int64, _ iy: Int64, _ seed: UInt64) -> Double {
        var h = seed &+ (UInt64(bitPattern: ix) &* 0x9E3779B97F4A7C15)
        h ^= UInt64(bitPattern: iy) &* 0xC2B2AE3D27D4EB4F
        h = (h ^ (h >> 30)) &* 0xBF58476D1CE4E5B9
        h = (h ^ (h >> 27)) &* 0x94D049BB133111EB
        h ^= h >> 31
        return Double(h >> 11) * 0x1p-53
    }

    // MARK: Hit testing

    /// True when `point` is within `tolerance` points of the element: strokes when the distance to the centerline
    /// is ≤ tolerance + `reach` (the larger reach of the segment's two samples); text boxes when inside the frame
    /// grown by `tolerance`; images when inside the rotated frame grown by `tolerance`.
    public static func hitTest(_ element: Element, point: Point, tolerance: Double) throws -> Bool {
        let tol = max(tolerance, 0)
        guard element.bounds.outsetBy(tol).contains(point) else { return false }
        switch element.content {
        case .stroke(let style, _):
            return strokeHit(try element.strokePoints(), style: style, point: point, tolerance: tol)
        case .text(let t):
            return t.frame.outsetBy(tol).contains(point)
        case .image(let img):
            return imageContains(img, point: point, tolerance: tol)
        }
    }

    static func strokeHit(_ pts: [StrokePoint], style: StrokeStyle, point: Point, tolerance: Double) -> Bool {
        guard let first = pts.first else { return false }
        if pts.count == 1 {
            let r = tolerance + reach(first, style: style)
            return InkMath.segmentDistanceSquared(point.x, point.y, first.x, first.y, first.x, first.y) <= r * r
        }
        var prevReach = reach(first, style: style)
        for i in 1..<pts.count {
            let a = pts[i - 1], b = pts[i]
            let rb = reach(b, style: style)
            let r = tolerance + max(prevReach, rb)
            if InkMath.segmentDistanceSquared(point.x, point.y, a.x, a.y, b.x, b.y) <= r * r { return true }
            prevReach = rb
        }
        return false
    }

    /// True when `point` lies in the image's rotated frame grown by `tolerance`.
    static func imageContains(_ img: ImageData, point: Point, tolerance: Double) -> Bool {
        let c = img.frame.center
        let rad = -img.rotation * Double.pi / 180
        let cs = cos(rad), sn = sin(rad)
        let dx = point.x - c.x, dy = point.y - c.y
        let local = Point(c.x + cs * dx - sn * dy, c.y + sn * dx + cs * dy)
        return img.frame.outsetBy(tolerance).contains(local)
    }
}

// MARK: - Outline builder

/// Builds the outline subpaths of one stroke (step 4 of `InkGeometry`'s algorithm).
struct OutlineBuilder {
    typealias Sample = InkGeometry.Sample
    let s: [Sample]
    let chisel: Bool
    var commands: [PathCommand] = []
    var bounds = BoundsAccumulator()
    private var ux: [Double] = [], uy: [Double] = []

    init(samples: [Sample], chisel: Bool) {
        self.s = samples
        self.chisel = chisel
    }

    /// A vertex of a piece: sample index and the unit tangent used for its offsets.
    struct Vertex { var i: Int; var tx: Double; var ty: Double }

    mutating func build() {
        let n = s.count
        guard n > 0 else { return }
        commands.reserveCapacity(n * 2 + 16)
        // Bounds of the swept nib: every path point (cap control points excepted) lies inside it.
        for q in s {
            if chisel {
                let ex = abs(q.ax) + abs(q.bx), ey = abs(q.ay) + abs(q.by)
                bounds.add(q.x - ex, q.y - ey); bounds.add(q.x + ex, q.y + ey)
            } else {
                bounds.add(q.x - q.r, q.y - q.r); bounds.add(q.x + q.r, q.y + q.r)
            }
        }
        if n == 1 {
            emit([Vertex(i: 0, tx: 1, ty: 0)])
            return
        }
        ux = [Double](repeating: 0, count: n - 1)
        uy = [Double](repeating: 0, count: n - 1)
        for k in 0..<(n - 1) {
            let dx = s[k + 1].x - s[k].x, dy = s[k + 1].y - s[k].y
            let len = InkMath.length(dx, dy)
            ux[k] = dx / len; uy[k] = dy / len
        }
        var piece: [Vertex] = [Vertex(i: 0, tx: ux[0], ty: uy[0])]
        var i = 1
        while i < n {
            let isLast = i == n - 1
            let sharp = !isLast && (ux[i - 1] * ux[i] + uy[i - 1] * uy[i]) < InkGeometry.splitTurnCos
            var v = Vertex(i: i, tx: ux[i - 1], ty: uy[i - 1])
            if !isLast && !sharp {
                let bx = ux[i - 1] + ux[i], by = uy[i - 1] + uy[i]
                let bl = InkMath.length(bx, by)
                v.tx = bx / bl; v.ty = by / bl
            }
            if piece.count >= 2, folds(piece[piece.count - 1], v, segment: i - 1) {
                // Close the piece at the previous vertex (one-sided tangent) and start a new one there.
                let last = piece[piece.count - 1]
                piece[piece.count - 1] = Vertex(i: last.i, tx: ux[last.i - 1], ty: uy[last.i - 1])
                emit(piece)
                piece = [Vertex(i: last.i, tx: ux[last.i], ty: uy[last.i])]
            }
            piece.append(v)
            if sharp {
                emit(piece)
                piece = [Vertex(i: i, tx: ux[i], ty: uy[i])]
            }
            i += 1
        }
        emit(piece)
    }

    // MARK: Offsets

    /// Chisel support corner signs for the normal of tangent (tx, ty) at sample i.
    @inline(__always)
    func corner(_ i: Int, _ tx: Double, _ ty: Double) -> (sa: Double, sb: Double) {
        let nx = -ty, ny = tx
        let q = s[i]
        let sa: Double = nx * q.ax + ny * q.ay >= 0 ? 1 : -1
        let sb: Double = nx * q.bx + ny * q.by >= 0 ? 1 : -1
        return (sa, sb)
    }

    /// Left offset (the right one is the mirror through the sample) of sample i with corner signs / tangent.
    @inline(__always)
    func leftOffset(_ v: Vertex) -> (x: Double, y: Double) {
        let q = s[v.i]
        if chisel {
            let c = corner(v.i, v.tx, v.ty)
            return (q.x + c.sa * q.ax + c.sb * q.bx, q.y + c.sa * q.ay + c.sb * q.by)
        }
        return (q.x - v.ty * q.r, q.y + v.tx * q.r)
    }

    @inline(__always)
    func offsetVector(_ v: Vertex) -> (x: Double, y: Double) {
        let q = s[v.i]
        if chisel {
            let c = corner(v.i, v.tx, v.ty)
            return (c.sa * q.ax + c.sb * q.bx, c.sa * q.ay + c.sb * q.by)
        }
        return (-v.ty * q.r, v.tx * q.r)
    }

    /// True when going from vertex `a` to `b` (segment k) would fold one of the offset sides back.
    func folds(_ a: Vertex, _ b: Vertex, segment k: Int) -> Bool {
        if chisel {
            let ca = corner(a.i, a.tx, a.ty), cb = corner(b.i, b.tx, b.ty)
            if ca.sa != cb.sa || ca.sb != cb.sb { return false }
        }
        let oa = offsetVector(a), ob = offsetVector(b)
        let pa = s[a.i], pb = s[b.i]
        let lx = (pb.x + ob.x) - (pa.x + oa.x), ly = (pb.y + ob.y) - (pa.y + oa.y)
        let rx = (pb.x - ob.x) - (pa.x - oa.x), ry = (pb.y - ob.y) - (pa.y - oa.y)
        return lx * ux[k] + ly * uy[k] <= 0 || rx * ux[k] + ry * uy[k] <= 0
    }

    // MARK: Emitting

    @inline(__always)
    mutating func move(_ x: Double, _ y: Double) {
        commands.append(.move(Point(x, y)))
    }

    @inline(__always)
    mutating func line(_ x: Double, _ y: Double) {
        commands.append(.line(Point(x, y)))
    }

    @inline(__always)
    mutating func quad(_ cx: Double, _ cy: Double, _ x: Double, _ y: Double) {
        commands.append(.quad(control: Point(cx, cy), to: Point(x, y)))
    }

    @inline(__always)
    mutating func cubic(_ c1x: Double, _ c1y: Double, _ c2x: Double, _ c2y: Double, _ x: Double, _ y: Double) {
        commands.append(.cubic(control1: Point(c1x, c1y), control2: Point(c2x, c2y), to: Point(x, y)))
    }

    /// Emits one piece as a closed subpath.
    mutating func emit(_ piece: [Vertex]) {
        guard let first = piece.first, let last = piece.last else { return }
        if chisel { emitChisel(piece) } else { emitRound(piece, first: first, last: last) }
        commands.append(.close)
    }

    /// Continues the current subpath through `pts[1...]` (the current point is `pts[0]`). Vertices on the convex side
    /// of a turn (`smooth[j]`) are rounded with a quadratic curve between the midpoints of their two edges (control
    /// = the vertex); the others are joined with straight chords, which always stay inside the swept nib.
    mutating func smoothSide(_ px: [Double], _ py: [Double], smooth: [Bool], reversed: Bool) {
        let m = px.count - 1
        guard m >= 1 else { return }
        @inline(__always) func at(_ j: Int) -> (Double, Double) { reversed ? (px[m - j], py[m - j]) : (px[j], py[j]) }
        @inline(__always) func isSmooth(_ j: Int) -> Bool { reversed ? smooth[m - j] : smooth[j] }
        var atMid = false
        for j in stride(from: 1, to: m, by: 1) {
            let c = at(j)
            if isSmooth(j) {
                if !atMid {
                    let a = at(j - 1)
                    line((a.0 + c.0) * 0.5, (a.1 + c.1) * 0.5)
                }
                let nx = at(j + 1)
                quad(c.0, c.1, (c.0 + nx.0) * 0.5, (c.1 + nx.1) * 0.5)
                atMid = true
            } else {
                line(c.0, c.1)
                atMid = false
            }
        }
        let pm = at(m)
        line(pm.0, pm.1)
    }

    mutating func emitRound(_ piece: [Vertex], first: Vertex, last: Vertex) {
        let k = InkGeometry.kappa
        if piece.count == 1 {
            // A dot: full circle (end cap + start cap of the same vertex).
            let q = s[first.i]
            let nx = -first.ty * q.r, ny = first.tx * q.r, tx = first.tx * q.r, ty = first.ty * q.r
            move(q.x + nx, q.y + ny)
            endCap(q, nx, ny, tx, ty, k)
            startCap(q, nx, ny, tx, ty, k)
            return
        }
        var lx = [Double](), ly = [Double](), rx = [Double](), ry = [Double]()
        var leftSmooth = [Bool](), rightSmooth = [Bool]()
        lx.reserveCapacity(piece.count); ly.reserveCapacity(piece.count)
        rx.reserveCapacity(piece.count); ry.reserveCapacity(piece.count)
        leftSmooth.reserveCapacity(piece.count); rightSmooth.reserveCapacity(piece.count)
        for (j, v) in piece.enumerated() {
            let q = s[v.i]
            let ox = -v.ty * q.r, oy = v.tx * q.r
            lx.append(q.x + ox); ly.append(q.y + oy)
            rx.append(q.x - ox); ry.append(q.y - oy)
            // Turning towards +n (cross > 0) makes the left side the inner (concave) one. |cross| ≤ 1e-9 counts as
            // straight (both sides smooth), so rounding noise on collinear samples never changes the path.
            var cross = 0.0
            if j > 0 && j < piece.count - 1 { cross = ux[v.i - 1] * uy[v.i] - uy[v.i - 1] * ux[v.i] }
            leftSmooth.append(cross <= 1e-9)
            rightSmooth.append(cross >= -1e-9)
        }
        move(lx[0], ly[0])
        smoothSide(lx, ly, smooth: leftSmooth, reversed: false)
        let qe = s[last.i]
        endCap(qe, -last.ty * qe.r, last.tx * qe.r, last.tx * qe.r, last.ty * qe.r, k)
        smoothSide(rx, ry, smooth: rightSmooth, reversed: true)
        let qs = s[first.i]
        startCap(qs, -first.ty * qs.r, first.tx * qs.r, first.tx * qs.r, first.ty * qs.r, k)
    }

    /// Half circle from p + n to p − n through p + t (n, t scaled by the radius).
    mutating func endCap(_ q: Sample, _ nx: Double, _ ny: Double, _ tx: Double, _ ty: Double, _ k: Double) {
        let ax = q.x + nx, ay = q.y + ny, bx = q.x + tx, by = q.y + ty, cx = q.x - nx, cy = q.y - ny
        cubic(ax + tx * k, ay + ty * k, bx + nx * k, by + ny * k, bx, by)
        cubic(bx - nx * k, by - ny * k, cx + tx * k, cy + ty * k, cx, cy)
    }

    /// Half circle from p − n to p + n through p − t.
    mutating func startCap(_ q: Sample, _ nx: Double, _ ny: Double, _ tx: Double, _ ty: Double, _ k: Double) {
        let ax = q.x - nx, ay = q.y - ny, bx = q.x - tx, by = q.y - ty, cx = q.x + nx, cy = q.y + ny
        cubic(ax - tx * k, ay - ty * k, bx - nx * k, by - ny * k, bx, by)
        cubic(bx + nx * k, by + ny * k, cx - tx * k, cy - ty * k, cx, cy)
    }

    mutating func emitChisel(_ piece: [Vertex]) {
        // Left side with inserted rectangle edges where the support corner changes.
        var lx = [Double](), ly = [Double]()
        lx.reserveCapacity(piece.count + 4); ly.reserveCapacity(piece.count + 4)
        var rx = [Double](), ry = [Double]()
        rx.reserveCapacity(piece.count + 4); ry.reserveCapacity(piece.count + 4)
        var prev: (sa: Double, sb: Double)?
        var prevIndex = 0
        for v in piece {
            let q = s[v.i]
            let c = corner(v.i, v.tx, v.ty)
            if let pc = prev, pc.sa != c.sa || pc.sb != c.sb {
                // Support corner of the segment normal decides which rectangle edge the boundary follows.
                let kx = ux[prevIndex], ky = uy[prevIndex]
                let cs = corner(v.i, kx, ky)
                if cs.sa == pc.sa && cs.sb == pc.sb {
                    // Old corner carried to the new sample, then the edge to the new corner.
                    let ox = pc.sa * q.ax + pc.sb * q.bx, oy = pc.sa * q.ay + pc.sb * q.by
                    lx.append(q.x + ox); ly.append(q.y + oy)
                    rx.append(q.x - ox); ry.append(q.y - oy)
                } else if cs.sa == c.sa && cs.sb == c.sb {
                    // Edge to the new corner at the previous sample, then along.
                    let p = s[prevIndex]
                    let ox = c.sa * p.ax + c.sb * p.bx, oy = c.sa * p.ay + c.sb * p.by
                    lx.append(p.x + ox); ly.append(p.y + oy)
                    rx.append(p.x - ox); ry.append(p.y - oy)
                }
            }
            let ox = c.sa * q.ax + c.sb * q.bx, oy = c.sa * q.ay + c.sb * q.by
            lx.append(q.x + ox); ly.append(q.y + oy)
            rx.append(q.x - ox); ry.append(q.y - oy)
            prev = c
            prevIndex = v.i
        }
        move(lx[0], ly[0])
        for j in 1..<lx.count { line(lx[j], ly[j]) }
        // End cap: the corner between the left and right support corners on the front side.
        let last = piece[piece.count - 1], first = piece[0]
        let ql = s[last.i], cl = corner(last.i, last.tx, last.ty)
        let ce = capCorner(ql, cl, last.tx, last.ty)
        line(ql.x + ce.x, ql.y + ce.y)
        let m = rx.count - 1
        line(rx[m], ry[m])
        if m >= 1 { for j in stride(from: m - 1, through: 0, by: -1) { line(rx[j], ry[j]) } }
        let qf = s[first.i], cf = corner(first.i, first.tx, first.ty)
        let cs = capCorner(qf, cf, -first.tx, -first.ty)
        line(qf.x + cs.x, qf.y + cs.y)
    }

    /// The rectangle corner adjacent to the support corner `c` that lies further along (dx, dy).
    func capCorner(_ q: Sample, _ c: (sa: Double, sb: Double), _ dx: Double, _ dy: Double) -> (x: Double, y: Double) {
        let k1x = c.sa * q.ax - c.sb * q.bx, k1y = c.sa * q.ay - c.sb * q.by
        let k2x = -c.sa * q.ax + c.sb * q.bx, k2y = -c.sa * q.ay + c.sb * q.by
        return k1x * dx + k1y * dy >= k2x * dx + k2y * dy ? (k1x, k1y) : (k2x, k2y)
    }
}
