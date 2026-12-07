import LienzoCore
import XCTest

/// CA13 (docs/SPEC-MOBILE.md): on iPad, create, move, connect and edit cards with touch; `[[` links
/// with autocomplete and navigation through links and ref cards. The hardware keyboard half of CA13 is
/// `HardwareKeyboardUITests` (one short test per shortcut), the Apple Pencil half is
/// LienzoPadTests/PadPencilTests.
final class CanvasTouchKeyboardUITests: PadUITestCase {
    func test_CA13_createMoveConnectAndEditWithTouch() throws {
        let board = try makeBoard("Taller")
        let existing = try seed { try $0.addNote(to: board.id, text: "Origen", placement: .at(x: 40, y: 40)) }
        // Gestures are touch; text is typed on the (synthesized) hardware keyboard, in a run launched as
        // with one attached. The on-screen keyboard is never used: in the simulator its smart spacing
        // rewrote typed text, and switching between it and synthesized keys made runs flaky.
        launchWithHardwareKeyboard()
        waitForCurrentBoard(board.id)
        XCTAssertTrue(card(existing.id).waitForExistence(timeout: uiTimeout))
        attachHardwareKeyboard()

        // Create: double tap on empty space → new note in edit mode, type, tap outside to finish.
        canvasPoint(0.6, 0.6).doubleTap()
        XCTAssertTrue(noteEditor.waitForExistence(timeout: uiTimeout), "double tap did not open a new note")
        typeOnHardwareKeyboard("Destino creado con el dedo")
        tapEmptyCanvas()
        XCTAssertTrue(noteEditor.waitForNonExistence(timeout: uiTimeout))
        var created: Item?
        XCTAssertTrue(waitUntil { created = self.items(board.id).first { $0.content.text == "Destino creado con el dedo" }; return created != nil })
        let newCard = try XCTUnwrap(created)
        XCTAssertTrue(card(newCard.id).waitForExistence(timeout: uiTimeout))

        // Move: drag the card with one finger.
        let before = try XCTUnwrap(store.item(existing.id))
        let start = card(existing.id).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: 160, dy: 120)))
        XCTAssertTrue(waitUntil {
            guard let after = try? self.store.item(existing.id) else { return false }
            return after.x > before.x + 60 && after.y > before.y + 40
        }, "the card did not move")

        // Connect: "Conectar", tap the source, tap the target.
        tapToolbar(AccessibilityID.toolbarConnect)
        XCTAssertTrue(element(AccessibilityID.padTouchModeBanner).waitForExistence(timeout: uiTimeout))
        card(existing.id).tap()
        card(newCard.id).tap()
        XCTAssertTrue(waitUntil { self.connections(board.id).contains { $0.fromId == existing.id && $0.toId == newCard.id } },
                      "the connection was not created")
        XCTAssertTrue(element(AccessibilityID.padTouchModeBanner).waitForNonExistence(timeout: uiTimeout))

        // Edit: double tap the card, change the text inline.
        card(existing.id).doubleTap()
        XCTAssertTrue(noteEditor.waitForExistence(timeout: uiTimeout), "double tap did not start editing")
        typeOnHardwareKeyboard(" editado")
        tapEmptyCanvas()
        XCTAssertTrue(waitUntil { (try? self.store.item(existing.id))?.content.text == "Origen editado" },
                      "text now: \(String(describing: try? store.item(existing.id)?.content.text))")

        // Long press: the card's context menu; "Eliminar" deletes it (with its connection).
        card(newCard.id).press(forDuration: 1.2)
        let delete = app.buttons["Eliminar"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: uiTimeout), "long press did not open the context menu")
        delete.tap()
        XCTAssertTrue(card(newCard.id).waitForNonExistence(timeout: uiTimeout))
        XCTAssertTrue(waitUntil { self.connections(board.id).isEmpty })

        // Pinch to zoom changes the zoom level.
        let zoom = element(AccessibilityID.zoomLabel)
        XCTAssertTrue(zoom.waitForExistence(timeout: uiTimeout))
        let zoomBefore = zoom.label
        canvas.pinch(withScale: 1.8, velocity: 1.5)
        XCTAssertTrue(waitUntil { zoom.label != zoomBefore }, "pinch did not zoom (\(zoomBefore))")
    }

    func test_CA13_wikiLinkAutocompleteAndReferenceNavigation() throws {
        let board = try makeBoard("Proyecto")
        let detail = try makeBoard("Detalle técnico", parent: board.id)
        // The sub-board's card sits at the origin; the note and the reference card go below it.
        // The note already ends in "ver [[": `[` cannot be typed reliably (see `typeInNoteEditor`), and
        // the typed part ("Deta", letters only) is what drives the autocomplete.
        let note = try seed { try $0.addNote(to: board.id, text: "Notas ver [[", placement: .at(x: 40, y: 300)) }
        let ref = try seed { try $0.addRef(to: board.id, targetBoardId: detail.id, placement: .at(x: 420, y: 300)) }
        // Touch only, text through `typeText` (`typeInNoteEditor`), no synthesized key presses.
        launch()
        waitForCurrentBoard(board.id)

        // `[[` in a note: autocomplete lists boards; picking one inserts [[Title]].
        card(note.id).doubleTap()
        XCTAssertTrue(noteEditor.waitForExistence(timeout: uiTimeout))
        typeInNoteEditor("Deta")
        let suggestion = element(AccessibilityID.wikiAutocompleteBoard(detail.id))
        XCTAssertTrue(suggestion.waitForExistence(timeout: uiTimeout), "the [[ autocomplete did not list the board")
        suggestion.tap()
        tapEmptyCanvas()
        // Exactly the note with the chosen board in place of "[[Deta": a lost or moved space or a stray
        // character is a corrupted note (the editor has smart insert / delete off: nothing may move spaces).
        XCTAssertTrue(waitUntil {
            (try? self.store.item(note.id))?.content.text == "Notas ver [[Detalle técnico]]"
        }, "text now: \(String(describing: try? store.item(note.id)?.content.text))")

        // Tapping the link in the note opens the board.
        let link = card(note.id).links["Detalle técnico"]
        XCTAssertTrue(link.waitForExistence(timeout: uiTimeout), "the wiki link is not rendered as a link")
        link.tap()
        waitForCurrentBoard(detail.id)

        // Back, then the reference card opens the same board.
        tapToolbar(AccessibilityID.breadcrumbBack)
        waitForCurrentBoard(board.id)
        XCTAssertTrue(card(ref.id).waitForExistence(timeout: uiTimeout))
        card(ref.id).doubleTap()
        waitForCurrentBoard(detail.id)
        tapToolbar(AccessibilityID.breadcrumbParent)
        waitForCurrentBoard(board.id)
    }
}
