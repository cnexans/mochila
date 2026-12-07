import LienzoCore
import XCTest

/// CA16 in the app (docs/SPEC-MOBILE.md): a `.lienzo` exported by the Mac CLI, opened on the iPad
/// (as from Files / AirDrop), imports with its boards, cards, connections and image, shows the
/// agent's card in purple (the agent badge, and none on the person's cards), and the iPad's export
/// goes back through the share sheet. The
/// id-independent comparison of both directions is LienzoPadTests/CA16ArchiveTests; this test
/// checks what the person sees. `make e2e-ipad` passes the Mac archive with
/// `TEST_RUNNER_LIENZO_CA16_DIR`.
final class ArchiveExchangeUITests: PadUITestCase {
    func test_CA16_macArchiveOpensInTheAppWithImagesAndAgentAuthorship() throws {
        guard let dir = ProcessInfo.processInfo.environment["LIENZO_CA16_DIR"], !dir.isEmpty else {
            throw XCTSkip("LIENZO_CA16_DIR is not set: run `make e2e-ipad`")
        }
        let macFile = URL(fileURLWithPath: dir).appendingPathComponent("mac.lienzo")
        let archive = try LienzoArchive.decode(Data(contentsOf: macFile))
        let host = try makeBoard("Recibidos")
        launch()
        waitForCurrentBoard(host.id)

        // Opening the file (Files, AirDrop, "Abrir en Lienzo") imports a copy.
        XCUIDevice.shared.system.open(macFile)
        var rootId: String?
        XCTAssertTrue(waitUntil(timeout: 20) {
            rootId = (try? self.store.boardList())?.first { $0.depth == 0 && $0.board.title == "CA16 Mac" }?.board.id
            return rootId != nil
        }, "the archive was not imported")
        let root = try XCTUnwrap(rootId)
        // The archive carries a card written by Claude on the Mac: agent toast + purple highlight.
        let toast = element(AccessibilityID.agentToast)
        XCTAssertTrue(toast.waitForExistence(timeout: uiTimeout), "no agent toast for the imported agent card")
        XCTAssertTrue(toast.label.contains("Claude") || toast.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Claude")).count > 0)
        let imported = items(root)
        XCTAssertEqual(imported.count, archive.items.filter { $0.boardId == archive.root && !$0.deleted }.count)

        // A reference card to the imported board lands on the open board; it opens the import.
        var ref: Item?
        XCTAssertTrue(waitUntil { ref = self.items(host.id).first { $0.kind == .ref }; return ref != nil })
        let refCard = card(try XCTUnwrap(ref).id)
        XCTAssertTrue(refCard.waitForExistence(timeout: uiTimeout))
        refCard.doubleTap()
        waitForCurrentBoard(root)

        // The agent's card is highlighted in purple with the "Claude · importado (.lienzo)" badge
        // (outline and badge come from the same agent edit, which lasts AgentEdit.highlightDuration,
        // 10 s, so this is checked first); the person's cards of the same archive have no badge.
        let agentNote = try XCTUnwrap(imported.first { $0.content.text == "Resumen del agente" })
        XCTAssertTrue(card(agentNote.id).waitForExistence(timeout: uiTimeout))
        let badge = element(AccessibilityID.cardAgentBadge(agentNote.id))
        XCTAssertTrue(badge.waitForExistence(timeout: 5), "the imported agent card has no agent badge (purple highlight)")
        XCTAssertTrue(badge.label.contains("Claude"), "agent badge label: \(badge.label)")
        let note = try XCTUnwrap(imported.first { $0.content.text?.hasPrefix("# Plan") == true })
        XCTAssertTrue(card(note.id).exists)
        XCTAssertFalse(element(AccessibilityID.cardAgentBadge(note.id)).exists, "a card the person wrote has the agent badge")

        // Cards and the image (decoded and drawn).
        let image = try XCTUnwrap(imported.first { $0.kind == .image })
        XCTAssertTrue(element(AccessibilityID.cardImage(image.id)).waitForExistence(timeout: uiTimeout), "the image is not shown")
        XCTAssertEqual(connections(root).count, archive.connections.filter { !$0.deleted }.count)

        // Export from the iPad: the share sheet gets a .lienzo named after the board.
        tapToolbar(AccessibilityID.padToolbarMore)
        tapToolbar(AccessibilityID.padToolbarExport)
        let lienzoFormat = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "lienzo")).firstMatch
        XCTAssertTrue(lienzoFormat.waitForExistence(timeout: uiTimeout))
        lienzoFormat.tap()
        let withChildren = element(AccessibilityID.padExportWithChildren)
        XCTAssertTrue(withChildren.waitForExistence(timeout: uiTimeout), "the export does not ask about sub-boards")
        withChildren.tap()
        let shareSheet = app.otherElements["ActivityListView"].exists ? app.otherElements["ActivityListView"] : element(AccessibilityID.padShareSheet)
        XCTAssertTrue(shareSheet.waitForExistence(timeout: uiTimeout), "the share sheet did not open")
    }
}
