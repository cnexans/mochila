import XCTest
import Foundation
import CoreGraphics
@_spi(Lecturas) @testable import LibretaCore

/// Unit tests of the Ink part of the core: outlines, paint, grain, smoothing/stabilization, hit-testing. The eraser,
/// lasso and shapes have their own files; the cross-platform pins are in conformance/ink.
final class InkOutlineTests: XCTestCase {
    func style(_ tool: InkTool, _ width: Double = 2, _ color: String = "#1C1C1EFF") -> StrokeStyle {
        StrokeStyle(tool: tool, color: color, width: width)
    }

    func cgPath(_ o: InkOutline) -> CGPath {
        let path = CGMutablePath()
        for p in o.paths {
            for cmd in p.commands {
                switch cmd {
                case .move(let q): path.move(to: CGPoint(x: q.x, y: q.y))
                case .line(let q): path.addLine(to: CGPoint(x: q.x, y: q.y))
                case .quad(let c, let q): path.addQuadCurve(to: CGPoint(x: q.x, y: q.y), control: CGPoint(x: c.x, y: c.y))
                case .cubic(let c1, let c2, let q):
                    path.addCurve(to: CGPoint(x: q.x, y: q.y), control1: CGPoint(x: c1.x, y: c1.y), control2: CGPoint(x: c2.x, y: c2.y))
                case .close: path.closeSubpath()
                }
            }
        }
        return path
    }

    /// Recorded strokes of the corpus (synthesized stylus samples).
    lazy var corpus: [(String, [StrokePoint])] = InkFixtureSynth.strokes()

    // MARK: Degenerate input

    func test_empty_and_nonFinite_giveEmptyOutline() {
        XCTAssertEqual(InkGeometry.outline(points: [], style: style(.ballpoint)), .empty)
        XCTAssertEqual(InkGeometry.outline(points: [StrokePoint(x: .nan, y: 1)], style: style(.ballpoint)), .empty)
        XCTAssertEqual(InkGeometry.outline(points: [StrokePoint(x: 1, y: 1)], style: style(.ballpoint, 0)), .empty)
        // Non-finite samples are dropped, the rest drawn.
        let o = InkGeometry.outline(points: [StrokePoint(x: 0, y: 0), StrokePoint(x: .infinity, y: 0), StrokePoint(x: 10, y: 0)],
                                    style: style(.marker, 4))
        XCTAssertEqual(o.bounds.maxX, 12, accuracy: 0.01)
    }

    func test_onePoint_isADot() throws {
        let p = StrokePoint(x: 50, y: 40, pressure: 0.5)
        let o = InkGeometry.outline(points: [p], style: style(.marker, 6))
        XCTAssertEqual(o.paths.count, 1)
        let cmds = o.paths[0].commands
        XCTAssertEqual(cmds.filter { if case .cubic = $0 { return true }; return false }.count, 4, "a circle of 4 cubic arcs")
        // Radius = width / 2 at pressure 0.5 (marker factor 1).
        XCTAssertEqual(o.bounds.w, 6, accuracy: 0.01)
        XCTAssertEqual(o.bounds.h, 6, accuracy: 0.01)
        XCTAssertTrue(cgPath(o).contains(CGPoint(x: 52.9, y: 40), using: .winding))
        XCTAssertFalse(cgPath(o).contains(CGPoint(x: 53.1, y: 40), using: .winding))
        // The same samples repeated (pen held still) are still one dot, as large as the strongest press.
        let held = [StrokePoint(x: 50, y: 40, pressure: 0.2), StrokePoint(x: 50.01, y: 40, pressure: 1, time: 8),
                    StrokePoint(x: 50, y: 40.02, pressure: 0.5, time: 16)]
        let ho = InkGeometry.outline(points: held, style: style(.marker, 6))
        XCTAssertEqual(ho.bounds.w, 6 * 1.1, accuracy: 0.01)
        // Highlighter dot: the chisel rectangle (12 × 3.6), long axis vertical.
        let hl = InkGeometry.outline(points: [p], style: style(.highlighter, 12, "#FFE15A59"))
        XCTAssertEqual(hl.bounds.w, 3.6, accuracy: 0.001)
        XCTAssertEqual(hl.bounds.h, 12, accuracy: 0.001)
    }

