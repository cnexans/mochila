import LibretaCore
import UIKit
import XCTest

/// «Mano» on iPad (docs/SPEC.md "UI"; user request: "no puedes navegar un PDF con el lápiz"): with the hand every
/// pointer — the Pencil included — goes to the scroll view (pan, pinch, double-tap zoom) and never to the drawing
/// input or the tap actions. The simulator has no Pencil: `EditorPadUITests.test_handToolOnlyScrollsAndZooms`
/// drives the same routing with fingers in «Dibujar con el dedo» mode, these check the Pencil's routing on the real
/// canvas view.
@MainActor
final class HandToolPadTests: XCTestCase {
    private var lib: PadTempLibrary!

    override func setUp() async throws { lib = try PadTempLibrary() }
    override func tearDown() async throws { lib = nil }

    func testPolicyWithTheHand() {
        var pencilOnly = TouchPolicy()
        pencilOnly.pencilSeen = true
        let fingersDraw = TouchPolicy()
        for policy in [pencilOnly, fingersDraw] {
            let pen = AppliedTouchPolicy(policy: policy, hand: false)
            XCTAssertEqual(pen.panTouchTypes, [.direct], "the Pencil draws, it does not scroll")
            XCTAssertEqual(pen.panTouchesRequired, policy.panTouchesRequired)
            let hand = AppliedTouchPolicy(policy: policy, hand: true)
            XCTAssertEqual(Set(hand.panTouchTypes.map(\.rawValue)),
                           Set([UITouch.TouchType.direct, .pencil, .indirectPointer].map(\.rawValue)),
                           "with the hand the Pencil and a pointer drag pan like a finger")
            XCTAssertEqual(hand.panTouchesRequired, 1, "one contact pans, even with «Dibujar con el dedo»")
            XCTAssertTrue(hand.doubleTapTouchTypes.contains(.pencil), "a Pencil double tap toggles the zoom")
        }
    }

    private func makeCanvas(fingersDraw: Bool = false) throws -> PadCanvasView {
        let model = try lib.editor()
        let app = AppModel(location: LibraryLocation(root: lib.root), sessionId: "pad-tests", persistTools: false)
        let settings = PadSettings(defaults: nil, environment: [
            "LIBRETA_UI_TESTING": "1", "LIBRETA_UI_TEST_PENCIL_SEEN": "1", "LIBRETA_UI_TEST_FINGER_DRAWING": fingersDraw ? "1" : "0",
        ])
        let canvas = PadCanvasView(model: model, app: app, settings: settings, state: PadEditorState())
        canvas.frame = CGRect(x: 0, y: 0, width: 1000, height: 700)
        canvas.layoutIfNeeded()
        return canvas
    }

    private func types(_ r: UIGestureRecognizer) -> Set<Int> { Set(r.allowedTouchTypes.map(\.intValue)) }

    func testPencilPansAndNeverDrawsWithTheHand() throws {
        for fingersDraw in [false, true] {
            let canvas = try makeCanvas(fingersDraw: fingersDraw)
            let pan = canvas.scrollView.panGestureRecognizer
            let pencil = HandFakeTouch(type: .pencil), finger = HandFakeTouch(type: .direct)
            canvas.model.tools.tool = .ballpoint
            canvas.toolChanged()
            XCTAssertTrue(canvas.gestureRecognizer(canvas.inkRecognizer, shouldReceive: pencil), "a pen: the Pencil draws")
            XCTAssertFalse(types(pan).contains(Int(UITouch.TouchType.pencil.rawValue)), "a pen: the Pencil does not scroll")

            canvas.model.tools.tool = .hand
            canvas.toolChanged()
            XCTAssertTrue(types(pan).contains(Int(UITouch.TouchType.pencil.rawValue)), "the hand: the Pencil scrolls")
            XCTAssertTrue(types(pan).contains(Int(UITouch.TouchType.indirectPointer.rawValue)), "the hand: a mouse drag scrolls")
            XCTAssertEqual(pan.minimumNumberOfTouches, 1)
            XCTAssertFalse(canvas.gestureRecognizer(canvas.inkRecognizer, shouldReceive: pencil), "the hand: the Pencil never draws")
            XCTAssertFalse(canvas.gestureRecognizer(canvas.inkRecognizer, shouldReceive: finger), "the hand: a finger never draws")
            XCTAssertFalse(canvas.gestureRecognizer(canvas.fingerTap, shouldReceive: finger), "the hand: a tap selects nothing")
            XCTAssertFalse(canvas.gestureRecognizer(canvas.longPress, shouldReceive: finger), "the hand: no edit menu")
            XCTAssertTrue(canvas.gestureRecognizer(canvas.fingerDoubleTap, shouldReceive: pencil), "the hand: double tap zooms")
            XCTAssertTrue(types(canvas.fingerDoubleTap).contains(Int(UITouch.TouchType.pencil.rawValue)))
            XCTAssertFalse(canvas.inputActive)

            // Back to a pen: the Pencil draws again and the scroll view leaves it alone.
            canvas.model.tools.switchToPrevious()
            canvas.toolChanged()
            XCTAssertEqual(canvas.model.tools.tool, .ballpoint, "Pencil double tap «herramienta anterior»")
            XCTAssertTrue(canvas.gestureRecognizer(canvas.inkRecognizer, shouldReceive: pencil))
            XCTAssertFalse(types(pan).contains(Int(UITouch.TouchType.pencil.rawValue)))
            XCTAssertEqual(pan.minimumNumberOfTouches, fingersDraw ? 2 : 1)
            canvas.tearDown()
        }
    }

    func testPencilDoubleTapPreviousToolReachesTheHand() throws {
        let canvas = try makeCanvas()
        canvas.model.tools.tool = .hand
        canvas.toolChanged()
        XCTAssertEqual(PencilAction.previousTool.apply(to: canvas.model.tools), true)
        XCTAssertEqual(canvas.model.tools.tool, .ballpoint)
        XCTAssertEqual(PencilAction.previousTool.apply(to: canvas.model.tools), true)
        XCTAssertEqual(canvas.model.tools.tool, .hand, "the hand is a previous tool like any other")
        canvas.tearDown()
    }

    func testSpaceHeldIsATemporaryHand() throws {
        let canvas = try makeCanvas()
        canvas.model.tools.tool = .pencil
        canvas.toolChanged()
        canvas.spaceKey(down: true)
        XCTAssertEqual(canvas.model.tools.tool, .hand)
        XCTAssertFalse(canvas.gestureRecognizer(canvas.inkRecognizer, shouldReceive: HandFakeTouch(type: .pencil)))
        XCTAssertTrue(types(canvas.scrollView.panGestureRecognizer).contains(Int(UITouch.TouchType.pencil.rawValue)))
        canvas.spaceKey(down: false)
        XCTAssertEqual(canvas.model.tools.tool, .pencil, "released: back to the pencil")
        XCTAssertTrue(canvas.gestureRecognizer(canvas.inkRecognizer, shouldReceive: HandFakeTouch(type: .pencil)))
        canvas.spaceKey(down: false)
        XCTAssertEqual(canvas.model.tools.tool, .pencil, "a stray release changes nothing")
        canvas.tearDown()
    }
}

/// A touch of a given type (UIKit's are made by the system only).
private final class HandFakeTouch: UITouch {
    private let kind: UITouch.TouchType
    init(type: UITouch.TouchType) { kind = type; super.init() }
    override var type: UITouch.TouchType { kind }
}
