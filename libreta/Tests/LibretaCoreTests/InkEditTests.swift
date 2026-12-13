import XCTest
import Foundation
@_spi(Lecturas) @testable import LibretaCore

/// Eraser, lasso and shape fitting: geometry rules and their use through the store / operation log (one undo step
/// per gesture).
final class EraserTests: LibretaTestCase {
    func el(_ id: String, _ c: ElementContent, z: String = "a0") throws -> Element {
        Element(id: id, pageId: "p", zKey: z, content: c, bounds: try c.bounds(), createdAt: 0, updatedAt: 0)
    }

    func straight(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, n: Int = 10) -> [StrokePoint] {
        (0...n).map { i in
            let t = Double(i) / Double(n)
            return StrokePoint(x: x0 + (x1 - x0) * t, y: y0 + (y1 - y0) * t, pressure: 0.2 + 0.6 * t, tilt: 10 + 40 * t,
                               azimuth: 30 + 20 * t, time: Double(i) * 10)
        }
    }

    /// Review round 5: the eraser tests each stroke segment only against the path segments near it. The result is
    /// exactly the full scan's, for every mode, tool (chisel extents included), radius and path shape (dots, jumps,
    /// scrubs, one-sample paths).
    func test_culling_givesExactlyTheFullScansResult() throws {
        var rng = InkFixtureSynth.Rng(state: 77)
        var elements: [Element] = []
        let tools: [InkTool] = [.ballpoint, .fountain, .pencil, .marker, .highlighter]
        for k in 0..<300 {
            let x = 400 * rng.unit(), y = 400 * rng.unit()
            let n = 1 + Int(rng.unit() * 30)
            let pts = (0..<n).map { i in
                StrokePoint(x: x + Double(i) * 2 * rng.unit(), y: y + 8 * sin(Double(i) / 3) + rng.unit(), pressure: 0.3 + 0.5 * rng.unit(),
                            tilt: 60 * rng.unit(), azimuth: 360 * rng.unit(), time: Double(i) * 8)
            }
            let tool = tools[k % tools.count]
            let style = StrokeStyle(tool: tool, color: "#1C1C1EFF", width: InkGeometry.widthPresets(for: tool)[k % 3])
            elements.append(try el("e\(k)", try .stroke(style, points: pts)))
        }
        var paths: [[Point]] = [[Point(200, 200)], [Point(10, 10), Point(390, 390)]]
        for _ in 0..<6 {
            var p: [Point] = []
            var at = Point(400 * rng.unit(), 400 * rng.unit())
            for i in 0..<(20 + Int(rng.unit() * 200)) {
                // Mostly small steps, sometimes a jump across the page.
                let jump = i % 37 == 36
                at = Point(at.x + (jump ? 300 : 12) * (rng.unit() - 0.5), at.y + (jump ? 300 : 12) * (rng.unit() - 0.5))
                p.append(at)
            }
            paths.append(p)
        }
        for path in paths {
            for radius in [0.0, 3, 8, 18] {
                for mode in EraserMode.allCases {
                    let fast = try Eraser.erase(path: path, radius: radius, mode: mode, elements: elements)
                    let full = try Eraser.erase(path: path, radius: radius, mode: mode, elements: elements, cull: false)
                    XCTAssertEqual(fast, full, "\(mode) radius \(radius), \(path.count) samples")
                }
            }
        }
    }

    /// Review round 4: a pencil stroke keeps its grain in every copy with a new id (eraser pieces, duplicates,
    /// pastes, copied pages, imported notebooks): the seed travels in `data.grain`.
    func test_pencilGrainSurvivesCopies() throws {
        let style = StrokeStyle(tool: .pencil, color: "#555555FF", width: 1.6)
        let original = try el("lapiz", .stroke(style, points: straight(0, 0, 100, 0)))
        let seed = InkGeometry.seed(forElementId: "lapiz")
        func grain(_ c: ElementContent) -> UInt64? { if case .stroke(let s, _) = c { return s.grain }; return nil }
        let erased = try Eraser.erase(path: [Point(50, -10), Point(50, 10)], radius: 3, mode: .precise, elements: [original])
        XCTAssertEqual(erased.pieces.map(grain), [seed, seed])
        XCTAssertEqual(try Lasso.duplicate([original], dx: 10, dy: 0).map(grain), [seed])
        XCTAssertEqual(try Lasso.contents(fromPasteboard: Lasso.pasteboardData([original])).map(grain), [seed])
        // A copy of a copy keeps the first seed; other tools never get one.
        let piece = try el("pieza", erased.pieces[0])
        XCTAssertEqual(InkGeometry.grainSeed(of: piece), seed)
        XCTAssertEqual(try Lasso.duplicate([piece], dx: 1, dy: 1).map(grain), [seed])
        let ink = try el("boli", .stroke(StrokeStyle(tool: .ballpoint, color: "#000000FF", width: 2), points: straight(0, 0, 100, 0)))
        XCTAssertEqual(try Lasso.duplicate([ink], dx: 1, dy: 1).map(grain), [nil])
        XCTAssertEqual(try StrokeStyle(json: StrokeStyle(tool: .pencil, color: "#555555FF", width: 1.6, grain: .max).json).grain, .max)

        // Store: duplicated pages and imported notebooks.
        let n = try store.createNotebook(title: "Lápiz")
        let page = try store.pages(notebookId: n.id)[0]
        let stored = try store.addElements([.stroke(style, points: straight(0, 0, 100, 0))], pageId: page.id)[0]
        let copy = try store.duplicatePage(page.id)
        let copied = try store.elements(pageId: copy.id)
        XCTAssertNotEqual(copied[0].id, stored.id)
        XCTAssertEqual(InkGeometry.grainSeed(of: copied[0]), InkGeometry.seed(forElementId: stored.id))
        let imported = try store.importNotebook(try store.exportNotebook(n.id))
        let importedPage = try store.pages(notebookId: imported.notebook.id)[0]
        XCTAssertEqual(InkGeometry.grainSeed(of: try store.elements(pageId: importedPage.id)[0]),
                       InkGeometry.seed(forElementId: stored.id))
    }