    func test_widthByPressure_perTool() {
        func halfWidth(_ tool: InkTool, _ pressure: Double?, tilt: Double = 0) -> Double {
            let pts = (0...10).map { StrokePoint(x: Double($0) * 5, y: 100, pressure: pressure, tilt: tilt, time: Double($0) * 8) }
            let o = InkGeometry.outline(points: pts, style: style(tool, 10))
            return o.bounds.h / 2
        }
        // Ballpoint ±15 %.
        XCTAssertEqual(halfWidth(.ballpoint, 0), 5 * 0.85, accuracy: 1e-6)
        XCTAssertEqual(halfWidth(.ballpoint, 1), 5 * 1.15, accuracy: 1e-6)
        XCTAssertEqual(halfWidth(.ballpoint, nil), 5, accuracy: 1e-6)
        // Fountain 0.4×–1.6×.
        XCTAssertEqual(halfWidth(.fountain, 0), 5 * 0.4, accuracy: 1e-6)
        XCTAssertEqual(halfWidth(.fountain, 1), 5 * 1.6, accuracy: 1e-6)
        // Marker ±10 %.
        XCTAssertEqual(halfWidth(.marker, 0), 5 * 0.9, accuracy: 1e-6)
        XCTAssertEqual(halfWidth(.marker, 1), 5 * 1.1, accuracy: 1e-6)
        // Pencil: pressure does not change the width, tilt widens up to 3×.
        XCTAssertEqual(halfWidth(.pencil, 0), 5, accuracy: 1e-6)
        XCTAssertEqual(halfWidth(.pencil, 1), 5, accuracy: 1e-6)
        XCTAssertEqual(halfWidth(.pencil, 0.5, tilt: 45), 5, accuracy: 1e-6)
        XCTAssertEqual(halfWidth(.pencil, 0.5, tilt: 75), 15, accuracy: 1e-6)
        XCTAssertEqual(halfWidth(.pencil, 0.5, tilt: 90), 15, accuracy: 1e-6)
        XCTAssertEqual(halfWidth(.pencil, 0.5, tilt: 60), 10, accuracy: 1e-6)
        // Highlighter: no pressure effect; horizontal travel shows the full chisel length.
        XCTAssertEqual(halfWidth(.highlighter, 0), 5, accuracy: 1e-6)
        XCTAssertEqual(halfWidth(.highlighter, 1), 5, accuracy: 1e-6)
    }

    func test_zeroPressure_stillDraws() {
        let pts = [StrokePoint(x: 0, y: 0, pressure: 0), StrokePoint(x: 20, y: 0, pressure: 0, time: 10)]
        for tool in InkTool.allCases {
            let o = InkGeometry.outline(points: pts, style: style(tool, 1))
            XCTAssertFalse(o.paths.isEmpty, tool.rawValue)
            XCTAssertGreaterThan(o.bounds.h, 0, tool.rawValue)
        }
        // Even the thinnest width keeps a minimum radius.
        let thin = InkGeometry.outline(points: pts, style: style(.fountain, 0.05))
        XCTAssertGreaterThanOrEqual(thin.bounds.h, 2 * InkGeometry.minRadius - 1e-12)
    }

