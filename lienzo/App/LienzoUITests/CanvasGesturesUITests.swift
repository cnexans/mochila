import LienzoCore
import XCTest

/// Mouse gestures on cards and the background with the canvas zoomed in (not at 100 %): move, connect from
/// the connect dot that hover shows, resize, marquee selection, delete and undo. On macOS the cards are
/// hosted in world coordinates (`WorldHostView`, CA6), so every gesture location goes through the
/// `canvasPoint` conversion; at a zoom other than 100 % a wrong conversion moves or resizes by the wrong
/// amount.
final class CanvasGesturesUITests: LienzoUITestCase {
    func test_cardGesturesAndMarqueeWorkOnAZoomedCanvas() throws {
        let board = try library.makeBoard("Gestos")
        let a = try library.makeNote(board.id, "Origen", at: (0, 0))
        let b = try library.makeNote(board.id, "Destino", at: (360, 0))
        launchApp()
        XCTAssertTrue(waitForCards([a.id, b.id]))
        waitForCurrentBoard(board.id)

        // The board opens centered at 100 %. Zoom in once around the canvas center (⌘=), then read the zoom
        // from the card's on-screen width.
        let widthAt100 = card(a.id).frame.width
        canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).hover()
        app.typeKey("=", modifierFlags: .command)
        // The accessibility frames follow once the zoom settles (the content is drawn again at the zoom).
        XCTAssertTrue(waitUntil(timeout: 5) { self.card(a.id).frame.width > widthAt100 * 1.1 },
                      "the card's frame did not grow with the zoom (\(card(a.id).frame.width) vs \(widthAt100))")
        let scale = card(a.id).frame.width / CGFloat(a.w)
        XCTAssertGreaterThan(scale, 1.05, "the canvas did not zoom in (\(scale))")

        // Move: drag the card by (60, 150) points on screen (below the other card) → (60, 150) / zoom in the world.
        let start = card(a.id).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 60, dy: 150)))
        let moved = library.wait(timeout: 5) { () -> Item? in
            guard let item = self.library.item(a.id), item.x != a.x || item.y != a.y else { return nil }
            return item
        }
        let afterMove = try XCTUnwrap(moved, "the card did not move")
        XCTAssertEqual(afterMove.x - a.x, 60 / scale, accuracy: 12, "moved \(afterMove.x - a.x) at zoom \(scale)")
        XCTAssertEqual(afterMove.y - a.y, 150 / scale, accuracy: 12, "moved \(afterMove.y - a.y) at zoom \(scale)")

        // Connect: hovering the card shows its connect dot; drag it onto the other card.
        card(a.id).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).hover()
        let dot = element(AccessibilityID.cardConnectHandle(a.id))
        XCTAssertTrue(dot.waitForExistence(timeout: uiTimeout), "hover did not show the connect dot")
        dot.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: card(b.id).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
        XCTAssertNotNil(library.wait(timeout: 5) { () -> Connection? in
            (try? self.library.store.connections(in: board.id))?.first { $0.fromId == a.id && $0.toId == b.id }
        }, "dragging the connect dot onto the other card did not connect them")

        // Resize: select the card, drag its handle 80 points to the right → 80 / zoom wider.
        card(a.id).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).click()
        let handle = element(AccessibilityID.cardResizeHandle(a.id))
        XCTAssertTrue(handle.waitForExistence(timeout: uiTimeout), "the selected card shows no resize handle")
        let grip = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        grip.press(forDuration: 0.1, thenDragTo: grip.withOffset(CGVector(dx: 80, dy: 0)))
        let resized = library.wait(timeout: 5) { () -> Item? in
            guard let item = self.library.item(a.id), item.w != a.w else { return nil }
            return item
        }
        let afterResize = try XCTUnwrap(resized, "the card was not resized")
        XCTAssertEqual(afterResize.w - a.w, 80 / scale, accuracy: 12, "resized by \(afterResize.w - a.w) at zoom \(scale)")

        // Marquee from empty space around both cards selects them; Delete removes both, ⌘Z brings them back.
        let frameA = card(a.id).frame, frameB = card(b.id).frame
        let union = frameA.union(frameB)
        let origin = canvas.frame.origin
        let from = canvas.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: union.minX - 40 - origin.x, dy: union.minY - 40 - origin.y))
        let to = canvas.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: union.maxX + 40 - origin.x, dy: union.maxY + 40 - origin.y))
        from.press(forDuration: 0.1, thenDragTo: to)
        app.typeKey(XCUIKeyboardKey.delete.rawValue, modifierFlags: [])
        XCTAssertTrue(waitForCardsToDisappear([a.id, b.id]), "the marquee did not select both cards")
        XCTAssertTrue(waitUntil(timeout: 5) { self.library.items(on: board.id).isEmpty })
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(waitForCards([a.id, b.id]), "⌘Z did not restore the cards")
    }
}
