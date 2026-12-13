import XCTest
@_spi(Lecturas) @testable import LibretaCore

/// Regressions of the 2026-12-09 ink review: sparse samples were faceted, the precise eraser re-tapered pieces of
/// pressure-less strokes, and the pencil ignored pressure along the stroke.
final class InkSparseTests: XCTestCase {
    func onCurvePoints(_ o: InkOutline) -> [Point] {
        o.paths.flatMap { $0.commands }.compactMap { c -> Point? in
            switch c {
            case .move(let p), .line(let p), .quad(_, let p), .cubic(_, _, let p): return p
            case .close: return nil
            }
        }
    }

    /// A circle drawn with 12 samples is round (it used to be a 12-gon whose inner side came 0.65 pt inside).
    func test_sparseCircleIsRound() {
        let pts = (0...12).map { k -> StrokePoint in
            let a = Double(k) / 12 * 2 * Double.pi
            return StrokePoint(x: 100 + 20 * cos(a), y: 100 + 20 * sin(a), pressure: 0.5)
        }
        let o = InkGeometry.outline(points: pts, style: StrokeStyle(tool: .ballpoint, color: "#000000FF", width: 2))
        var checked = 0
        for p in onCurvePoints(o) {
            let angle = atan2(p.y - 100, p.x - 100) * 180 / Double.pi
            guard abs(angle) > 40 else { continue } // the open ends have no neighbour to curve towards
            let d = hypot(p.x - 100, p.y - 100)
            XCTAssertGreaterThan(d, 18.94)
            XCTAssertLessThan(d, 21.06)
            checked += 1
        }
        XCTAssertGreaterThan(checked, 40)
        // Corners (turns of 60° or more) stay sharp: the apex of a V is still a sample of the outline's centerline.
        let v = [(0.0, 0.0), (10.0, 20.0), (20.0, 0.0)].map { StrokePoint(x: $0.0, y: $0.1, pressure: 0.5) }
        XCTAssertEqual(InkGeometry.densify(v).count, 3)
        // A chisel whose roll jumps on a straight segment turns gradually (it used to stair-step).
        let jump = [StrokePoint(x: 0, y: 0, azimuth: 350), StrokePoint(x: 6, y: 0, azimuth: 40)]
        let rolled = InkGeometry.densify(jump, roll: true)
        XCTAssertEqual(rolled.count, 8) // 50° the shorter way round → 7 pieces of ≤ 8°
        XCTAssertEqual(InkGeometry.densify(jump).count, 2)
        // Dense stylus input is left alone.
        let dense = (0..<50).map { StrokePoint(x: Double($0) * 0.4, y: sin(Double($0) * 0.04) * 5, pressure: 0.5) }
        XCTAssertEqual(InkGeometry.densify(dense).count, dense.count)
    }

    /// Erasing the middle of a mouse-drawn fountain stroke keeps the remaining ink: the pieces carry the taper as
    /// pressure, so their cut ends are full width (they used to taper again).
    func test_preciseEraserKeepsMouseTaper() throws {
        let style = StrokeStyle(tool: .fountain, color: "#000000FF", width: 2)
        let pts = (0...20).map { StrokePoint(x: Double($0) * 5, y: 0, time: Double($0) * 8) }
        let pieces = Eraser.split(points: pts, style: style, path: [Point(50, 0)], radius: 5)
        XCTAssertEqual(pieces.count, 2)
        let left = try XCTUnwrap(pieces.first)
        XCTAssertEqual(left.last?.pressure ?? 0, 0.5, accuracy: 1e-9)
        let cutX = try XCTUnwrap(left.last?.x)
        let nearCut = onCurvePoints(InkGeometry.outline(points: left, style: style)).filter { $0.x > cutX - 1.5 && $0.x <= cutX + 1.5 }
        XCTAssertEqual(nearCut.map { abs($0.y) }.max() ?? 0, 1.0, accuracy: 0.02) // pressure-less width, not a tip
        // Where both were drawn, the piece and the whole stroke have the same width.
        let whole = onCurvePoints(InkGeometry.outline(points: pts, style: style))
        for x in [2.0, 10.0, 25.0] {
            func width(_ ps: [Point]) -> Double { ps.filter { abs($0.x - x) < 0.3 }.map { abs($0.y) }.max() ?? -1 }
            XCTAssertEqual(width(onCurvePoints(InkGeometry.outline(points: left, style: style))), width(whole), accuracy: 0.02)
        }
        // The tips thin to the tool's minimum width (0.4×), as a stylus stroke's would.
        XCTAssertEqual(InkGeometry.taperedPressures(pts, style: style).first?.pressure, 0)
    }

    /// The pencil's grain follows the pressure along the stroke (it used to use one mean opacity).
    func test_pencilFollowsLocalPressure() throws {
        let pts = (0...40).map { StrokePoint(x: Double($0) * 2.5, y: 0, pressure: 0.05 + 0.9 * Double($0) / 40) }
        let o = InkGeometry.outline(points: pts, style: StrokeStyle(tool: .pencil, color: "#4A4A4AFF", width: 1.6), seed: 9)
        var g = try XCTUnwrap(o.paint.grain)
        XCTAssertNotNil(g.pressure)
        g.strength = 0 // the pressure factor alone
        let light = InkGeometry.grainAlpha(x: 3, y: 0, texture: g)
        let middle = InkGeometry.grainAlpha(x: 50, y: 0, texture: g)
        XCTAssertLessThan(light, 0.6)
        // Review round 3: the paint's opacity is the stroke's largest local opacity (the hardest end), factors ≤ 1.
        let largest = 0.35 + 0.65 * 0.95
        XCTAssertEqual(o.paint.opacity, largest, accuracy: 1e-9)
        XCTAssertEqual(middle, (0.35 + 0.65 * 0.5) / largest, accuracy: 0.02)
        XCTAssertEqual(InkGeometry.grainAlpha(x: 100, y: 0, texture: g), 1, accuracy: 0.02)
        XCTAssertLessThan(light, middle)
        // Without pressure nothing changes: no field, the mean opacity.
        let flat = InkGeometry.outline(points: pts.map { var q = $0; q.pressure = nil; return q },
                                       style: StrokeStyle(tool: .pencil, color: "#4A4A4AFF", width: 1.6), seed: 9)
        XCTAssertNil(flat.paint.grain?.pressure)
    }
}
