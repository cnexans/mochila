import LienzoCore
import UIKit
import XCTest

/// CA13 with Apple Pencil (docs/SPEC-MOBILE.md: "Apple Pencil: tap/drag like a finger"). XCUITest
/// cannot synthesize Pencil touches, so these tests feed `.pencil` touches to the canvas input view
/// (`CanvasInputView`, the only code that looks at the touch type) and drive the card gestures, which
/// SwiftUI delivers alike for fingers and the Pencil, through the same model entry points.
@MainActor
final class PadPencilTests: XCTestCase {
    private var h: PadHarness!
    private var input: CanvasInputView!

    override func setUpWithError() throws {
        try super.setUpWithError()
        h = try PadHarness()
        input = CanvasInputView(frame: CGRect(origin: .zero, size: h.app.canvas.canvasSize))
        input.app = h.app
    }

    override func tearDown() {
        input = nil
        h.tearDown()
        super.tearDown()
    }

    /// A touch of the given kind (UIKit has no public initializer for real touches).
    private final class FakeTouch: UITouch {
        private let kind: UITouch.TouchType
        init(_ kind: UITouch.TouchType) {
            self.kind = kind
            super.init()
        }
        override var type: UITouch.TouchType { kind }
    }

    /// Delivers a touch of `kind` to the canvas recognizers, as UIKit does before a gesture starts.
    private func touch(_ kind: UITouch.TouchType) {
        let recognizers = input.backgroundRecognizers
        for recognizer in [recognizers.tap, recognizers.doubleTap, recognizers.pan] {
            XCTAssertTrue(input.gestureRecognizer(recognizer, shouldReceive: FakeTouch(kind)))
        }
        XCTAssertEqual(input.lastTouchType, kind)
    }

    func testDragModeFollowsTheTouchType() {
        XCTAssertEqual(CanvasInputView.backgroundDrag(for: .direct), .pan)
        XCTAssertEqual(CanvasInputView.backgroundDrag(for: .pencil), .pan, "the Pencil drags like a finger")
        XCTAssertEqual(CanvasInputView.backgroundDrag(for: .indirectPointer), .marquee, "trackpad / mouse select like on macOS")
    }

    func testPencilDragOnEmptyCanvasPansLikeAFinger() throws {
        let board = try h.makeBoard()
        let note = try h.addNote("Idea", on: board, at: CGPoint(x: 0, y: 0))
        h.app.canvas.select(note.id)

        for kind: UITouch.TouchType in [.direct, .pencil] {
            let before = h.app.canvas.viewport.offset
            touch(kind)
            input.backgroundDragBegan(at: CGPoint(x: 612, y: 412), translation: CGPoint(x: 12, y: 12))
            XCTAssertEqual(input.backgroundDrag, .pan)
            input.backgroundDragChanged(at: CGPoint(x: 700, y: 500), translation: CGPoint(x: 88, y: 88))
            input.backgroundDragEnded()
            XCTAssertNil(input.backgroundDrag)
            XCTAssertNil(h.app.canvas.marquee, "\(kind.rawValue): no selection marquee")
            XCTAssertEqual(h.app.canvas.viewport.offset.x, before.x + 100, accuracy: 0.001, "\(kind.rawValue) pans")
            XCTAssertEqual(h.app.canvas.viewport.offset.y, before.y + 100, accuracy: 0.001)
            XCTAssertEqual(h.app.canvas.selection, [note.id], "panning keeps the selection")
        }
        XCTAssertEqual(try h.store.item(note.id)?.x, 0, "panning never moves cards")
    }

    func testPointerDragOnEmptyCanvasStillSelectsWithAMarquee() throws {
        let board = try h.makeBoard()
        let a = try h.addNote("A", on: board, at: CGPoint(x: 0, y: 0))
        let b = try h.addNote("B", on: board, at: CGPoint(x: 300, y: 0))
        let before = h.app.canvas.viewport.offset
        let start = h.app.canvas.viewport.toScreen(CGPoint(x: -40, y: -40))
        let end = h.app.canvas.viewport.toScreen(CGPoint(x: 600, y: 200))

        touch(.indirectPointer)
        input.backgroundDragBegan(at: CGPoint(x: start.x + 5, y: start.y + 5), translation: CGPoint(x: 5, y: 5))
        XCTAssertEqual(input.backgroundDrag, .marquee)
        input.backgroundDragChanged(at: end, translation: CGPoint(x: end.x - start.x - 5, y: end.y - start.y - 5))
        XCTAssertNotNil(h.app.canvas.marquee)
        XCTAssertEqual(Set(h.app.canvas.selection), [a.id, b.id])
        input.backgroundDragEnded()
        XCTAssertNil(h.app.canvas.marquee)
        XCTAssertEqual(h.app.canvas.viewport.offset, before, "a marquee does not pan")
    }

    func testPencilTapAndDoubleTapOnEmptyCanvas() throws {
        let board = try h.makeBoard()
        let note = try h.addNote("Idea", on: board, at: CGPoint(x: 0, y: 0))
        h.app.canvas.select(note.id)

        touch(.pencil)
        let empty = h.app.canvas.viewport.toScreen(CGPoint(x: 600, y: 400))
        input.backgroundTapped(at: empty)
        XCTAssertTrue(h.app.canvas.selection.isEmpty, "a Pencil tap on empty canvas deselects")

        touch(.pencil)
        h.app.backgroundDoubleTapped(at: empty)
        let created = try h.items(on: board.id).filter { $0.id != note.id }
        XCTAssertEqual(created.count, 1, "a Pencil double tap creates a note there")
        XCTAssertEqual(created.first?.kind, .note)
    }

    /// Cards: SwiftUI hands Pencil taps and drags to the same gestures as fingers.
    func testPencilCreatesMovesConnectsAndEditsCards() throws {
        let board = try h.makeBoard()
        let a = try h.addNote("Origen", on: board, at: CGPoint(x: 0, y: 0))
        let b = try h.addNote("Destino", on: board, at: CGPoint(x: 400, y: 0))
        touch(.pencil)

        // Tap selects.
        h.app.cardTapped(a.id)
        XCTAssertEqual(h.app.canvas.selection, [a.id])

        // Drag moves.
        let start = h.app.canvas.viewport.toScreen(CGPoint(x: 20, y: 20))
        let end = CGPoint(x: start.x + 60, y: start.y + 30)
        h.app.cardDragChanged(a.id, translation: CGSize(width: 60, height: 30), location: end)
        h.app.cardDragEnded(a.id, translation: CGSize(width: 60, height: 30), location: end)
        let moved = try XCTUnwrap(h.store.item(a.id))
        XCTAssertEqual(moved.x, Double(60 / h.app.canvas.viewport.scale), accuracy: 0.5)
        XCTAssertEqual(moved.y, Double(30 / h.app.canvas.viewport.scale), accuracy: 0.5)

        // Conectar: tap the source, then the target.
        h.app.canvas.clearSelection()
        h.app.startConnectMode()
        h.app.cardTapped(a.id)
        h.app.cardTapped(b.id)
        let connections = try h.store.connections(in: board.id)
        XCTAssertEqual(connections.map(\.fromId), [a.id])
        XCTAssertEqual(connections.map(\.toId), [b.id])

        // Double tap edits.
        h.app.cardDoubleTapped(b.id)
        XCTAssertEqual(h.app.canvas.editing?.itemId, b.id)
    }
}
