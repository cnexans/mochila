import LienzoCore
import XCTest

/// CA13 (docs/SPEC-MOBILE.md) with a hardware keyboard: one short test per behavior, each on its own
/// board and app launch, so a lost key or a stuck app costs one test, not the whole keyboard flow.
///
/// The app runs as with a hardware keyboard attached (`launchWithHardwareKeyboard()`: the on-screen
/// keyboard never comes up; on the simulator, mixing it with XCUITest's synthesized key presses is what
/// kept the app from idling, see docs/MOBILE_NOTES.md "XCUITest notes"). Every key whose effect can be
/// observed is resent until the effect shows (`typeShortcut`), and every wait is short: a test takes
/// about 15 s and fails after `keyboardExecutionAllowance` (1 min) instead of waiting 60 s per action.
/// XCUITest on the iOS 26 simulator does not deliver ↩, ⎋ or ⌫ as hardware keys: editors are opened and
/// closed with taps here, and those keys are covered by LienzoPadTests/PadKeyboardTests.
final class HardwareKeyboardUITests: PadUITestCase {
    /// Wait for the effect of one key press before sending it again.
    let keyTimeout: TimeInterval = 3

    override func setUpWithError() throws {
        try super.setUpWithError()
        executionTimeAllowance = Self.keyboardExecutionAllowance
    }

    /// Opens `board` with its cards on screen and the synthesized hardware keyboard attached.
    private func launchOnBoard(_ board: Board, showing cards: [Item]) {
        launchWithHardwareKeyboard()
        waitForCurrentBoard(board.id)
        for item in cards {
            XCTAssertTrue(card(item.id).waitForExistence(timeout: uiTimeout), "card \(item.id) is not on screen")
        }
        attachHardwareKeyboard()
    }

    /// ⌘N creates exactly one note and opens its editor.
    func test_CA13_keyboard_commandNCreatesNote() throws {
        let board = try makeBoard("Teclado ⌘N")
        let other = try seed { try $0.addNote(to: board.id, text: "Ya estaba", placement: .at(x: 40, y: 40)) }
        launchOnBoard(board, showing: [other])

        // ⌘N writes the note at once, so it is resent only while the store has no new note.
        let countBefore = items(board.id).count
        XCTAssertTrue(typeShortcut("n", .command, attempts: 3, timeout: keyTimeout) {
            self.noteEditor.exists || self.items(board.id).count > countBefore
        }, "⌘N did not create a note")
        XCTAssertTrue(noteEditor.waitForExistence(timeout: 5), "⌘N did not open the new note's editor")
        XCTAssertEqual(items(board.id).count, countBefore + 1, "⌘N must create exactly one note")
    }

    /// Typing on the hardware keyboard edits a note; the text is saved when the editor closes.
    func test_CA13_keyboard_typingEditsNote() throws {
        let board = try makeBoard("Teclado texto")
        let note = try seed { try $0.addNote(to: board.id, text: "Nota", placement: .at(x: 40, y: 40)) }
        launchOnBoard(board, showing: [note])

        card(note.id).doubleTap()
        XCTAssertTrue(noteEditor.waitForExistence(timeout: 5), "double tap did not start editing")
        // Capitals are typed with ⇧: without the on-screen keyboard iPadOS does not capitalize.
        typeOnHardwareKeyboard(" y Tecla")
        tapEmptyCanvas()
        XCTAssertTrue(noteEditor.waitForNonExistence(timeout: 5), "tapping the canvas did not close the editor")
        XCTAssertTrue(waitUntil(timeout: 5) { (try? self.store.item(note.id))?.content.text == "Nota y Tecla" },
                      "text now: \(String(describing: try? store.item(note.id)?.content.text))")
    }