    func test_strokeMode_removesTouchedStrokesOnly() throws {
        let ink = try el("ink", .stroke(StrokeStyle(tool: .ballpoint, color: "#000000FF", width: 2), points: straight(0, 0, 100, 0)))
        let hl = try el("hl", .stroke(StrokeStyle(tool: .highlighter, color: "#FFE15A59", width: 12), points: straight(0, 40, 100, 40, n: 1)))
        let txt = try el("txt", .text(TextData(frame: Rect(x: 0, y: 0, w: 100, h: 100), markdown: "x")))
        let all = [ink, hl, txt]
        let swipe = [Point(50, -20), Point(50, 120)]
        XCTAssertEqual(try Eraser.erase(path: swipe, radius: 3, mode: .stroke, elements: all).removedIds, ["ink", "hl"])
        XCTAssertEqual(try Eraser.erase(path: swipe, radius: 3, mode: .highlighterOnly, elements: all).removedIds, ["hl"])
        // Touching = within radius + nib reach (here radius 1 × the ballpoint's pressure factor ≈ 1.0).
        XCTAssertEqual(try Eraser.erase(path: [Point(50, 2.9)], radius: 2, mode: .stroke, elements: [ink]).removedIds, ["ink"])
        XCTAssertEqual(try Eraser.erase(path: [Point(50, 3.2)], radius: 2, mode: .stroke, elements: [ink]).removedIds, [])
        // The highlighter's chisel reaches 6 pt.
        XCTAssertEqual(try Eraser.erase(path: [Point(50, 48.5)], radius: 3, mode: .stroke, elements: [hl]).removedIds, ["hl"])
        XCTAssertTrue(try Eraser.erase(path: [], radius: 3, mode: .stroke, elements: all).isEmpty)
        XCTAssertTrue(try Eraser.erase(path: [Point(.nan, 0)], radius: 3, mode: .stroke, elements: all).isEmpty)
    }

    func test_precise_splitsAndInterpolatesAttributes() throws {
        let style = StrokeStyle(tool: .ballpoint, color: "#000000FF", width: 2)
        let pts = straight(0, 0, 100, 0)
        let pieces = Eraser.split(points: pts, style: style, path: [Point(50, 0)], radius: 5)
        XCTAssertEqual(pieces.count, 2)
        // Cut where the centerline is within radius + nib radius (5 + 1 × pressure factor) of the eraser.
        let leftEnd = pieces[0].last!, rightStart = pieces[1].first!
        let rLeft = InkGeometry.reach(leftEnd, style: style), rRight = InkGeometry.reach(rightStart, style: style)
        XCTAssertLessThan(abs(50 - leftEnd.x), 5 + 1.2)
        XCTAssertGreaterThan(abs(50 - leftEnd.x), 5 + 0.8)
        XCTAssertGreaterThan(rLeft, 0)
        XCTAssertGreaterThan(rRight, 0)
        // Interpolated attributes: pressure, tilt, azimuth and time follow the cut position.
        let t = leftEnd.x / 100
        XCTAssertEqual(leftEnd.pressure!, 0.2 + 0.6 * t, accuracy: 1e-9)
        XCTAssertEqual(leftEnd.tilt, 10 + 40 * t, accuracy: 1e-9)
        XCTAssertEqual(leftEnd.azimuth, 30 + 20 * t, accuracy: 1e-9)
        XCTAssertEqual(leftEnd.time, 100 * t, accuracy: 1e-9)
        // Original samples are kept verbatim.
        XCTAssertEqual(pieces[0].first, pts[0])
        XCTAssertEqual(pieces[1].last, pts.last)
        XCTAssertTrue(pieces[0].dropLast().allSatisfy { pts.contains($0) })
        // Untouched and fully erased.
        XCTAssertEqual(Eraser.split(points: pts, style: style, path: [Point(50, 50)], radius: 5), [pts])
        XCTAssertEqual(Eraser.split(points: pts, style: style, path: [Point(50, 0)], radius: 100), [])
        // A piece shorter than 1 pt is dropped.
        let short = Eraser.split(points: straight(0, 0, 20, 0), style: style, path: [Point(10, 0)], radius: 8.5)
        XCTAssertEqual(short.count, 0)
        // Dots.
        let dot = [StrokePoint(x: 0, y: 0, pressure: 0.5)]
        XCTAssertEqual(Eraser.split(points: dot, style: style, path: [Point(3, 0)], radius: 2.5), [])
        XCTAssertEqual(Eraser.split(points: dot, style: style, path: [Point(4, 0)], radius: 2.5), [dot])
    }

