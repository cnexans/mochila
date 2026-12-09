import LibretaCore
import UIKit
import XCTest

/// Layers of the iPad page view (docs/APP_NOTES.md "iPad ▸ Canvas").
@MainActor
final class PadPageViewTests: XCTestCase {
    private var lib: PadTempLibrary!

    override func setUp() async throws { lib = try PadTempLibrary() }
    override func tearDown() async throws { lib = nil }

    private static var tile: CGImage {
        let ctx = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return ctx.makeImage()!
    }

    /// Finding: the detail tile (above the base render at high zoom) kept showing excluded / erased elements.
    func testExclusionsAndEraserPreviewDropTheStaleDetailTile() throws {
        let m = try lib.editor()
        let view = PadPageView(page: m.pages[0], index: 0)
        view.detailLayer.contents = Self.tile
        XCTAssertTrue(view.hasDetail)
        view.setExcluded(["dragged"])
        XCTAssertFalse(view.hasDetail, "the lasso drag must not leave a ghost of the selection")
        view.detailLayer.contents = Self.tile
        view.setEraserPreview([])
        XCTAssertFalse(view.hasDetail, "the eraser preview must be visible at high zoom")
        view.detailLayer.contents = Self.tile
        view.setExcluded([])
        XCTAssertFalse(view.hasDetail, "the box being typed in is not drawn twice")
    }

    func testPencilInkCarriesTheGrainAndThePageHasAnEdge() throws {
        let m = try lib.editor()
        let view = PadPageView(page: m.pages[0], index: 0)
        let pts = (0...30).map { StrokePoint(x: 40 + Double($0) * 4, y: 80, pressure: 0.6, tilt: 50, time: Double($0) * 8) }
        let outline = InkGeometry.outline(points: pts, style: StrokeStyle(tool: .pencil, color: "#3A3A3CFF", width: 2), seed: 3)
        let path = CGDisplayListRenderer.cgPath(outline.paths[0])
        view.setWet(path: path, paint: outline.paint)
        XCTAssertTrue(view.wetLayer.mask === view.wetGrain)
        view.setWet(path: nil, paint: nil)
        XCTAssertNil(view.wetLayer.mask)
        view.addPending(path: path, paint: outline.paint)
        XCTAssertNotNil(view.pendingLayer.sublayers?.last?.mask)
        XCTAssertGreaterThan(view.layer.borderWidth, 0, "a hairline border around the page")
        XCTAssertGreaterThan(view.layer.shadowOpacity, 0)
        view.setRecognizing(Rect(x: 10, y: 10, w: 50, h: 20))
        XCTAssertTrue(view.shimmerLayer.isShimmering)
        view.setRecognizing(nil)
        XCTAssertFalse(view.shimmerLayer.isShimmering)
    }
}
