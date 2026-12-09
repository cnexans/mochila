import CoreGraphics
import LibretaCore
import XCTest

/// Tools, layout and selection geometry: pure logic.
final class ToolStateTests: XCTestCase {
    func testDefaultInkFollowsThePaper() {
        let t = ToolState(defaults: nil)
        t.tool = .ballpoint
        XCTAssertEqual(t.strokeStyle(paper: .organic)?.color.prefix(7), "#1C1C1E")
        XCTAssertEqual(t.color(for: .ballpoint, paper: .black), PaperPalette.colors(for: .black).defaultInk.hexRGB,
                       "automatic ink is white-ish on black paper")
        t.setColor("#2B59C3")
        XCTAssertEqual(t.color(for: .ballpoint, paper: .black), "#2B59C3", "an explicit color wins")
        t.tool = .highlighter
        XCTAssertEqual(t.color(for: .highlighter, paper: .organic), "#F4C842")
        XCTAssertNotEqual(t.strokeStyle(paper: .organic)?.color.suffix(2), "FF", "highlighter ink is translucent")
        t.tool = .lasso
        XCTAssertNil(t.strokeStyle(paper: .organic), "the lasso draws no ink")
    }

    /// Finding: on «Negra» the first color button was black (invisible ink). The paper's default ink comes first and
    /// means «automático»; a stored default ink (black or white) follows the paper.
    func testFirstSwatchIsThePapersInkAndMeansAutomatic() {
        let t = ToolState(defaults: nil)
        t.tool = .ballpoint
        let black = t.swatches(paper: .black)
        XCTAssertEqual(black.first, ToolState.Swatch(hex: "#F5F5F5", automatic: true), "white first on black paper")
        XCTAssertFalse(black.dropFirst().contains { $0.hex == "#1C1C1E" }, "no black button on black paper")
        XCTAssertEqual(t.swatches(paper: .white).first, ToolState.Swatch(hex: "#1C1C1E", automatic: true))
        XCTAssertEqual(t.swatches(paper: .white).count, InkPalette.defaultFavorites.count)
        t.setColor("#1C1C1E") // «Negro» picked on white paper (or an older stored value)
        XCTAssertNil(t.explicitColor, "a default ink is automatic")
        XCTAssertEqual(t.color(for: .ballpoint, paper: .black), "#F5F5F5", "…so it turns white on «Negra»")
        XCTAssertEqual(t.color(for: .ballpoint, paper: .white), "#1C1C1E")
        t.setColor("#C8352E")
        XCTAssertEqual(t.explicitColor, "#C8352E")
        t.setAutomaticColor()
        XCTAssertNil(t.explicitColor)
        t.tool = .highlighter
        XCTAssertEqual(t.swatches(paper: .black).first?.hex, "#F4C842", "the highlighter's automatic color")
    }

    func testWidthIsClampedAndPresetsAreDetected() {
        let t = ToolState(defaults: nil)
        t.tool = .fountain
        XCTAssertEqual(t.currentPresetIndex, 1)
        t.setWidth(1000, for: .fountain)
        XCTAssertEqual(t.currentWidth, InkGeometry.widthSliderRange.upperBound)
        t.setWidth(.nan, for: .fountain)
        XCTAssertEqual(t.currentWidth, InkGeometry.widthSliderRange.upperBound, "NaN is ignored")
        t.setWidth(-3, for: .fountain)
        XCTAssertEqual(t.currentWidth, InkGeometry.widthSliderRange.lowerBound)
        XCTAssertNil(t.currentPresetIndex)
    }

    func testPreviousToolAndShortcuts() {
        let t = ToolState(defaults: nil)
        t.tool = .pencil
        t.tool = .eraser
        t.switchToPrevious()
        XCTAssertEqual(t.tool, .pencil)
        XCTAssertEqual(EditorTool.forShortcut("E"), .eraser)
        XCTAssertEqual(EditorTool.forShortcut("l"), .lasso)
        XCTAssertNil(EditorTool.forShortcut("z"))
    }