    /// ⇧→ nudges the selected card 10 pt per press, each press saved as one change; ⌘Z undoes the last.
    func test_CA13_keyboard_arrowsMoveSelectionAndUndo() throws {
        let board = try makeBoard("Teclado flechas")
        let note = try seed { try $0.addNote(to: board.id, text: "Móvil", placement: .at(x: 40, y: 40)) }
        launchOnBoard(board, showing: [note])
        card(note.id).tap()
        XCTAssertTrue(waitUntil(timeout: 5) { self.card(note.id).isSelected }, "tapping the card did not select it")

        // Each press is resent only while the card has not moved (the move is saved after
        // `AppModel.nudgeSaveDelay`, so waiting for it also keeps the presses separate changes).
        let x0 = try XCTUnwrap(store.item(note.id)).x
        func x() -> Double { (try? store.item(note.id))?.x ?? .nan }
        let right = XCUIKeyboardKey.rightArrow.rawValue
        XCTAssertTrue(typeShortcut(right, .shift, timeout: keyTimeout) { x() != x0 }, "⇧→ did not move the card")
        XCTAssertEqual(x(), x0 + 10, "one ⇧→ moves 10 pt")
        XCTAssertTrue(typeShortcut(right, .shift, timeout: keyTimeout) { x() != x0 + 10 }, "the second ⇧→ did not move the card")
        XCTAssertEqual(x(), x0 + 20, "two ⇧→ move 20 pt")

        XCTAssertTrue(typeShortcut("z", .command, timeout: keyTimeout) { x() != x0 + 20 }, "⌘Z did not undo the move")
        XCTAssertEqual(x(), x0 + 10, "⌘Z undoes only the last ⇧→")
    }

    /// ⌘A selects every card and ⇧⌘K connects the selection.
    func test_CA13_keyboard_selectAllAndConnect() throws {
        let board = try makeBoard("Teclado conectar")
        let from = try seed { try $0.addNote(to: board.id, text: "Origen", placement: .at(x: 40, y: 40)) }
        let to = try seed { try $0.addNote(to: board.id, text: "Destino", placement: .at(x: 360, y: 40)) }
        launchOnBoard(board, showing: [from, to])

        XCTAssertTrue(typeShortcut("a", .command, timeout: keyTimeout) {
            self.card(from.id).isSelected && self.card(to.id).isSelected
        }, "⌘A did not select every card")
        XCTAssertTrue(typeShortcut("k", [.command, .shift], attempts: 2, timeout: 5) { !self.connections(board.id).isEmpty },
                      "⇧⌘K did not connect the selection")
        let connections = connections(board.id)
        XCTAssertEqual(connections.count, 1, "⇧⌘K must create one connection")
        XCTAssertEqual(Set(connections.flatMap { [$0.fromId, $0.toId] }), [from.id, to.id])
    }

    /// ⌘= zooms in, ⌘− zooms out and ⌘0 goes back to 100 % (from above and from below), as on the Mac
    /// (as menu items only, these keys did nothing). XCUITest sends US key codes whatever the simulator's layout: with the
    /// Spanish layout ⌘= arrives as ⌘¿ and ⌘− as ⌘', which zoom by key position
    /// (`CanvasInputView.zoomDirection(for:)`); its ⌘+ (⇧ + the = key) is taken by iPadOS before the
    /// app sees it, so ⌘+ with the + character is covered by PadKeyboardTests.
    func test_CA13_keyboard_zoomKeys() throws {
        let board = try makeBoard("Teclado zoom")
        let note = try seed { try $0.addNote(to: board.id, text: "Centro", placement: .at(x: 40, y: 40)) }
        launchOnBoard(board, showing: [note])
        let zoom = element(AccessibilityID.zoomLabel)
        XCTAssertTrue(zoom.waitForExistence(timeout: 5))
        func percent() -> Int { Int(zoom.label.filter(\.isNumber)) ?? -1 }
        XCTAssertTrue(waitUntil(timeout: 2) { percent() == 100 }, "a new board opens at 100 % (\(zoom.label))")

        // One press = one zoom step (Viewport.zoomStep, 1.25): 100 → 125 → 100 → 125 → 156 → 100 (⌘0)
        // → 80 → 100 (⌘0). Each key is resent only while the zoom has not changed, so a resend never
        // doubles it. ⌘0 is pressed away from 100 %, from above (156 %: a zoom-out step would give 125 %)
        // and from below (80 %), so it must change the zoom, straight to 100 %.
        let keys: [(String, Int)] = [("=", 125), ("-", 100), ("=", 125), ("=", 156), ("0", 100), ("-", 80), ("0", 100)]
        for (key, expected) in keys {
            let before = percent()
            XCTAssertNotEqual(before, expected, "⌘\(key) must be pressed where it changes the zoom")
            XCTAssertTrue(typeShortcut(key, .command, timeout: keyTimeout) { percent() != before },
                          "⌘\(key) did not zoom (\(before) % → \(zoom.label))")
            XCTAssertTrue(waitUntil(timeout: 1) { percent() == expected }, "⌘\(key) from \(before) %: \(zoom.label)")
        }
    }
}
