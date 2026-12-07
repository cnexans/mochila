import LienzoCore
import UIKit
import XCTest

/// Hardware keyboard actions of the iPad app that XCUITest cannot synthesize on the simulator
/// (↩ and ⎋ never reach the app as hardware keys there): ⎋ / ⌘↩ menu commands (`PadCommands`)
/// and the canvas' ↩; and the zoom keys ⌘+ / ⌘= / ⌘− (`CanvasInputView.zoomKeyCommands`) with a
/// trackpad pointer as anchor, which XCUITest cannot place.
@MainActor
final class PadKeyboardTests: XCTestCase {
    private var h: PadHarness!

    override func setUpWithError() throws {
        try super.setUpWithError()
        h = try PadHarness()
    }

    override func tearDown() {
        h.tearDown()
        super.tearDown()
    }

    func testReturnEditsAndCommandReturnSaves() throws {
        let board = try h.makeBoard()
        let note = try h.addNote("Hola", on: board, at: .zero)
        h.app.canvas.select(note.id)
        h.app.returnKeyPressed()
        XCTAssertEqual(h.app.canvas.editing?.itemId, note.id, "↩ edits the selected card")
        h.app.updateEditingText("Hola mundo")
        h.app.finishEditingFromKeyboard()
        XCTAssertNil(h.app.canvas.editing)
        XCTAssertEqual(try h.store.item(note.id)?.content.text, "Hola mundo")
    }

    func testEscapeClosesSuggestionsThenEditorThenTouchModeThenSelection() throws {
        let board = try h.makeBoard()
        let note = try h.addNote("Ver ", on: board, at: .zero)
        h.app.canvas.select(note.id)
        h.app.returnKeyPressed()
        h.app.updateEditingText("Ver [[Tab")
        h.app.updateWikiAutocomplete(WikiQuery(query: "Tab", range: NSRange(location: 4, length: 5), caretRect: .zero))
        XCTAssertNotNil(h.app.canvas.wikiAutocomplete)

        h.app.escapeFromKeyboard()
        XCTAssertNil(h.app.canvas.wikiAutocomplete, "first ⎋ closes the [[ suggestions")
        XCTAssertNotNil(h.app.canvas.editing)
        h.app.escapeFromKeyboard()
        XCTAssertNil(h.app.canvas.editing, "second ⎋ ends editing (and saves)")
        XCTAssertEqual(try h.store.item(note.id)?.content.text, "Ver [[Tab")

        h.app.startMultiSelect(with: note.id)
        h.app.escapeFromKeyboard()
        XCTAssertEqual(h.app.pad.touchMode, .normal, "⎋ leaves the touch mode")
        XCTAssertFalse(h.app.canvas.selection.isEmpty)
        h.app.escapeFromKeyboard()
        XCTAssertTrue(h.app.canvas.selection.isEmpty, "⎋ clears the selection")
    }

    func testArrowNudgeIsOneUndoableChange() throws {
        let board = try h.makeBoard()
        let note = try h.addNote("Mover", on: board, at: CGPoint(x: 100, y: 100))
        h.app.canvas.select(note.id)
        h.app.nudgeSelection(dx: 10, dy: 0)
        h.app.nudgeSelection(dx: 10, dy: 0)
        XCTAssertTrue(h.waitUntil { (try? self.h.store.item(note.id))?.x == 120 }, "the nudge is saved after the keys stop")
        h.app.undo()
        XCTAssertEqual(try h.store.item(note.id)?.x, 100, "one ⌘Z undoes the whole nudge")
    }

    /// The canvas key view (`app.canvasKeyView`), as `CanvasInputLayer` installs it.
    private func makeCanvasKeyView() -> CanvasInputView {
        let view = CanvasInputView(frame: CGRect(origin: .zero, size: h.app.canvas.canvasSize))
        view.app = h.app
        h.app.canvasKeyView = view
        return view
    }

    private func keyCommand(_ view: UIResponder, _ input: String, _ flags: UIKeyModifierFlags,
                            file: StaticString = #filePath, line: UInt = #line) -> UIKeyCommand? {
        let command = view.keyCommands?.first { $0.input == input && $0.modifierFlags == flags }
        XCTAssertNotNil(command, "no key command for \(input) \(flags.rawValue)", file: file, line: line)
        XCTAssertEqual(command?.wantsPriorityOverSystemBehavior, true,
                       "iPadOS' Bigger / Smaller commands would take \(input) first", file: file, line: line)
        return command
    }