    func testFavoritePensAndPersistence() throws {
        let suite = "libreta.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let t = ToolState(defaults: defaults)
        t.tool = .fountain
        t.setColor("#C8352E")
        t.setWidth(3.5, for: .fountain)
        t.saveCurrentPen(paper: .organic)
        t.saveCurrentPen(paper: .organic)
        XCTAssertEqual(t.favoritePens.count, 1, "the same pen is saved once")
        t.eraserMode = .precise
        let reloaded = ToolState(defaults: defaults)
        XCTAssertEqual(reloaded.tool, .fountain)
        XCTAssertEqual(reloaded.currentWidth, 3.5)
        XCTAssertEqual(reloaded.favoritePens, t.favoritePens)
        XCTAssertEqual(reloaded.eraserMode, .precise)
        reloaded.tool = .ballpoint
        reloaded.apply(t.favoritePens[0])
        XCTAssertEqual(reloaded.tool, .fountain)
        XCTAssertEqual(reloaded.color(for: .fountain, paper: .organic), "#C8352E")
    }

    func testUITestingToolsAreNotPersisted() {
        let t = ToolState(defaults: nil)
        t.tool = .marker
        XCTAssertEqual(ToolState(defaults: nil).tool, .ballpoint)
    }
}

final class PageLayoutTests: XCTestCase {
    let a4 = Size(width: 595.28, height: 841.89)

    func testFramesAreStackedAndCentered() {
        let l = PageLayout(sizes: [a4, Size(width: 841.89, height: 595.28), a4])
        XCTAssertEqual(l.count, 3)
        XCTAssertEqual(l.size.width, 841.89 + 2 * PageLayout.margin, accuracy: 0.01)
        XCTAssertEqual(l.frames[0].minY, PageLayout.margin)
        XCTAssertEqual(l.frames[1].minY, l.frames[0].maxY + PageLayout.gap, accuracy: 0.01)
        XCTAssertEqual(l.frames[0].midX, l.size.width / 2, accuracy: 0.01)
        XCTAssertEqual(l.frames[1].minX, PageLayout.margin, accuracy: 0.01)
        XCTAssertEqual(l.size.height, l.frames[2].maxY + PageLayout.margin, accuracy: 0.01)
    }

    func testHitTestingAndVisiblePages() {
        let l = PageLayout(sizes: Array(repeating: a4, count: 300))
        let f = l.frames[150]
        XCTAssertEqual(l.pageIndex(at: CGPoint(x: f.midX, y: f.midY)), 150)
        XCTAssertNil(l.pageIndex(at: CGPoint(x: f.midX, y: f.maxY + 4)), "the gap is no page")
        XCTAssertNil(l.pageIndex(at: CGPoint(x: 2, y: f.midY)), "the margin is no page")
        XCTAssertEqual(l.visibleIndices(in: CGRect(x: 0, y: f.minY + 10, width: 600, height: 400)), 150..<151)
        XCTAssertEqual(l.visibleIndices(in: CGRect(x: 0, y: f.maxY + 2, width: 600, height: 900)), 151..<153,
                       "a rect starting in a gap begins with the next page")
        XCTAssertEqual(l.dominantIndex(in: CGRect(x: 0, y: f.maxY - 100, width: 600, height: 800)), 151)
        let p = l.pagePoint(CGPoint(x: f.minX + 10, y: f.minY + 20), page: 150)
        XCTAssertEqual(p, Point(10, 20))
        XCTAssertEqual(l.documentPoint(p, page: 150), CGPoint(x: f.minX + 10, y: f.minY + 20))
    }

    func testZoomSteps() {
        XCTAssertEqual(ZoomSteps.zoomIn(from: 1), 1.1)
        XCTAssertEqual(ZoomSteps.zoomOut(from: 1), 0.9)
        XCTAssertEqual(ZoomSteps.zoomIn(from: 8), 8)
        XCTAssertEqual(ZoomSteps.zoomOut(from: 0.25), 0.25)
        XCTAssertEqual(ZoomSteps.clamp(20), 8)
        XCTAssertEqual(ZoomSteps.clamp(0.01), 0.25)
        XCTAssertEqual(ZoomSteps.label(1.2), "120 %")
        XCTAssertEqual(ZoomSteps.fitWidth(pageWidth: 500, viewWidth: 1048), 2, accuracy: 0.001)
    }
}