    /// The largest strokes the blob allows: 100 000 samples, coordinates at ±1 000 000, the maximum width.
    func test_hugeStrokes_stayFiniteAndBounded() throws {
        let n = StrokeBlob.maxPoints
        let far = StrokeBlob.maxCoordinate
        let pts = (0..<n).map { i -> StrokePoint in
            let t = Double(i) / Double(n - 1)
            return StrokePoint(x: -far + 2 * far * t, y: far * sin(t * 40), pressure: 0.5 + 0.4 * sin(t * 300),
                               tilt: 60, azimuth: 30, time: Double(i) * 4)
        }
        XCTAssertNoThrow(try StrokeBlob.encode(pts))
        for tool in InkTool.allCases {
            let o = InkGeometry.outline(points: pts, style: style(tool, Limits.strokeWidthRange.upperBound))
            XCTAssertEqual(o.paths.count, 1, tool.rawValue)
            XCTAssertTrue([o.bounds.x, o.bounds.y, o.bounds.w, o.bounds.h].allSatisfy(\.isFinite), tool.rawValue)
            let stored = try ElementContent.stroke(style(tool, Limits.strokeWidthRange.upperBound), points: pts).bounds()
            let grown = stored.outsetBy(1e-6)
            XCTAssertTrue(grown.contains(Point(o.bounds.minX, o.bounds.minY)) && grown.contains(Point(o.bounds.maxX, o.bounds.maxY)), tool.rawValue)
        }
        // A huge width on a tiny stroke, and the smoother / eraser / lasso on the huge stroke.
        let blob = InkGeometry.outline(points: [StrokePoint(x: 0, y: 0), StrokePoint(x: 1, y: 0, time: 4)], style: style(.marker, 500))
        XCTAssertEqual(blob.bounds.h, 500 * 1.0, accuracy: 1e-9)
        XCTAssertEqual(InkSmoothing.smooth(pts, tool: .pencil).count, n)
        let s = style(.ballpoint, 2)
        let pieces = Eraser.split(points: pts, style: s, path: [Point(0, -far), Point(0, far)], radius: 18)
        XCTAssertEqual(pieces.count, 2)
        XCTAssertEqual(pieces[0].first, pts.first)
        XCTAssertEqual(pieces[1].last, pts.last)
        XCTAssertLessThan(pieces[0].last!.x, -18)
        XCTAssertGreaterThan(pieces[1].first!.x, 18)
        let e = Element(id: "huge", pageId: "p", zKey: "a0", content: try .stroke(s, points: pts),
                        bounds: try ElementContent.stroke(s, points: pts).bounds(), createdAt: 0, updatedAt: 0)
        let everything = Lasso.rectangle(from: Point(-2 * far, -2 * far), to: Point(2 * far, 2 * far))
        XCTAssertEqual(try Lasso.select(polygon: everything, elements: [e]), ["huge"])
        XCTAssertTrue(try InkGeometry.hitTest(e, point: Point(-far, 0), tolerance: 1))
    }

    func test_fountainTaper_onlyWithoutPressure() {
        let mouse = (0...40).map { StrokePoint(x: Double($0) * 2, y: 0, time: Double($0) * 8) }
        let o = InkGeometry.outline(points: mouse, style: style(.fountain, 4))
        let path = cgPath(o)
        // Middle at full width (radius 2), ends thin to the fountain's minimum width (0.4 × 2 = 0.8).
        XCTAssertTrue(path.contains(CGPoint(x: 40, y: 1.9), using: .winding))
        XCTAssertTrue(path.contains(CGPoint(x: 0, y: 0.6), using: .winding))
        XCTAssertFalse(path.contains(CGPoint(x: 0, y: 1.0), using: .winding))
        XCTAssertFalse(path.contains(CGPoint(x: 80, y: 1.0), using: .winding))
        // With a stylus the pressure shapes the ends: no taper.
        let pen = mouse.map { p -> StrokePoint in var q = p; q.pressure = 0.5; return q }
        let po = cgPath(InkGeometry.outline(points: pen, style: style(.fountain, 4)))
        XCTAssertTrue(po.contains(CGPoint(x: 0, y: 1.9), using: .winding))
        // Ballpoint never tapers.
        let bo = cgPath(InkGeometry.outline(points: mouse, style: style(.ballpoint, 4)))
        XCTAssertTrue(bo.contains(CGPoint(x: 0, y: 1.9), using: .winding))
    }

    // MARK: Geometry quality