    func test_precise_cutsLongSegmentsInTheMiddle_andUsesChiselExtent() {
        // A straight-line highlighter (2 samples) is cut in the middle by an eraser crossing it.
        let hl = StrokeStyle(tool: .highlighter, color: "#FFE15A59", width: 12)
        let horizontal = [StrokePoint(x: 0, y: 0), StrokePoint(x: 100, y: 0, time: 100)]
        let pieces = Eraser.split(points: horizontal, style: hl, path: [Point(30, -10), Point(30, 10)], radius: 4)
        XCTAssertEqual(pieces.count, 2)
        // Horizontal travel: the chisel reaches its half thickness (1.8) along the stroke.
        XCTAssertEqual(pieces[0].last!.x, 30 - 4 - 1.8, accuracy: 1e-9)
        XCTAssertEqual(pieces[1].first!.x, 30 + 4 + 1.8, accuracy: 1e-9)
        XCTAssertEqual(pieces[0].last!.time, 24.2, accuracy: 1e-9)
        // Vertical travel: the chisel reaches its half length (6).
        let vertical = [StrokePoint(x: 0, y: 0), StrokePoint(x: 0, y: 100, time: 100)]
        let vp = Eraser.split(points: vertical, style: hl, path: [Point(-10, 50), Point(10, 50)], radius: 4)
        XCTAssertEqual(vp[0].last!.y, 50 - 4 - 6, accuracy: 1e-9)
        // Azimuth wraps along the shorter arc.
        let wrap = [StrokePoint(x: 0, y: 0, azimuth: 350), StrokePoint(x: 100, y: 0, azimuth: 10, time: 10)]
        let wp = Eraser.split(points: wrap, style: StrokeStyle(tool: .pencil, color: "#000000FF", width: 2), path: [Point(50, 0)], radius: 9)
        XCTAssertEqual(wp.count, 2)
        let a = wp[0].last!.azimuth
        XCTAssertTrue(a > 350 || a < 1, "\(a)")
        // Erasing the same place twice changes nothing more.
        let again = Eraser.split(points: pieces[0], style: hl, path: [Point(30, -10), Point(30, 10)], radius: 4)
        XCTAssertEqual(again, [pieces[0]])
    }

    func test_preciseErase_isOneUndoStep_andKeepsZOrder() throws {
        let n = try makeNotebook()
        let p = try firstPage(n)
        let log = try OperationLog(store: store, notebookId: n.id)
        let s = StrokeStyle(tool: .marker, color: "#2B59C3FF", width: 4)
        let bottom = try log.addElements([.stroke(s, points: straight(0, 0, 100, 0))], pageId: p.id)[0]
        let middle = try log.addElements([text("hola", at: 300, 300)], pageId: p.id)[0]
        let top = try log.addElements([.stroke(s, points: straight(0, 10, 100, 10))], pageId: p.id)[0]
        let before = try store.elements(pageId: p.id)
        let result = try Eraser.erase(path: [Point(50, -20), Point(50, 30)], radius: 3, mode: .precise, elements: before)
        XCTAssertEqual(result.removedIds, [bottom.id, top.id])
        XCTAssertEqual(result.splits.map(\.pieces.count), [2, 2])
        XCTAssertEqual(result.pieces.count, 4)
        let record = try Eraser.apply(result, log: log, pageId: p.id)
        XCTAssertEqual(record?.kind, OperationKind.erase.rawValue)
        let after = try store.elements(pageId: p.id)
        XCTAssertEqual(after.count, 5)
        // Pieces of the bottom stroke stay below the text, pieces of the top stroke above it.
        let textIndex = after.firstIndex { $0.id == middle.id }!
        XCTAssertEqual(textIndex, 2)
        XCTAssertTrue(after.prefix(2).allSatisfy { (try? $0.strokePoints().first?.y) == 0 })
        XCTAssertTrue(after.suffix(2).allSatisfy { (try? $0.strokePoints().first?.y) == 10 })
        // Pieces drop a fitted shape but keep the style.
        if case .stroke(let st, _) = after[0].content { XCTAssertEqual(st, s) } else { XCTFail() }
        _ = try log.undo()
        XCTAssertEqual(try store.elements(pageId: p.id).map(\.id), before.map(\.id))
        _ = try log.redo()
        XCTAssertEqual(try store.elements(pageId: p.id).count, 5)
        // Stroke mode: one remove step.
        let r2 = try Eraser.erase(path: [Point(10, 0)], radius: 3, mode: .stroke, elements: try store.elements(pageId: p.id))
        XCTAssertEqual(try Eraser.apply(r2, log: log, pageId: p.id)?.kind, OperationKind.remove.rawValue)
        XCTAssertNil(try Eraser.apply(EraseResult(), log: log, pageId: p.id))
        try assertIntegrity()
    }

    func test_eraserSizes() {
        XCTAssertEqual(EraserSize.allCases.map(\.radius), [3, 8, 18])
        XCTAssertEqual(EraserMode.highlighterOnly.rawValue, "highlighter-only")
        XCTAssertEqual(EraserMode.precise.displayName, "Preciso")
    }
}

