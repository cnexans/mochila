import LibretaCore
import UIKit
import XCTest

/// Palm rejection, «Dibujar con el dedo», Pencil double tap / squeeze, multi-finger taps and hardware-keyboard
/// shortcuts (docs/SPEC.md "Input ▸ iPad", CA4).
@MainActor
final class InputPolicyTests: XCTestCase {
    // MARK: Palm rejection (CA4)

    func testFingersDrawUntilAPencilIsSeenThenPanAndZoom() {
        var p = TouchPolicy()
        XCTAssertTrue(p.draws(.finger), "an iPad without a Pencil draws with the finger")
        XCTAssertEqual(p.panTouchesRequired, 2, "two fingers pan while one draws")
        p.pencilSeen = true
        XCTAssertFalse(p.draws(.finger), "palm rejection: once a Pencil touched the screen, fingers do not ink")
        XCTAssertTrue(p.draws(.pencil))
        XCTAssertTrue(p.draws(.pointer), "trackpad / mouse draw like the Mac's mouse")
        XCTAssertEqual(p.panTouchesRequired, 1, "one finger scrolls")
    }

    func testPalmAndFingerContactsAreIgnoredWhileThePencilWrites() {
        var g = PalmGuard()
        XCTAssertTrue(g.acceptsFinger(at: 10, majorRadius: 8), "no Pencil: a finger tap counts")
        XCTAssertFalse(g.acceptsFinger(at: 10, majorRadius: 45), "a palm-sized contact never counts")
        XCTAssertTrue(g.acceptsFinger(at: 10, majorRadius: 32.67), "a fingertip pressed flat (the simulator's touches) counts")
        g.pencilBegan()
        XCTAssertTrue(g.pencilBusy(at: 11))
        XCTAssertFalse(g.acceptsFinger(at: 11, majorRadius: 8), "while the Pencil draws: no tap-select, menu or undo")
        g.pencilEnded(at: 12)
        XCTAssertFalse(g.acceptsFinger(at: 12.2, majorRadius: 8), "just after the Pencil lifted")
        XCTAssertTrue(g.acceptsFinger(at: 12.35, majorRadius: 8), "300 ms later fingers work again")
        XCTAssertFalse(g.pencilBusy(at: 12.35))
    }

    /// Finding (round 4): with «Dibujar con el dedo» on, a resting palm or finger reached the drawing recognizer,
    /// which cancelled the Pencil stroke being written (nothing was stored). Now the recognizer refuses finger
    /// contacts while it follows the Pencil (and palm-sized ones), and a contact that still arrives is ignored.
    func testAFingerOrPalmNeverCancelsThePencilStroke() {
        // Routing (`gestureRecognizer(_:shouldReceive:)`): what the drawing input accepts from a finger.
        var g = PalmGuard()
        XCTAssertTrue(PadCanvasView.inkAcceptsFinger(palm: g, pencilTracked: false, time: 10, majorRadius: 20),
                      "no Pencil: a finger may draw («Dibujar con el dedo») or grab the selection")
        XCTAssertFalse(PadCanvasView.inkAcceptsFinger(palm: g, pencilTracked: false, time: 10, majorRadius: 45),
                       "a palm never draws, even with «Dibujar con el dedo»")
        g.pencilBegan()
        XCTAssertFalse(PadCanvasView.inkAcceptsFinger(palm: g, pencilTracked: true, time: 11, majorRadius: 20),
                       "while the Pencil writes, a finger goes nowhere near the stroke")
        g.pencilEnded(at: 12)
        XCTAssertFalse(PadCanvasView.inkAcceptsFinger(palm: g, pencilTracked: false, time: 12.1, majorRadius: 20))
        XCTAssertTrue(PadCanvasView.inkAcceptsFinger(palm: g, pencilTracked: false, time: 12.4, majorRadius: 20))

        // The recognizer itself: a finger or palm landing during a Pencil gesture leaves it running.
        let pencil = FakeTouch(type: .pencil), finger = FakeTouch(type: .direct), palm = FakeTouch(type: .direct)
        XCTAssertEqual(InkGestureRecognizer.arrival(tracked: nil, touches: [pencil]), .track(pencil))
        XCTAssertEqual(InkGestureRecognizer.arrival(tracked: pencil, touches: [finger]), .ignore, "the Pencil stroke is not cancelled")
        XCTAssertEqual(InkGestureRecognizer.arrival(tracked: pencil, touches: [finger, palm]), .ignore)
        // A finger gesture still gives way to a second finger (two fingers pan and zoom).
        XCTAssertEqual(InkGestureRecognizer.arrival(tracked: finger, touches: [palm]), .cancel)
        XCTAssertEqual(InkGestureRecognizer.arrival(tracked: nil, touches: [finger, palm]), .fail)
        // The palm and the Pencil landing together: the Pencil is followed.
        XCTAssertEqual(InkGestureRecognizer.arrival(tracked: nil, touches: [palm, pencil]), .track(pencil))
        // The recognizer follows these decisions (outside event delivery UIKit keeps its state at .possible).
        let r = InkGestureRecognizer()
        r.touchesBegan([pencil], with: UIEvent())
        XCTAssertTrue(r.tracked === pencil)
        r.touchesBegan([finger], with: UIEvent())
        XCTAssertTrue(r.tracked === pencil, "still following the Pencil")
    }