    /// Every point well inside the nib swept along the centerline (the samples after `taperedPressures` and
    /// `densify`, which is what the outline is built on) is inked, nothing beyond it is: no holes at cusps, folds or
    /// tight curls, no spikes.
    func test_coverage_matchesTheSweptNib() {
        var cases = corpus.filter { !$0.0.hasPrefix("highlighter") && !$0.0.hasPrefix("mouse") }
        cases.append(("curl", (0..<60).map { i in
            let t = Double(i) * 0.35
            return StrokePoint(x: 200 + 3 * cos(t) + Double(i) * 0.15, y: 200 + 3 * sin(t), pressure: 0.6, time: Double(i) * 4)
        }))
        cases.append(("hairpin", [StrokePoint(x: 0, y: 0, pressure: 0.5), StrokePoint(x: 60, y: 0, pressure: 0.5, time: 50),
                                  StrokePoint(x: 0, y: 6, pressure: 0.5, time: 100)]))
        var rng = InkFixtureSynth.Rng(state: 99)
        cases.append(("random-walk", (0..<300).map { i in
            StrokePoint(x: 300 + 20 * sin(Double(i) * 0.21) + 6 * (rng.unit() - 0.5), y: 300 + 20 * cos(Double(i) * 0.13) + 6 * (rng.unit() - 0.5),
                        pressure: rng.unit(), time: Double(i) * 4)
        }))
        for (name, raw) in cases {
            for (tool, width) in [(InkTool.ballpoint, 1.4), (.marker, 8), (.fountain, 3), (.pencil, 2)] {
                let st = style(tool, width)
                let o = InkGeometry.outline(points: raw, style: st)
                let pts = InkGeometry.densify(InkGeometry.taperedPressures(raw, style: st))
                let path = cgPath(o)
                let prof = InkGeometry.profile(for: tool)
                let radii = pts.map { InkGeometry.roundRadius($0, width: width, tool: tool, profile: prof) }
                var misses = 0, excess = 0.0
                for i in 1..<pts.count {
                    let a = pts[i - 1], b = pts[i]
                    let rIn = min(radii[i - 1], radii[i])
                    let len = hypot(b.x - a.x, b.y - a.y)
                    guard len > 0.05 else { continue }
                    let nx = -(b.y - a.y) / len, ny = (b.x - a.x) / len
                    for f in [0.25, 0.5, 0.75] {
                        let cx = a.x + (b.x - a.x) * f, cy = a.y + (b.y - a.y) * f
                        for s in [-1.0, -0.5, 0, 0.5, 1] {
                            let d = s * max(rIn * 0.8 - 0.05, 0)
                            if !path.contains(CGPoint(x: cx + nx * d, y: cy + ny * d), using: .winding) { misses += 1 }
                        }
                    }
                }
                // Points just outside the maximum reach of every segment must not be inked (segments bucketed in a grid).
                let rMax = radii.max() ?? 0
                let cell = max(4 * rMax, 4)
                var grid: [Int64: [Int]] = [:]
                func key(_ cx: Int64, _ cy: Int64) -> Int64 { cx &* 1_000_003 &+ cy }
                for i in 0..<pts.count {
                    let j = max(i - 1, 0)
                    let r = max(radii[i], radii[j]) + 0.2
                    let x0 = Int64(((min(pts[i].x, pts[j].x) - r) / cell).rounded(.down)), x1 = Int64(((max(pts[i].x, pts[j].x) + r) / cell).rounded(.down))
                    let y0 = Int64(((min(pts[i].y, pts[j].y) - r) / cell).rounded(.down)), y1 = Int64(((max(pts[i].y, pts[j].y) + r) / cell).rounded(.down))
                    for cx in x0...x1 { for cy in y0...y1 { grid[key(cx, cy), default: []].append(i) } }
                }
                let probe = o.bounds.outsetBy(1)
                var prng = InkFixtureSynth.Rng(state: 7)
                for _ in 0..<3000 {
                    let x = probe.minX + probe.w * prng.unit(), y = probe.minY + probe.h * prng.unit()
                    var best = 1.0
                    for i in grid[key(Int64((x / cell).rounded(.down)), Int64((y / cell).rounded(.down)))] ?? [] {
                        let j = max(i - 1, 0)
                        let d = InkMath.segmentDistanceSquared(x, y, pts[j].x, pts[j].y, pts[i].x, pts[i].y).squareRoot() - max(radii[i], radii[j])
                        if d < best { best = d }
                    }
                    if best > max(excess, 0.02) && path.contains(CGPoint(x: x, y: y), using: .winding) { excess = best }
                }
                XCTAssertEqual(misses, 0, "\(name) \(tool.rawValue): holes in the ink")
                XCTAssertLessThanOrEqual(excess, 0.06, "\(name) \(tool.rawValue): ink beyond the nib")
            }
        }
    }