    /// ⌘+ / ⌘= (also with ⇧) zoom in and ⌘− zooms out, from the canvas key view and from the note
    /// editor. They are key commands with priority: as menu items only, iPadOS' own Bigger / Smaller
    /// text commands took them and nothing zoomed.
    func testZoomKeysZoomInAndOut() throws {
        _ = try h.makeBoard()
        let view = makeCanvasKeyView()
        let keys: [(String, UIKeyModifierFlags, Bool)] = [
            ("+", .command, true), ("=", .command, true), ("+", [.command, .shift], true),
            ("=", [.command, .shift], true), ("-", .command, false),
        ]
        for (input, flags, zoomsIn) in keys {
            let command = try XCTUnwrap(keyCommand(view, input, flags))
            let before = h.app.canvas.viewport.scale
            view.perform(command.action, with: command)
            let after = h.app.canvas.viewport.scale
            if zoomsIn {
                XCTAssertGreaterThan(after, before, "⌘\(input) (\(flags.rawValue)) did not zoom in")
            } else {
                XCTAssertLessThan(after, before, "⌘\(input) did not zoom out")
            }
        }

        // The system's Bigger / Smaller actions (⌘+ / ⌘− when they reach the responder chain) zoom too.
        XCTAssertTrue(view.canPerformAction(#selector(UIResponder.increaseSize(_:)), withSender: nil))
        var before = h.app.canvas.viewport.scale
        view.increaseSize(nil)
        XCTAssertGreaterThan(h.app.canvas.viewport.scale, before)
        before = h.app.canvas.viewport.scale
        view.decreaseSize(nil)
        XCTAssertLessThan(h.app.canvas.viewport.scale, before)

        // Key presses that no key command took (`pressesBegan`) zoom by character.
        XCTAssertEqual(CanvasInputView.zoomDirection(forKeyInput: "+"), 1)
        XCTAssertEqual(CanvasInputView.zoomDirection(forKeyInput: "="), 1)
        XCTAssertEqual(CanvasInputView.zoomDirection(forKeyInput: "-"), -1)
        XCTAssertNil(CanvasInputView.zoomDirection(forKeyInput: "0"))
        XCTAssertNil(CanvasInputView.zoomDirection(forKeyInput: nil))

        // The note editor has the same commands, so the keys zoom while typing (as on macOS).
        let editor = NoteUITextView()
        for (input, flags, _) in keys { _ = keyCommand(editor, input, flags) }
    }

    /// With a trackpad / mouse pointer over the canvas, keyboard zoom keeps the point under it in
    /// place (as on the Mac); without a pointer it zooms around the center of the view.
    func testKeyboardZoomHappensAroundThePointer() throws {
        _ = try h.makeBoard()
        let view = makeCanvasKeyView()
        let pointer = CGPoint(x: 200, y: 150)
        view.pointerMoved(to: pointer)
        XCTAssertEqual(h.app.canvasPointerLocation, pointer)
        let world = h.app.canvas.viewport.toWorld(pointer)
        let zoomIn = try XCTUnwrap(keyCommand(view, "=", .command))
        view.perform(zoomIn.action, with: zoomIn)
        let moved = h.app.canvas.viewport.toScreen(world)
        XCTAssertEqual(moved.x, pointer.x, accuracy: 0.5)
        XCTAssertEqual(moved.y, pointer.y, accuracy: 0.5)

        // The pointer left the canvas: zoom around the center.
        view.pointerMoved(to: CGPoint(x: -10, y: 150))
        XCTAssertNil(h.app.canvasPointerLocation)
        view.pointerMoved(to: nil)
        XCTAssertNil(h.app.canvasPointerLocation)
        let center = h.app.canvas.screenCenter
        let centerWorld = h.app.canvas.viewport.toWorld(center)
        h.app.zoomFromKeyboard(-1)
        let centerAfter = h.app.canvas.viewport.toScreen(centerWorld)
        XCTAssertEqual(centerAfter.x, center.x, accuracy: 0.5)
        XCTAssertEqual(centerAfter.y, center.y, accuracy: 0.5)
    }

    func testUndoAfterCreateEditAndNudgeUndoesTheNudge() throws {
        let board = try h.makeBoard()
        h.app.start()
        h.app.createNote()
        let id = try XCTUnwrap(h.app.canvas.editing?.itemId)
        h.app.updateEditingText("Escrita")
        h.app.commitEditing()
        h.app.startEditing(id)
        h.app.updateEditingText("Escrita y editada")
        h.app.commitEditing()
        h.app.canvas.select(id)
        let x0 = try XCTUnwrap(h.store.item(id)).x
        h.app.nudgeSelection(dx: 10, dy: 0)
        h.app.nudgeSelection(dx: 10, dy: 0)
        XCTAssertTrue(h.waitUntil { (try? self.h.store.item(id))?.x == x0 + 20 })
        h.app.undo()
        XCTAssertEqual(try h.store.item(id)?.x, x0, "status: \(String(describing: h.app.statusMessage))")
        XCTAssertEqual(try h.store.item(id)?.content.text, "Escrita y editada")
        _ = board
    }
}