final class LassoTests: LibretaTestCase {
    let asset = String(repeating: "ab", count: 32)
    let square = [Point(0, 0), Point(100, 0), Point(100, 100), Point(0, 100)]

    func el(_ id: String, _ c: ElementContent) throws -> Element {
        Element(id: id, pageId: "p", zKey: "a0", content: c, bounds: try c.bounds(), createdAt: 0, updatedAt: 0)
    }

    func ink(_ id: String, _ pts: [StrokePoint], tool: InkTool = .ballpoint, width: Double = 1.4) throws -> Element {
        try el(id, .stroke(StrokeStyle(tool: tool, color: tool == .highlighter ? "#FFE15A59" : "#1C1C1EFF", width: width), points: pts))
    }

    func test_strokeContainment_halfThePointsOrCrossingTheEdge() throws {
        let inside = try ink("in", line(20, 20, 80, 30))
        let half = try ink("half", line(50, 60, 150, 60, count: 10))      // 5 of 10 inside
        let less = try ink("less", line(60, 60, 160, 60, count: 10).map { var p = $0; p.y = 200; return p }) // far below
        let cross = try ink("cross", line(95, 50, 200, 50, count: 50))   // 3 of 50 inside, but crosses the edge
        let near = try ink("near", line(103, 10, 160, 10), tool: .marker, width: 8)  // ink reaches across x = 100
        let away = try ink("away", line(106, 10, 160, 10), tool: .marker, width: 8)
        let ids = try Lasso.select(polygon: square, elements: [inside, half, less, cross, near, away])
        XCTAssertEqual(ids, ["in", "half", "cross", "near"])
        XCTAssertEqual(try Lasso.select(polygon: [Point(0, 0), Point(10, 10)], elements: [inside]), [])
        // A dot inside, a dot whose ink touches the edge.
        XCTAssertEqual(try Lasso.select(polygon: square, elements: [try ink("d", [StrokePoint(x: 50, y: 50)])]), ["d"])
        XCTAssertEqual(try Lasso.select(polygon: square, elements: [try ink("d2", [StrokePoint(x: 100.5, y: 50)])]), ["d2"])
        XCTAssertEqual(try Lasso.select(polygon: square, elements: [try ink("d3", [StrokePoint(x: 102, y: 50)])]), [])
    }

    func test_frameContainment_centerOrHalfTheArea() throws {
        func text(_ id: String, _ r: Rect) throws -> Element { try el(id, .text(TextData(frame: r, markdown: "t"))) }
        func image(_ id: String, _ r: Rect, _ rot: Double = 0) throws -> Element { try el(id, .image(ImageData(frame: r, rotation: rot, assetId: asset))) }
        let centerIn = try text("c", Rect(x: 60, y: 60, w: 70, h: 20))      // center (95, 70) inside
        let centerOut = try text("o", Rect(x: 85, y: 10, w: 40, h: 20))     // center (105, 20): 15/40 inside
        let area = try image("a", Rect(x: -45, y: 10, w: 100, h: 40))       // center (5, 30) inside anyway
        let areaHalf = try image("h", Rect(x: -50, y: -50, w: 120, h: 120))  // center (10, 10) inside
        let areaOnly = try image("ao", Rect(x: -90, y: 10, w: 180, h: 20))   // center (0, 20) on the edge; 90/180 inside
        let tooLittle = try image("t", Rect(x: 80, y: 80, w: 100, h: 100))  // 4 % inside
        let rotated = try image("r", Rect(x: 90, y: 40, w: 100, h: 20), 90)  // center (140, 50) out; rotated frame 10 wide: x 135…145
        XCTAssertEqual(try Lasso.select(polygon: square, elements: [centerIn, centerOut, area, areaHalf, areaOnly, tooLittle, rotated]),
                       ["c", "a", "h", "ao"])
        // Free-form lasso around the left half of a wide frame: ≥ 50 % of the area.
        let wide = try text("w", Rect(x: 0, y: 0, w: 100, h: 10))
        let left = [Point(-5, -5), Point(51, -5), Point(51, 15), Point(-5, 15)]
        XCTAssertEqual(try Lasso.select(polygon: left, elements: [wide]), ["w"])
        let less = [Point(-5, -5), Point(49, -5), Point(49, 15), Point(-5, 15)]
        XCTAssertEqual(try Lasso.select(polygon: less, elements: [wide]), [])
    }