final class SelectionGeometryTests: XCTestCase {
    let g = SelectionGeometry(bounds: Rect(x: 100, y: 100, w: 200, h: 100))

    func testHandlesAndInside() {
        let box = g.box
        XCTAssertEqual(g.hit(Point(box.maxX, box.maxY), zoom: 1), .handle(.bottomRight))
        XCTAssertEqual(g.hit(Point(box.minX + 1, box.minY), zoom: 1), .handle(.topLeft))
        XCTAssertEqual(g.hit(g.position(.rotate, zoom: 1), zoom: 1), .handle(.rotate))
        XCTAssertEqual(g.hit(Point(200, 150), zoom: 1), .inside)
        XCTAssertNil(g.hit(Point(500, 500), zoom: 1))
        // Handles keep their screen size: at 4× the tolerance is a quarter in page points.
        XCTAssertNil(g.hit(Point(box.maxX + 4, box.maxY + 4), zoom: 4))
        XCTAssertEqual(g.hit(Point(box.maxX + 4, box.maxY + 4), zoom: 1), .handle(.bottomRight))
    }

    func testCornerScaleKeepsTheOppositeCorner() {
        let box = g.box
        let t = g.transform(for: .handle(.bottomRight), from: Point(box.maxX, box.maxY),
                            to: Point(box.maxX + box.w, box.maxY + box.h))
        let fixed = t.apply(Point(box.minX, box.minY))
        XCTAssertEqual(fixed.x, box.minX, accuracy: 0.001)
        XCTAssertEqual(fixed.y, box.minY, accuracy: 0.001)
        let moved = t.apply(Point(box.maxX, box.maxY))
        XCTAssertEqual(moved.x, box.maxX + box.w, accuracy: 0.001)
        let proportional = g.transform(for: .handle(.bottomRight), from: Point(box.maxX, box.maxY),
                                       to: Point(box.maxX + box.w, box.maxY), constrain: true)
        let b = SelectionGeometry.transformedBounds(box, by: proportional)
        XCTAssertEqual(b.w / b.h, box.w / box.h, accuracy: 0.001, "⇧ keeps the proportions")
    }

    func testMoveConstrainAndRotateSnap() {
        let move = g.transform(for: .inside, from: Point(150, 150), to: Point(190, 160), constrain: true)
        XCTAssertEqual(move.apply(Point(0, 0)), Point(40, 0), "⇧ keeps the move horizontal")
        let c = g.box.center
        let r = g.transform(for: .handle(.rotate), from: Point(c.x, c.y - 100), to: Point(c.x + 100, c.y + 8), constrain: true)
        let p = r.apply(Point(c.x, c.y - 100))
        XCTAssertEqual(p.x, c.x + 100, accuracy: 0.01, "snapped to 90°")
        XCTAssertEqual(p.y, c.y, accuracy: 0.01)
    }
}

final class ShapeToolTests: XCTestCase {
    @MainActor
    func testExplicitShapesFromADrag() throws {
        let rect = try XCTUnwrap(CanvasDocumentView.explicitShape(.rectangle, from: Point(10, 10), to: Point(110, 60)))
        XCTAssertEqual(rect.kind, .rectangle)
        XCTAssertGreaterThanOrEqual(rect.points.count, 4)
        let xs = rect.points.map(\.x), ys = rect.points.map(\.y)
        XCTAssertEqual(xs.min()!, 10, accuracy: 0.5)
        XCTAssertEqual(xs.max()!, 110, accuracy: 0.5)
        XCTAssertEqual(ys.max()!, 60, accuracy: 0.5)
        let circle = try XCTUnwrap(CanvasDocumentView.explicitShape(.ellipse, from: Point(0, 0), to: Point(100, 100)))
        XCTAssertEqual(circle.points.map(\.x).max()!, 100, accuracy: 1)
        XCTAssertNotNil(CanvasDocumentView.explicitShape(.arrow, from: Point(0, 0), to: Point(100, 0)))
        XCTAssertNil(CanvasDocumentView.explicitShape(.line, from: Point(0, 0), to: Point(1, 0)), "a click draws nothing")
    }
}
