import LibretaCore
import XCTest

/// «Mano» (docs/SPEC.md "UI", added 2026-12-11: "no puedes navegar un PDF con el lápiz"): the first tool, a hand
/// that only scrolls and zooms. Tool state here (hostless test bundles cannot create NSViews); the canvas itself is
/// driven with the real mouse and keyboard by `EditorUITests.test_handTool…` (make e2e-ui).
@MainActor
final class HandToolTests: XCTestCase {
    // MARK: Tool state

    func testHandIsTheFirstToolWithItsLabelAndNoLetter() {
        XCTAssertEqual(EditorTool.allCases.first, .hand, "«Mano» comes first in the tool bar")
        XCTAssertEqual(EditorTool.hand.displayName, "Mano")
        XCTAssertEqual(EditorTool.hand.accessibilityLabel, "Mano: desplazar y ampliar")
        XCTAssertEqual(EditorTool.hand.icon, .hand)
        XCTAssertEqual(AppIcon.hand.systemSymbol, "hand.raised")
        XCTAssertNil(EditorTool.hand.shortcut, "H stays the highlighter")
        XCTAssertEqual(EditorTool.forShortcut("h"), .highlighter)
        XCTAssertNil(EditorTool.hand.inkTool)
        XCTAssertFalse(EditorTool.hand.drawsInk)
        XCTAssertTrue(EditorTool.hand.navigatesOnly)
        XCTAssertEqual(EditorTool.allCases.filter(\.navigatesOnly), [.hand])
        XCTAssertEqual(AccessibilityID.tool(EditorTool.hand.rawValue), "tool.hand")
        let t = ToolState(defaults: nil)
        t.tool = .hand
        XCTAssertNil(t.strokeStyle(paper: .organic), "«Mano» never inks")
    }

    func testHandIsPersistedAndIsAPreviousToolLikeTheOthers() throws {
        let suite = "libreta.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let t = ToolState(defaults: defaults)
        t.tool = .pencil
        t.tool = .hand
        XCTAssertEqual(ToolState(defaults: defaults).tool, .hand, "remembered like the other tools")
        t.switchToPrevious()
        XCTAssertEqual(t.tool, .pencil, "Pencil double tap / squeeze «herramienta anterior» leaves the hand")
        t.switchToPrevious()
        XCTAssertEqual(t.tool, .hand, "… and comes back to it")
    }

    func testSpaceHeldIsATemporaryHand() throws {
        let suite = "libreta.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let t = ToolState(defaults: defaults)
        t.tool = .eraser
        t.tool = .marker
        t.beginTemporaryHand()
        XCTAssertEqual(t.tool, .hand)
        XCTAssertEqual(t.heldTool, .marker)
        XCTAssertEqual(ToolState(defaults: defaults).tool, .marker, "a Space-held hand is not remembered")
        t.beginTemporaryHand()
        XCTAssertEqual(t.heldTool, .marker, "key repeats change nothing")
        t.endTemporaryHand()
        XCTAssertEqual(t.tool, .marker, "released: back to the tool it replaced")
        XCTAssertNil(t.heldTool)
        t.switchToPrevious()
        XCTAssertEqual(t.tool, .eraser, "the previous tool is untouched by the temporary hand")

        // A tool picked while Space is held stays when Space is released.
        t.tool = .fountain
        t.beginTemporaryHand()
        t.tool = .lasso
        t.endTemporaryHand()
        XCTAssertEqual(t.tool, .lasso)
        t.switchToPrevious()
        XCTAssertEqual(t.tool, .fountain, "the tool before the pick is the one Space replaced")

        // With «Mano» already the tool, Space does nothing.
        t.tool = .hand
        t.beginTemporaryHand()
        XCTAssertNil(t.heldTool)
        t.endTemporaryHand()
        XCTAssertEqual(t.tool, .hand)
    }
}