    func test_filter_selectAll_tap() throws {
        let a = try ink("ink", line(10, 10, 50, 10))
        let h = try ink("hl", line(10, 20, 50, 20), tool: .highlighter, width: 12)
        let t = try el("txt", .text(TextData(frame: Rect(x: 10, y: 30, w: 40, h: 20), markdown: "t")))
        let i = try el("img", .image(ImageData(frame: Rect(x: 10, y: 60, w: 40, h: 30), assetId: asset)))
        let all = [a, h, t, i]
        XCTAssertEqual(try Lasso.select(polygon: square, elements: all), ["ink", "hl", "txt", "img"])
        XCTAssertEqual(try Lasso.select(polygon: square, elements: all, filter: [.text, .images]), ["txt", "img"])
        XCTAssertEqual(try Lasso.select(polygon: square, elements: all, filter: .highlighter), ["hl"])
        XCTAssertEqual(Lasso.selectAll(all, filter: .strokes), ["ink"])
        XCTAssertEqual(LassoFilter(names: ["text", "images", "bogus"]), [.text, .images])
        XCTAssertEqual(LassoFilter.all.names, ["strokes", "highlighter", "text", "images"])
        XCTAssertEqual(try Lasso.tapTarget(point: Point(20, 40), elements: all), "txt")
        XCTAssertEqual(try Lasso.tapTarget(point: Point(20, 10), elements: all), nil)
        XCTAssertEqual(try Lasso.tapTarget(point: Point(20, 10), elements: all, tolerance: 1, includeStrokes: true), "ink")
        // Topmost wins.
        let over = try el("over", .image(ImageData(frame: Rect(x: 0, y: 25, w: 100, h: 40), assetId: asset)))
        XCTAssertEqual(try Lasso.tapTarget(point: Point(20, 40), elements: all + [over]), "over")
        XCTAssertEqual(Lasso.rectangle(from: Point(10, 20), to: Point(0, 0)), [Point(0, 0), Point(10, 0), Point(10, 20), Point(0, 20)])
    }

    func test_transform_strokesTextImages() throws {
        let pts = [StrokePoint(x: 10, y: 10, pressure: 0.3, tilt: 20, azimuth: 350, time: 0),
                   StrokePoint(x: 30, y: 10, pressure: 0.7, tilt: 40, azimuth: 10, time: 16)]
        let s = try ink("s", pts, width: 2)
        let math = MathCache(tex: "x", display: false, svg: "<svg/>", width: 10, height: 8, depth: 2)
        let t = try el("t", .text(TextData(frame: Rect(x: 0, y: 0, w: 40, h: 20), markdown: "$x$", size: 14, math: [math])))
        let i = try el("i", .image(ImageData(frame: Rect(x: 0, y: 0, w: 40, h: 20), rotation: 170, assetId: asset)))
        // Rotate 90° about the origin and scale 2×.
        let tr = Lasso.gestureTransform(pivot: Point(0, 0), sx: 2, sy: 2, degrees: 90)
        let out = try Lasso.transform([s, t, i], by: tr)
        XCTAssertEqual(out.map(\.id), ["s", "t", "i"])
        let sp = try out[0].strokePoints()
        XCTAssertEqual(sp[0].x, -20, accuracy: 0.05)
        XCTAssertEqual(sp[0].y, 20, accuracy: 0.05)
        XCTAssertEqual(sp[1].y, 60, accuracy: 0.05)
        XCTAssertEqual(sp[0].pressure!, 0.3, accuracy: 0.003)
        XCTAssertEqual(sp[0].tilt, 20, accuracy: 0.2)
        XCTAssertEqual(sp[0].azimuth, 80, accuracy: 1.5, "azimuth turns with the ink")
        XCTAssertEqual(sp[1].azimuth, 100, accuracy: 1.5)
        guard case .stroke(let st, _) = out[0].content else { return XCTFail() }
        XCTAssertEqual(st.width, 4, accuracy: 1e-12)
        XCTAssertEqual(out[0].bounds, try out[0].content.bounds())
        guard case .text(let td) = out[1].content else { return XCTFail() }
        XCTAssertEqual(td.size, 28, accuracy: 1e-9)
        XCTAssertEqual(td.frame.w, 80, accuracy: 1e-9)
        XCTAssertEqual(td.frame.center.x, -20, accuracy: 1e-9)
        XCTAssertEqual(td.frame.center.y, 40, accuracy: 1e-9)
        XCTAssertEqual(td.math[0].width, 20, accuracy: 1e-9)
        guard case .image(let im) = out[2].content else { return XCTFail() }
        XCTAssertEqual(im.rotation, -100, accuracy: 1e-9)
        XCTAssertEqual(im.frame.w, 80, accuracy: 1e-9)
        // Widths kept when asked; translation keeps everything but positions.
        let kept = try Lasso.transform([s], by: tr, scaleWidths: false)
        guard case .stroke(let ks, _) = kept[0].content else { return XCTFail() }
        XCTAssertEqual(ks.width, 2)
        let moved = try Lasso.transform([s, t, i], by: .translation(5, -5))
        XCTAssertEqual(try moved[0].strokePoints().map(\.azimuth), try s.strokePoints().map(\.azimuth))
        guard case .image(let mi) = moved[2].content else { return XCTFail() }
        XCTAssertEqual(mi.rotation, 170)
        // Identity changes nothing.
        XCTAssertEqual(try Lasso.transform([s, t, i], by: .identity).map(\.content), [s, t, i].map(\.content))
        // Out of range or non-finite.
        XCTAssertThrowsError(try Lasso.transform([s], by: .translation(2e6, 0)))
        XCTAssertThrowsError(try Lasso.transform([s], by: .translation(.nan, 0)))
    }

