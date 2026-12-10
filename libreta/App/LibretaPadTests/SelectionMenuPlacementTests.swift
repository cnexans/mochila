import CoreGraphics
import XCTest

/// Where the iPad's floating selection menu goes (`PadSelectionMenuPlacement`).
@MainActor
final class SelectionMenuPlacementTests: XCTestCase {
    private let canvas = CGSize(width: 1000, height: 700)
    private let menu = CGSize(width: 520, height: 48)

    /// The rotate handle's touch area in canvas points (drawn `rotateDistance / handleScale` above the box, grabbed
    /// within `handleTolerance`).
    private func rotateHandleArea(_ box: CGRect) -> CGRect {
        let y = box.minY - SelectionGeometry.rotateDistance / PadCanvasView.handleScale
        let r = PadCanvasView.handleTolerance
        return CGRect(x: box.midX - r, y: y - r, width: 2 * r, height: 2 * r)
    }

    /// Finding (round 4): the menu's frame ended 28 pt above the selection, over the rotate handle (≈ 37 pt above),
    /// so a press on the handle went to the menu and a lasso selection could not be rotated.
    func testMenuAboveTheSelectionClearsTheRotateHandle() {
        let box = CGRect(x: 300, y: 300, width: 200, height: 120)
        let f = PadSelectionMenuPlacement.frame(selection: box, menu: menu, container: canvas)
        XCTAssertLessThan(f.maxY, box.minY, "above the selection")
        XCTAssertFalse(f.intersects(rotateHandleArea(box)), "\(f) covers the rotate handle \(rotateHandleArea(box))")
        XCTAssertEqual(f.midX, box.midX, accuracy: 0.5, "centered")
        // Narrow windows: the scroll view adds the shadow room around the capsule; the handle itself stays clear.
        let room = PadSelectionMenuPlacement.shadowRoom
        let handleTop = box.minY - SelectionGeometry.rotateDistance / PadCanvasView.handleScale - PadCanvasView.handleSize / 2
        XCTAssertLessThan(f.maxY + room, handleTop)
    }

    func testMenuGoesBelowWhenThereIsNoRoomAboveAndClearsTheCorners() {
        let box = CGRect(x: 300, y: 60, width: 200, height: 120)
        let f = PadSelectionMenuPlacement.frame(selection: box, menu: menu, container: canvas)
        XCTAssertGreaterThanOrEqual(f.minY, box.maxY + PadCanvasView.handleTolerance, "below the corner handles' touch area")
        XCTAssertLessThanOrEqual(f.maxY, canvas.height)
    }

    func testMenuStaysInsideTheCanvas() {
        let box = CGRect(x: 900, y: 400, width: 90, height: 60)
        let f = PadSelectionMenuPlacement.frame(selection: box, menu: menu, container: canvas)
        XCTAssertGreaterThanOrEqual(f.minX, 0)
        XCTAssertLessThanOrEqual(f.maxX, canvas.width)
        let narrow = PadSelectionMenuPlacement.frame(selection: box, menu: menu, container: CGSize(width: 320, height: 700))
        XCTAssertEqual(narrow.width, 320, "scrolls sideways in a narrow window")
    }

    /// Round 4: on a narrow canvas «Seleccionar todo» and the last tools were off screen with no hint; the row now
    /// shows a fade + chevron on the side that hides content.
    func testToolRowShowsWhichSideHidesTools() {
        XCTAssertTrue(PadToolRow.overflow(content: CGRect(x: 0, y: 0, width: 600, height: 40), width: 800) == (false, false))
        XCTAssertTrue(PadToolRow.overflow(content: CGRect(x: 0, y: 0, width: 1000, height: 40), width: 800) == (false, true))
        XCTAssertTrue(PadToolRow.overflow(content: CGRect(x: -200, y: 0, width: 1000, height: 40), width: 800) == (true, false))
        XCTAssertTrue(PadToolRow.overflow(content: CGRect(x: -100, y: 0, width: 1000, height: 40), width: 800) == (true, true))
    }
}