    func test_outlineFitsTheStoredBounds() throws {
        for (name, pts) in corpus {
            let (tool, color, width) = InkFixtureSynth.strokeTool(name)
            let st = StrokeStyle(tool: tool, color: color, width: width)
            let o = InkGeometry.outline(points: pts, style: st)
            let stored = try ElementContent.stroke(st, points: pts).bounds()
            XCTAssertTrue(stored.outsetBy(1e-9).contains(Point(o.bounds.minX, o.bounds.minY)), name)
            XCTAssertTrue(stored.outsetBy(1e-9).contains(Point(o.bounds.maxX, o.bounds.maxY)), name)
        }
        // Extremes: full tilt pencil, max pressure fountain, rolled highlighter.
        let p = [StrokePoint(x: 0, y: 0, pressure: 1, tilt: 90, azimuth: 45), StrokePoint(x: 3, y: 3, pressure: 1, tilt: 90, azimuth: 45, time: 8)]
        for tool in InkTool.allCases {
            let st = style(tool, 10)
            let o = InkGeometry.outline(points: p, style: st)
            let stored = try ElementContent.stroke(st, points: p).bounds()
            XCTAssertTrue(stored.outsetBy(1e-9).contains(Point(o.bounds.minX, o.bounds.minY)) &&
                          stored.outsetBy(1e-9).contains(Point(o.bounds.maxX, o.bounds.maxY)), tool.rawValue)
        }
    }

    func test_outlineIsOnePath_deterministic_andTranslationInvariant() {
        let pts = corpus.first { $0.0 == "word-hola" }!.1
        for tool in InkTool.allCases {
            let st = style(tool, 3)
            let a = InkGeometry.outline(points: pts, style: st, seed: 5)
            let b = InkGeometry.outline(points: pts, style: st, seed: 5)
            XCTAssertEqual(a, b)
            XCTAssertEqual(a.paths.count, 1)
            XCTAssertEqual(a.paths[0].fillRule, .nonZero)
            let moved = pts.map { p -> StrokePoint in var q = p; q.x += 100; q.y -= 50; return q }
            let m = InkGeometry.outline(points: moved, style: st, seed: 5)
            XCTAssertEqual(m.bounds.minX, a.bounds.minX + 100, accuracy: 1e-9)
            XCTAssertEqual(m.bounds.minY, a.bounds.minY - 50, accuracy: 1e-9)
            XCTAssertEqual(m.paths[0].commands.count, a.paths[0].commands.count)
        }
    }