    func test_transform_movesFittedShapes() throws {
        let params: JSONValue = .object(["cx": .number(50), "cy": .number(50), "rx": .number(30), "ry": .number(30), "rotation": .number(0)])
        let st = StrokeStyle(tool: .ballpoint, color: "#000000FF", width: 2, shape: StrokeShape(kind: "circle", params: params))
        let e = try el("c", .stroke(st, points: ShapeFitter.points(for: .circle, params: params)))
        let out = try Lasso.transform([e], by: .translation(10, 0))
        guard case .stroke(let s2, _) = out[0].content else { return XCTFail() }
        XCTAssertEqual(s2.shape?.kind, "circle")
        XCTAssertEqual(s2.shape?.params["cx"]?.doubleValue, 60)
        let squashed = try Lasso.transform([e], by: .scale(2, 1))
        guard case .stroke(let s3, _) = squashed[0].content else { return XCTFail() }
        XCTAssertEqual(s3.shape?.kind, "ellipse")
        XCTAssertEqual(s3.shape?.params["rx"]?.doubleValue, 60)
        XCTAssertNil(ShapeFitter.transformed(StrokeShape(kind: "star", params: .null), by: .identity))
    }

    func test_recolor_rewidth_duplicate() throws {
        let s = try ink("s", line(0, 0, 10, 0))
        let h = try ink("h", line(0, 0, 10, 0), tool: .highlighter, width: 12)
        let t = try el("t", .text(TextData(frame: Rect(x: 0, y: 0, w: 10, h: 10), markdown: "a")))
        let i = try el("i", .image(ImageData(frame: Rect(x: 0, y: 0, w: 10, h: 10), assetId: asset)))
        let rc = Lasso.recolor([s, h, t, i], color: "#d9534f")
        guard case .stroke(let s1, _) = rc[0].content, case .stroke(let h1, _) = rc[1].content,
              case .text(let t1) = rc[2].content else { return XCTFail() }
        XCTAssertEqual(s1.color, "#D9534FFF")
        XCTAssertEqual(h1.color, "#D9534F59", "highlighter keeps its alpha")
        XCTAssertEqual(t1.color, "#D9534FFF")
        XCTAssertEqual(rc[3], i)
        XCTAssertEqual(Lasso.recolor([s], color: "rojo"), [s])
        let rw = Lasso.rewidth([s, t], width: 6)
        guard case .stroke(let s2, _) = rw[0].content else { return XCTFail() }
        XCTAssertEqual(s2.width, 6)
        XCTAssertEqual(rw[0].bounds, try rw[0].content.bounds())
        XCTAssertEqual(rw[1], t)
        guard case .stroke(let s3, _) = Lasso.rewidth([s], width: 1e9)[0].content else { return XCTFail() }
        XCTAssertEqual(s3.width, Limits.strokeWidthRange.upperBound)
        let dup = try Lasso.duplicate([s, t, i], dx: 20, dy: 20)
        XCTAssertEqual(dup.count, 3)
        XCTAssertEqual(try dup[0].strokePoints()?.first?.x, 20)
        if case .text(let td) = dup[1] { XCTAssertEqual(td.frame.x, 20) } else { XCTFail() }
        if case .image(let im) = dup[2] { XCTAssertEqual(im.frame.y, 20) } else { XCTFail() }
        XCTAssertEqual(try Lasso.duplicate([s], dx: 0, dy: 0), [s.content])
    }

    func test_pasteboard_roundTripAndErrors() throws {
        let s = try ink("s", line(0, 0, 10, 0))
        let t = try el("t", .text(TextData(frame: Rect(x: 0, y: 0, w: 10, h: 10), markdown: "**a** $x$")))
        let i = try el("i", .image(ImageData(frame: Rect(x: 0, y: 0, w: 10, h: 10), rotation: 12, assetId: asset)))
        let data = Lasso.pasteboardData([s, t, i])
        XCTAssertEqual(try Lasso.contents(fromPasteboard: data), [s.content, t.content, i.content])
        XCTAssertEqual(Lasso.pasteboardData([s, t, i]), data, "deterministic")
        for bad in ["", "hola", "{\"format\":\"libreta-elements\",\"version\":2,\"elements\":[]}",
                    "{\"format\":\"libreta-elements\",\"version\":1}",
                    "{\"format\":\"libreta-elements\",\"version\":1,\"elements\":[{\"kind\":\"stroke\",\"data\":{}}]}"] {
            XCTAssertThrowsError(try Lasso.contents(fromPasteboard: Data(bad.utf8)), bad) { error in
                XCTAssertEqual((error as? LibretaError)?.code, .invalid)
                XCTAssertTrue((error as? LibretaError)?.message.hasPrefix("El portapapeles") == true || bad.contains("data"))
            }
        }
    }

    func test_lassoGestures_throughTheStore_areOneUndoStepEach() throws {
        let n = try makeNotebook()
        let p = try firstPage(n)
        let p2 = try store.addPage(notebookId: n.id)
        let log = try OperationLog(store: store, notebookId: n.id)
        let added = try log.addElements([try stroke(), text("hola", at: 20, 20)], pageId: p.id)
        let selected = try Lasso.select(polygon: Lasso.rectangle(from: Point(0, 0), to: Point(300, 300)), elements: added)
        XCTAssertEqual(selected, added.map(\.id))
        // Move + rotate as one step.
        let moved = try Lasso.transform(added, by: Lasso.gestureTransform(pivot: Point(50, 50), degrees: 15, dx: 30, dy: 10))
        try log.updateElements(moved, kind: .transform)
        XCTAssertEqual(try store.elements(pageId: p.id).map(\.content), moved.map(\.content))
        // Recolor as one step.
        try log.updateElements(Lasso.recolor(moved, color: "#8E2C2C"), kind: .recolor)
        // Paste on another page (via the pasteboard) as one step.
        let pasted = try Lasso.contents(fromPasteboard: Lasso.pasteboardData(try store.elements(pageId: p.id)))
        try log.addElements(pasted, pageId: p2.id)
        XCTAssertEqual(try store.elements(pageId: p2.id).count, 2)
        _ = try log.undo()
        XCTAssertEqual(try store.elements(pageId: p2.id).count, 0)
        _ = try log.undo()
        _ = try log.undo()
        XCTAssertEqual(try store.elements(pageId: p.id).map(\.content), added.map(\.content))
        try assertIntegrity()
    }
}