    func testFingerDrawingSettingOverridesTheAutomaticMode() {
        var p = TouchPolicy(pencilSeen: true, fingerDrawing: true)
        XCTAssertTrue(p.draws(.finger))
        XCTAssertEqual(p.panTouchesRequired, 2)
        p.fingerDrawing = false
        p.pencilSeen = false
        XCTAssertFalse(p.draws(.finger), "«Dibujar con el dedo» off: never, even without a Pencil")
        XCTAssertTrue(p.draws(.pencil))
    }

    func testSystemPencilOnlySettingIsHonored() {
        let p = TouchPolicy(pencilSeen: false, fingerDrawing: nil, systemPrefersPencilOnly: true)
        XCTAssertFalse(p.draws(.finger))
        XCTAssertTrue(TouchPolicy(pencilSeen: false, fingerDrawing: true, systemPrefersPencilOnly: true).draws(.finger))
    }

    func testSettingsFromUITestEnvironmentAreNotPersisted() throws {
        let suite = "libreta.pad.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let s = PadSettings(defaults: defaults, environment: ["LIBRETA_UI_TESTING": "1", "LIBRETA_UI_TEST_PENCIL_SEEN": "1",
                                                              "LIBRETA_UI_TEST_FINGER_DRAWING": "0"])
        XCTAssertFalse(s.fingersDraw)
        XCTAssertEqual(s.hint, "Solo el Pencil dibuja · doble toque: goma")
        s.setFingerDrawing(true)
        XCTAssertTrue(s.fingersDraw)
        XCTAssertEqual(s.hint, "El dedo también dibuja · dos dedos: mover y zoom · doble toque: goma")
        XCTAssertNil(defaults.object(forKey: PadSettings.fingerDrawingKey), "UI tests never write the user's defaults")
        let fresh = PadSettings(defaults: defaults, environment: ["LIBRETA_UI_TESTING": "1", "LIBRETA_UI_TEST_FINGER_DRAWING": "1"])
        XCTAssertTrue(fresh.fingersDraw)
        XCTAssertEqual(fresh.hint, "El dedo también dibuja · dos dedos: mover y zoom", "no Pencil seen: no double-tap hint")
    }

    func testSettingsArePersisted() throws {
        let suite = "libreta.pad.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let s = PadSettings(defaults: defaults, environment: [:])
        s.notePencil()
        s.setFingerDrawing(false)
        let again = PadSettings(defaults: defaults, environment: [:])
        XCTAssertTrue(again.policy.pencilSeen)
        XCTAssertEqual(again.policy.fingerDrawing, false)
        XCTAssertFalse(again.fingersDraw)
    }

    // MARK: Pencil double tap / squeeze

    func testPreferredActionsMapToEditorActions() {
        XCTAssertEqual(PencilAction.from(.switchEraser), .toggleEraser)
        XCTAssertEqual(PencilAction.from(.switchPrevious), .previousTool)
        XCTAssertEqual(PencilAction.from(.showColorPalette), .showColors)
        XCTAssertEqual(PencilAction.from(.showInkAttributes), .showInkAttributes)
        XCTAssertEqual(PencilAction.from(.ignore), .none)
        if #available(iOS 17.5, *) {
            XCTAssertEqual(PencilAction.from(.showContextualPalette), .showToolPalette)
            XCTAssertEqual(PencilAction.from(.runSystemShortcut), .none)
        }
        XCTAssertEqual(PencilAction.toggleEraser.hint, "doble toque: goma")
        XCTAssertNil(PencilAction.none.hint)
    }

    func testDoubleTapTogglesTheEraserAndPreviousTool() {
        let tools = ToolState(defaults: nil)
        tools.tool = .fountain
        XCTAssertTrue(PencilAction.toggleEraser.apply(to: tools))
        XCTAssertEqual(tools.tool, .eraser)
        XCTAssertTrue(PencilAction.toggleEraser.apply(to: tools))
        XCTAssertEqual(tools.tool, .fountain, "back to the tool before the eraser")
        tools.tool = .highlighter
        XCTAssertTrue(PencilAction.previousTool.apply(to: tools))
        XCTAssertEqual(tools.tool, .fountain)
        XCTAssertFalse(PencilAction.showColors.apply(to: tools), "palettes are shown by the editor")
        XCTAssertEqual(tools.tool, .fountain)
    }

    func testMultiFingerTaps() {
        XCTAssertEqual(MultiFingerTap.undo.rawValue, 2)
        XCTAssertEqual(MultiFingerTap.redo.rawValue, 3)
    }

    // MARK: Hardware keyboard

    func testHardwareKeyboardShortcuts() {
        func key(_ input: String, _ flags: UIKeyModifierFlags = []) -> CanvasKey? { PadCanvasView.key(input: input, modifiers: flags) }
        XCTAssertEqual(key("z", .command), .undo)
        XCTAssertEqual(key("z", [.command, .shift]), .redo)
        XCTAssertEqual(key("c", .command), .copy)
        XCTAssertEqual(key("x", .command), .cut)
        XCTAssertEqual(key("v", .command), .paste)
        XCTAssertEqual(key("d", .command), .duplicate)
        XCTAssertEqual(key("a", .command), .selectAll)
        XCTAssertEqual(key("\u{8}"), .delete)
        XCTAssertEqual(key(UIKeyCommand.inputEscape), .escape)
        XCTAssertEqual(key(UIKeyCommand.inputLeftArrow), .nudge(dx: -1, dy: 0))
        XCTAssertEqual(key(UIKeyCommand.inputDownArrow, .shift), .nudge(dx: 0, dy: 10))
        XCTAssertEqual(key(UIKeyCommand.inputDownArrow, .command), .nextPage)
        XCTAssertEqual(key(UIKeyCommand.inputUpArrow, .command), .previousPage)
        XCTAssertEqual(key("+", .command), .zoomIn)
        XCTAssertEqual(key("=", .command), .zoomIn)
        XCTAssertEqual(key("-", .command), .zoomOut)
        XCTAssertEqual(key("0", .command), .actualSize)
        XCTAssertEqual(key("f", .command), .search)
        XCTAssertEqual(key("n", [.command, .alternate]), .addPage)
        XCTAssertEqual(key("t", [.command, .alternate]), .toggleThumbnails)
        for tool in EditorTool.allCases {
            guard let s = tool.shortcut else { continue }
            XCTAssertEqual(key(String(s)), .tool(tool), "\(s) selects \(tool)")
        }
        XCTAssertNil(key("q", .command), "system shortcuts are left alone")
        XCTAssertNil(key("j"))
    }

    /// Round 3: the iPad showed the Mac's wording («Hacé clic», «el lápiz o el mouse»).
    func testHintsAreWordedForTouchAndThePencil() {
        for hint in [ToolHints.text, ToolHints.handwriting] {
            XCTAssertFalse(hint.localizedCaseInsensitiveContains("clic"), hint)
            XCTAssertFalse(hint.localizedCaseInsensitiveContains("mouse"), hint)
        }
        XCTAssertTrue(ToolHints.text.hasPrefix("Tocá la página"))
        XCTAssertTrue(ToolHints.handwriting.contains("Apple Pencil"))
    }
}

/// A touch of a given type (UIKit's are made by the system only).
private final class FakeTouch: UITouch {
    private let kind: UITouch.TouchType
    init(type: UITouch.TouchType) { kind = type; super.init() }
    override var type: UITouch.TouchType { kind }
}