    func test_highlighterChisel_rollAndDirection() {
        let horizontal = [StrokePoint(x: 0, y: 0), StrokePoint(x: 100, y: 0, time: 50)]
        let vertical = [StrokePoint(x: 0, y: 0), StrokePoint(x: 0, y: 100, time: 50)]
        let st = style(.highlighter, 10, "#FFE15A59")
        // Long axis vertical: horizontal strokes are 10 tall, vertical ones 3 wide.
        XCTAssertEqual(InkGeometry.outline(points: horizontal, style: st).bounds.h, 10, accuracy: 1e-9)
        XCTAssertEqual(InkGeometry.outline(points: vertical, style: st).bounds.w, 3, accuracy: 1e-9)
        // A 90° barrel roll turns the chisel: now vertical strokes are wide.
        let rolled = vertical.map { p -> StrokePoint in var q = p; q.azimuth = 90; return q }
        XCTAssertEqual(InkGeometry.outline(points: rolled, style: st).bounds.w, 10, accuracy: 1e-9)
        // Flat ends: the straight-line highlighter is a parallelogram/rectangle of exactly the swept chisel.
        let o = InkGeometry.outline(points: horizontal, style: st)
        XCTAssertEqual(o.bounds.minX, -1.5, accuracy: 1e-9)
        XCTAssertEqual(o.bounds.maxX, 101.5, accuracy: 1e-9)
        XCTAssertFalse(o.paths[0].commands.contains { if case .cubic = $0 { return true }; return false })
    }

    // MARK: Paint and layers

    func test_paint_perTool() {
        let pts = [StrokePoint(x: 0, y: 0, pressure: 1, tilt: 0), StrokePoint(x: 10, y: 0, pressure: 1, tilt: 0, time: 8)]
        for tool in [InkTool.ballpoint, .fountain, .marker] {
            let o = InkGeometry.outline(points: pts, style: style(tool, 2, "#2B59C3FF"))
            XCTAssertEqual(o.paint, Paint(color: RGBAColor(hex: "#2B59C3FF")!, opacity: 1, blend: .normal))
            XCTAssertEqual(o.layer, .ink)
        }
        let hl = InkGeometry.outline(points: pts, style: style(.highlighter, 12, "#FFE15A59"))
        XCTAssertEqual(hl.layer, .highlighter)
        XCTAssertEqual(hl.paint.blend, .multiply)
        XCTAssertEqual(hl.paint.color.a, 0x59)
        // Pencil: opacity 35–100 % from pressure, tilt lightens; grain seeded.
        func pencil(_ pressure: Double?, tilt: Double) -> Paint {
            let p = pts.map { q -> StrokePoint in var r = q; r.pressure = pressure; r.tilt = tilt; return r }
            return InkGeometry.outline(points: p, style: style(.pencil, 2, "#4A4A4FFF"), seed: 42).paint
        }
        XCTAssertEqual(pencil(1, tilt: 0).opacity, 1, accuracy: 1e-12)
        XCTAssertEqual(pencil(0, tilt: 0).opacity, 0.35, accuracy: 1e-12)
        XCTAssertEqual(pencil(nil, tilt: 0).opacity, 0.675, accuracy: 1e-12)
        XCTAssertEqual(pencil(1, tilt: 90).opacity, 0.6, accuracy: 1e-12)
        XCTAssertEqual(pencil(1, tilt: 0).grain?.seed, 42)
        XCTAssertEqual(pencil(1, tilt: 0).grain?.strength ?? 0, 0.4, accuracy: 1e-12)
        XCTAssertEqual(pencil(1, tilt: 90).grain?.strength ?? 0, 0.7, accuracy: 1e-12)
        // Stored colors: highlighters get alpha 0.35.
        XCTAssertEqual(InkGeometry.storedColor(RGBAColor(hex: "#FFE15A")!, for: .highlighter), "#FFE15A59")
        XCTAssertEqual(InkGeometry.storedColor(RGBAColor(hex: "#FFE15A")!, for: .marker), "#FFE15AFF")
    }