final class ShapeFitterTests: XCTestCase {
    /// Review round 5: a line drawn to the right and back along y ≈ 102, then held, was a 2.3 pt-tall ellipse.
    func test_retracedLine_isALine() throws {
        var pts: [StrokePoint] = []
        for i in 0...25 { pts.append(StrokePoint(x: 100 + 200 * Double(i) / 25, y: 100, pressure: 0.5, time: Double(i) * 8)) }
        for i in 1...25 { pts.append(StrokePoint(x: 300 - 200 * Double(i) / 25, y: 102, pressure: 0.5, time: Double(25 + i) * 8)) }
        let fit = try XCTUnwrap(ShapeFitter.fit(pts))
        XCTAssertEqual(fit.kind, .line)
        XCTAssertEqual(fit.params["x1"]?.doubleValue, 100)
        XCTAssertEqual(fit.params["x2"]?.doubleValue, 300)
        XCTAssertEqual(fit.params["y2"]?.doubleValue, 100)
        // A real flat ellipse keeps its kind.
        let ell = (0...72).map { k -> StrokePoint in
            let a = Double(k) / 72 * 2 * Double.pi
            return StrokePoint(x: 300 + 100 * cos(a), y: 300 + 12 * sin(a), pressure: 0.5, time: Double(k) * 8)
        }
        XCTAssertEqual(ShapeFitter.fit(ell)?.kind, .ellipse)
    }

    func test_corpusShapes_fitTheIntendedKind() {
        for (name, expected, points) in InkFixtureSynth.shapeStrokes() {
            let fit = ShapeFitter.fit(points)
            XCTAssertEqual(fit?.kind.rawValue, expected, name)
            if let fit {
                XCTAssertEqual(fit.points.first?.time, points.first?.time, name)
                XCTAssertEqual(fit.points.map(\.time), fit.points.map(\.time).sorted(), name)
                XCTAssertTrue(fit.points.allSatisfy { $0.pressure != nil }, name)
                XCTAssertEqual(fit.shape.kind, fit.kind.rawValue)
                XCTAssertNoThrow(try StrokeBlob.encode(fit.points))
            }
        }
    }

    /// Many hand-drawn variations of each kind (different seeds, sizes, rotations): the fitter must be robust, not
    /// tuned to one sample.
    func test_robustness_overVariations() {
        var total = 0, correct = 0
        var failures: [String] = []
        for seed in 0..<12 {
            var rng = InkFixtureSynth.Rng(state: UInt64(1000 + seed))
            let size = 60 + 140 * rng.unit()
            let ang = (rng.unit() - 0.5) * 1.2
            let c = Point(300, 300)
            func rot(_ x: Double, _ y: Double) -> Point { Point(c.x + x * cos(ang) - y * sin(ang), c.y + x * sin(ang) + y * cos(ang)) }
            func polyStroke(_ corners: [Point]) -> [StrokePoint] {
                var dense: [Point] = []
                for i in 0..<(corners.count - 1) {
                    let a = corners[i], b = corners[i + 1]
                    let bow = (rng.unit() - 0.5) * 0.06 * size
                    let len = a.distance(to: b)
                    for s in 0..<30 {
                        let t = Double(s) / 30
                        let k = sin(Double.pi * t) * bow / max(len, 1)
                        dense.append(Point(a.x + (b.x - a.x) * t - (b.y - a.y) * k, a.y + (b.y - a.y) * t + (b.x - a.x) * k))
                    }
                }
                dense.append(corners[corners.count - 1])
                return InkFixtureSynth.record(dense, .init(durationMs: 1000, pressure: 0.5, jitter: 0.2, holdMs: 500, seed: UInt64(seed)))
            }
            func curve(_ f: (Double) -> Point, turns: Double) -> [StrokePoint] {
                let dense = (0...200).map { f(Double($0) / 200 * 2 * Double.pi * turns) }
                return InkFixtureSynth.record(dense, .init(durationMs: 900, pressure: 0.5, jitter: 0.2, holdMs: 500, seed: UInt64(seed)))
            }
            let h = size / 2
            var cases: [(String, [StrokePoint])] = []
            cases.append(("line", polyStroke([rot(-h, 0), rot(h, 0)])))
            cases.append(("rectangle", polyStroke([rot(-h, -h * 0.6), rot(h, -h * 0.6), rot(h, h * 0.6), rot(-h, h * 0.6), rot(-h, -h * 0.55)])))
            cases.append(("triangle", polyStroke([rot(-h, h * 0.6), rot(0, -h * 0.8), rot(h, h * 0.6), rot(-h * 0.95, h * 0.6)])))
            let wobble = 0.02 * size
            cases.append(("circle", curve({ t in rot(h * cos(t) + wobble * sin(3 * t), h * sin(t)) }, turns: 1.04)))
            cases.append(("ellipse", curve({ t in rot(h * cos(t), h * 0.45 * sin(t) + wobble * sin(4 * t)) }, turns: 1.04)))
            let tip = rot(h, 0), back = rot(-h, 0)
            let b1 = rot(h - 0.3 * size, -0.15 * size), b2 = rot(h - 0.3 * size, 0.15 * size)
            cases.append(("arrow", polyStroke([back, tip, b1, tip, b2])))
            for k in [5, 6] {
                let corners = (0...k).map { j -> Point in
                    let t = -Double.pi / 2 + Double(j % k) * 2 * Double.pi / Double(k)
                    return rot(h * cos(t), h * sin(t))
                }
                cases.append(("polygon", polyStroke(corners)))
            }
            for (kind, pts) in cases {
                total += 1
                let got = ShapeFitter.fit(pts)?.kind.rawValue ?? "nil"
                if ProcessInfo.processInfo.environment["LIBRETA_SHAPE_DEBUG"] != nil, kind == "polygon" || kind == "ellipse" || kind == "circle" {
                    let p2 = pts.map(\.point)
                    let e = ShapeFitter.fitEllipse(p2), g = ShapeFitter.fitPolygon(p2, diag: hypot(Rect.bounding(p2)!.w, Rect.bounding(p2)!.h))
                    print("[shapes-debug] seed \(seed) \(kind): ellipse \(e?.error ?? -1) polygon \(g?.error ?? -1) corners \(g?.corners.count ?? 0) sharp \(g?.sharpness ?? -1) got \(got)")
                }
                if got == kind { correct += 1 } else { failures.append("seed \(seed) \(kind) → \(got)") }
            }
        }
        // Pinned: the current fitter recognizes every variation; a regression shows which.
        XCTAssertGreaterThanOrEqual(Double(correct) / Double(total), 0.95, failures.joined(separator: "; "))
        if !failures.isEmpty { print("[shapes] misfits: \(failures)") }
    }

