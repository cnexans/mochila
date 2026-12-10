import AppKit
import LibretaCore
import XCTest

/// The ink, shimmer and edge layers both page views use, and the pen tap rule (docs/APP_NOTES.md "Canvas").
/// Hostless macOS test bundles cannot create NSViews (no NSApplication), so `PageView` itself is covered by the
/// UI tests and its iPad twin `PadPageView` by LibretaPadTests/PadPageViewTests; this file checks the shared parts.
@MainActor
final class CanvasLayerTests: XCTestCase {
    var lib: TempLibrary!

    override func setUp() async throws { lib = try TempLibrary() }
    override func tearDown() async throws { lib = nil }

    private static let page = Page(id: "p", notebookId: "n", sortKey: "a", paper: .default, bookmarked: false,
                                   createdAt: 0, updatedAt: 0)

    private func pencilOutline(seed: UInt64) -> (CGPath, Paint) {
        let pts = (0...30).map { StrokePoint(x: 40 + Double($0) * 4, y: 80 + sin(Double($0) / 3) * 6, pressure: 0.6, tilt: 50, time: Double($0) * 8) }
        let outline = InkGeometry.outline(points: pts, style: StrokeStyle(tool: .pencil, color: "#3A3A3CFF", width: 2), seed: seed)
        return (CGDisplayListRenderer.cgPath(outline.paths[0]), outline.paint)
    }

    func testPencilWetAndPendingInkCarryTheGrain() throws {
        let wet = CAShapeLayer(), highlighter = CAShapeLayer(), grain = WetGrainMask()
        let (path, paint) = pencilOutline(seed: 7)
        XCTAssertNotNil(paint.grain)
        InkLayers.setWet(path: path, paint: paint, page: Self.page, wet: wet, highlighter: highlighter, grain: grain, resolution: 2)
        XCTAssertTrue(wet.mask === grain, "wet pencil ink is masked by the grain")
        XCTAssertGreaterThan(grain.tileCount, 0)
        XCTAssertNotNil(wet.path)
        InkLayers.setWet(path: nil, paint: nil, page: Self.page, wet: wet, highlighter: highlighter, grain: grain, resolution: 2)
        XCTAssertNil(wet.mask)
        XCTAssertNil(wet.path)
        XCTAssertEqual(grain.tileCount, 0)
        let pending = InkLayers.pending(path: path, paint: paint, page: Self.page, frame: CGRect(x: 0, y: 0, width: 300, height: 300),
                                        contentsScale: 2, actions: [:], resolution: 2)
        XCTAssertNotNil(pending.mask, "pending pencil ink is masked by the same grain")
        // A ballpoint has no grain.
        let ball = InkGeometry.outline(points: Fixtures.line(10, 90, y: 20), style: Fixtures.style, seed: 1)
        InkLayers.setWet(path: CGDisplayListRenderer.cgPath(ball.paths[0]), paint: ball.paint, page: Self.page, wet: wet, highlighter: highlighter,
                         grain: grain, resolution: 2)
        XCTAssertNil(wet.mask)
        XCTAssertNil(InkLayers.pending(path: path, paint: ball.paint, page: Self.page, frame: .zero, contentsScale: 1, actions: [:], resolution: 1).mask)
    }

    func testGrainMaskMatchesTheCoreGrain() throws {
        let texture = GrainTexture(seed: 42, scale: 0.75, strength: 0.6)
        let image = try XCTUnwrap(GrainMask.image(rect: CGRect(x: 10, y: 20, width: 8, height: 8), texture: texture, resolution: 2))
        XCTAssertEqual(image.width, 16)
        let p = Fixtures.pixel(image, 3, 5)
        let expected = InkGeometry.grainAlpha(x: 10 + 3.5 / 2, y: 20 + 5.5 / 2, texture: texture)
        XCTAssertEqual(Double(p.a) / 255, expected, accuracy: 0.01, "row 0 is the top of the rect (y down)")
    }

    func testPageEdgeIsVisibleOnDarkCanvasAndBlackPaper() {
        let light = PageEdge.style(paper: .white, darkAppearance: false)
        let dark = PageEdge.style(paper: .white, darkAppearance: true)
        let black = PageEdge.style(paper: .black, darkAppearance: true)
        XCTAssertEqual(dark.border.components?.first, 1, "a light hairline on the dark canvas")
        XCTAssertGreaterThan(black.border.alpha, dark.border.alpha)
        XCTAssertGreaterThan(light.border.alpha, 0)
    }

    /// Finding: the text editor had a fixed 72 % white background, unreadable with light ink on «Negra» paper.
    func testTextEditorBackgroundFollowsThePaper() throws {
        let black = TextEditorChrome.background(paper: .black)
        let comps = try XCTUnwrap(black.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components)
        XCTAssertLessThan(comps[0] + comps[1] + comps[2], 0.5, "dark paper → dark editor background")
        let ink = PaperPalette.colors(for: .black).defaultInk
        XCTAssertGreaterThan(Double(ink.r) / 255 - comps[0], 0.6, "white ink stays readable")
        let yellow = try XCTUnwrap(TextEditorChrome.background(paper: .yellow).components)
        XCTAssertEqual(yellow[2], Double(PaperPalette.colors(for: .yellow).paper.b) / 255, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(TextEditorChrome.background(paper: .white).alpha, 0.85)
    }

    // MARK: Pen tap (SPEC "Lasso": a tap on a text box or image selects it with any tool)

    func testPenTapOnATextBoxOrImageSelectsIt() throws {
        let m = try lib.editor()
        let page = m.pages[0]
        m.beginNewText(pageId: page.id, at: Point(100, 100))
        m.commitText("Hola")
        let box = try XCTUnwrap(m.elements(page.id).first)
        let tap = [StrokePoint(x: 110, y: 108, time: 0), StrokePoint(x: 110.5, y: 108.2, time: 60)]
        XCTAssertEqual(PenTap.target(points: tap, zoom: 1, model: m, pageId: page.id), box.id)
        let drag = [StrokePoint(x: 110, y: 108, time: 0), StrokePoint(x: 130, y: 108, time: 60)]
        XCTAssertNil(PenTap.target(points: drag, zoom: 1, model: m, pageId: page.id), "a stroke over the box inks")
        let slow = [StrokePoint(x: 110, y: 108, time: 0), StrokePoint(x: 110, y: 108, time: 600)]
        XCTAssertNil(PenTap.target(points: slow, zoom: 1, model: m, pageId: page.id), "a long press with the pen is a dot")
        let elsewhere = [StrokePoint(x: 400, y: 600, time: 0)]
        XCTAssertNil(PenTap.target(points: elsewhere, zoom: 1, model: m, pageId: page.id), "a dot on the paper stays a dot")
        XCTAssertTrue(PenTap.isTap([StrokePoint(x: 0, y: 0), StrokePoint(x: 0.5, y: 0, time: 10)], zoom: 4) == true)
        XCTAssertFalse(PenTap.isTap([StrokePoint(x: 0, y: 0), StrokePoint(x: 1, y: 0, time: 10)], zoom: 4), "3 screen points at 400 %")
    }
}