    func test_grain_rangeDeterminismAndVariation() {
        let t = GrainTexture(seed: 7, scale: 0.75, strength: 0.6)
        var values = Set<Double>()
        for i in 0..<400 {
            let x = Double(i % 20) * 0.31, y = Double(i / 20) * 0.29
            let a = InkGeometry.grainAlpha(x: x, y: y, texture: t)
            XCTAssertTrue((0.4...1).contains(a), "\(a)")
            XCTAssertEqual(a, InkGeometry.grainAlpha(x: x, y: y, texture: t))
            values.insert((a * 100).rounded())
        }
        XCTAssertGreaterThan(values.count, 20, "grain should vary")
        XCTAssertNotEqual(InkGeometry.grainAlpha(x: 1.3, y: 2.1, texture: t),
                          InkGeometry.grainAlpha(x: 1.3, y: 2.1, texture: GrainTexture(seed: 8, scale: 0.75, strength: 0.6)))
        XCTAssertEqual(InkGeometry.grainAlpha(x: 1, y: 1, texture: GrainTexture(seed: 1, scale: 1, strength: 0)), 1)
        XCTAssertEqual(InkGeometry.grainAlpha(x: .nan, y: 1, texture: t), 1)
        let far = InkGeometry.grainAlpha(x: 1e300, y: -1e300, texture: t)
        XCTAssertTrue((0...1).contains(far))
        // Continuity: neighbouring device pixels differ smoothly.
        var maxStep = 0.0
        for i in 0..<200 {
            let x = Double(i) * 0.05
            maxStep = max(maxStep, abs(InkGeometry.grainAlpha(x: x, y: 3, texture: t) - InkGeometry.grainAlpha(x: x + 0.05, y: 3, texture: t)))
        }
        XCTAssertLessThan(maxStep, 0.25)
    }

    func test_presetsAndProfiles() {
        for tool in InkTool.allCases {
            let presets = InkGeometry.widthPresets(for: tool)
            XCTAssertEqual(presets.count, 3)
            XCTAssertEqual(presets, presets.sorted())
            for w in presets { XCTAssertTrue(InkGeometry.widthSliderRange.contains(w)) }
            let p = InkGeometry.profile(for: tool)
            XCTAssertLessThanOrEqual(p.minWidthFactor, p.maxWidthFactor)
            XCTAssertEqual(p.roundCaps, tool != .highlighter)
            // Stored bounds (1.5 × width) cover the widest nib of every tool.
            XCTAssertLessThanOrEqual(p.maxWidthFactor / 2, 1.5)
        }
        XCTAssertEqual(InkSmoothing.passes(for: .ballpoint), 2)
        XCTAssertEqual(InkSmoothing.passes(for: .highlighter), 3)
    }

    // MARK: Hit testing

    func test_hitTest_strokesTextImages() throws {
        func el(_ c: ElementContent) throws -> Element {
            Element(id: "e", pageId: "p", zKey: "a0", content: c, bounds: try c.bounds(), createdAt: 0, updatedAt: 0)
        }
        let s = try el(.stroke(style(.marker, 6), points: [StrokePoint(x: 0, y: 0, pressure: 0.5), StrokePoint(x: 100, y: 0, pressure: 0.5, time: 8)]))
        XCTAssertTrue(try InkGeometry.hitTest(s, point: Point(50, 2.9), tolerance: 0))
        XCTAssertFalse(try InkGeometry.hitTest(s, point: Point(50, 3.1), tolerance: 0))
        XCTAssertTrue(try InkGeometry.hitTest(s, point: Point(50, 4.9), tolerance: 2))
        XCTAssertTrue(try InkGeometry.hitTest(s, point: Point(-2.9, 0), tolerance: 0), "round cap")
        let dot = try el(.stroke(style(.ballpoint, 2), points: [StrokePoint(x: 5, y: 5)]))
        XCTAssertTrue(try InkGeometry.hitTest(dot, point: Point(5.9, 5), tolerance: 0))
        XCTAssertFalse(try InkGeometry.hitTest(dot, point: Point(6.1, 5), tolerance: 0))
        let t = try el(.text(TextData(frame: Rect(x: 10, y: 10, w: 50, h: 20), markdown: "a")))
        XCTAssertTrue(try InkGeometry.hitTest(t, point: Point(30, 20), tolerance: 0))
        XCTAssertTrue(try InkGeometry.hitTest(t, point: Point(8, 8), tolerance: 3))
        XCTAssertFalse(try InkGeometry.hitTest(t, point: Point(8, 8), tolerance: 1))
        let img = try el(.image(ImageData(frame: Rect(x: 0, y: 0, w: 100, h: 20), rotation: 90, assetId: String(repeating: "a", count: 64))))
        XCTAssertTrue(try InkGeometry.hitTest(img, point: Point(50, 45), tolerance: 0))
        XCTAssertFalse(try InkGeometry.hitTest(img, point: Point(90, 10), tolerance: 0))
    }
}