    func test_rejects() {
        XCTAssertNil(ShapeFitter.fit([]))
        XCTAssertNil(ShapeFitter.fit([StrokePoint(x: 0, y: 0)]))
        XCTAssertNil(ShapeFitter.fit([StrokePoint(x: 0, y: 0), StrokePoint(x: 3, y: 3)]), "too small")
        XCTAssertNil(ShapeFitter.fit([StrokePoint(x: .nan, y: 0), StrokePoint(x: 0, y: .infinity)]))
        // A "V" is neither a line nor an arrow.
        let v = InkFixtureSynth.record([Point(0, 0), Point(50, 80), Point(100, 0)], .init(durationMs: 500, pressure: 0.5, seed: 3))
        XCTAssertNil(ShapeFitter.fit(v))
    }

    func test_cleanPoints_andHold() {
        let rect = ShapeFitter.points(for: .rectangle, params: .object(["points": .array([[0, 0], [10, 0], [10, 5], [0, 5]].map { .array($0.map { .number($0) }) })]))
        XCTAssertEqual(rect.map(\.point), [Point(0, 0), Point(10, 0), Point(10, 5), Point(0, 5), Point(0, 0)])
        let circle = ShapeFitter.points(for: .circle, params: .object(["cx": .number(0), "cy": .number(0), "rx": .number(100), "ry": .number(100)]))
        XCTAssertEqual(circle.count, 211)
        XCTAssertEqual(circle.first, circle.last)
        for p in circle { XCTAssertEqual(hypot(p.x, p.y), 100, accuracy: 1e-9) }
        XCTAssertEqual(ShapeFitter.points(for: .circle, params: .object(["cx": .number(0), "cy": .number(0), "rx": .number(1), "ry": .number(1)])).count, 25)
        let arrow = ShapeFitter.points(for: .arrow, params: .object(["x1": .number(0), "y1": .number(0), "x2": .number(100), "y2": .number(0), "head": .number(10)]))
        XCTAssertEqual(arrow.count, 5)
        XCTAssertEqual(arrow[2].x, 100 - 10 * 0.8660254037844387, accuracy: 1e-9)
        XCTAssertEqual(abs(arrow[2].y), 5, accuracy: 1e-9)
        XCTAssertEqual(arrow[2].y, -arrow[4].y, accuracy: 1e-9)
        XCTAssertEqual(ShapeFitter.points(for: .line, params: .object([:])), [])
        // Hold: still for 500 ms after drawing.
        var pts = (0..<50).map { StrokePoint(x: Double($0) * 2, y: 0, time: Double($0) * 8) }
        let lastMove = pts.last!.time
        pts.append(contentsOf: (1...10).map { StrokePoint(x: 98 + Double($0 % 2), y: 0.5, time: lastMove + Double($0) * 40) })
        XCTAssertFalse(ShapeFitter.holdDetected(pts, now: lastMove + 400))
        XCTAssertTrue(ShapeFitter.holdDetected(pts, now: lastMove + 510))
        XCTAssertFalse(ShapeFitter.holdDetected([StrokePoint(x: 0, y: 0), StrokePoint(x: 1, y: 0, time: 900)], now: 2000), "never moved")
        XCTAssertFalse(ShapeFitter.holdDetected([], now: 1000))
    }
}