final class InkSmoothingTests: XCTestCase {
    lazy var raw: [StrokePoint] = Array(InkFixtureSynth.strokes()[0].1.prefix(80))

    func test_smooth_keepsEndsCountTimeAndAzimuth() {
        for tool in InkTool.allCases {
            let s = InkSmoothing.smooth(raw, tool: tool)
            XCTAssertEqual(s.count, raw.count)
            XCTAssertEqual(s.first, raw.first)
            XCTAssertEqual(s.last, raw.last)
            XCTAssertEqual(s.map(\.time), raw.map(\.time))
            XCTAssertEqual(s.map(\.azimuth), raw.map(\.azimuth))
        }
        // It actually smooths: the second difference shrinks.
        func roughness(_ p: [StrokePoint]) -> Double {
            var r = 0.0
            for i in 1..<(p.count - 1) { r += hypot(p[i - 1].x - 2 * p[i].x + p[i + 1].x, p[i - 1].y - 2 * p[i].y + p[i + 1].y) }
            return r
        }
        XCTAssertLessThan(roughness(InkSmoothing.smooth(raw, tool: .ballpoint)), roughness(raw) * 0.7)
        // Short strokes and mouse strokes.
        let two = Array(raw.prefix(2))
        XCTAssertEqual(InkSmoothing.smooth(two, tool: .marker), two)
        let mouse = raw.map { p -> StrokePoint in var q = p; q.pressure = nil; return q }
        XCTAssertTrue(InkSmoothing.smooth(mouse, tool: .fountain).allSatisfy { $0.pressure == nil })
    }

    func test_stabilizer_wetEqualsBatchAndFinishCatchesUp() {
        for tool in InkTool.allCases {
            for strength in [0.0, 0.5, 1.0] {
                var st = InkStabilizer(tool: tool, strength: strength)
                var streamlined: [StrokePoint] = []
                let pull = InkStabilizer.pull(profile: InkGeometry.profile(for: tool), strength: strength)
                for p in raw {
                    let before = st.points
                    let changed = st.add(p)
                    // Points before the changed tail are untouched.
                    XCTAssertEqual(Array(st.points.prefix(st.points.count - changed)), Array(before.prefix(st.points.count - changed)))
                    var q = p
                    if let prev = streamlined.last {
                        q.x = prev.x + (p.x - prev.x) * (1 - pull)
                        q.y = prev.y + (p.y - prev.y) * (1 - pull)
                    }
                    streamlined.append(q)
                    XCTAssertEqual(st.points, InkSmoothing.smooth(streamlined, tool: tool), "\(tool) \(strength)")
                }
                let final = st.finish()
                XCTAssertEqual(final.last?.x, raw.last?.x, "catch-up to the pen")
                XCTAssertEqual(final.last?.y, raw.last?.y)
                XCTAssertEqual(final.first, raw.first)
                if strength == 0 { XCTAssertEqual(final.count, raw.count, "no lag, no catch-up sample") }
                XCTAssertEqual(final.map(\.time), final.map(\.time).sorted())
            }
        }
        var st = InkStabilizer(tool: .pencil)
        XCTAssertEqual(st.add(StrokePoint(x: .nan, y: 0)), 0)
        XCTAssertEqual(st.finish(), [])
        XCTAssertEqual(st.add(StrokePoint(x: 1, y: 1)), 1)
        XCTAssertEqual(st.finish().count, 1)
    }

    func test_straightLine() {
        XCTAssertEqual(InkSmoothing.straightLine(raw), [raw.first!, raw.last!])
        XCTAssertEqual(InkSmoothing.straightLine([raw[0]]), [raw[0]])
        XCTAssertEqual(InkSmoothing.straightLine([]), [])
    }
}
