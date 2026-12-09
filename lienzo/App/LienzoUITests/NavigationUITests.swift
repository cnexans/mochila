import LienzoCore
import XCTest

/// Links and navigation between boards.
///
/// - CA8: `[[Roadmap` in a note suggests the board; choosing it links and opens it.
/// - CA9: a ref card to a card in another board opens that board centered on it and highlights it.
/// - CA10 (app side): what the app shows matches the core queries behind `tree`, `ls`, `neighbors`,
///   `backlinks` and `path` (and, when the CLI can run from the test runner, the CLI's own output).
final class NavigationUITests: LienzoUITestCase {
    // MARK: CA8

    func test_CA8_wikiLinkAutocompleteSuggestsBoardAndChoosingItLinksAndOpensIt() throws {
        let home = try library.makeBoard("Inicio")
        let existing = try library.makeNote(home.id, "Plan de trabajo", at: (0, 0))
        let roadmap = try library.makeBoard("Roadmap")
        let milestone = try library.makeNote(roadmap.id, "Hitos Q1", at: (0, 0))
        let unrelated = try library.makeBoard("Retro")
        launchApp()
        waitForCurrentBoard(home.id)
        XCTAssertTrue(card(existing.id).waitForExistence(timeout: uiTimeout))
        let before = Set(library.items(on: home.id).map(\.id))

        // Double-click on the background: new note, in edit mode.
        emptyCanvasPoint().doubleClick()
        let editor = app.textViews[AccessibilityID.noteEditor]
        XCTAssertTrue(editor.waitForExistence(timeout: uiTimeout), "the note editor did not open")
        editor.typeText("Ver [[Roadm")

        let popover = element(AccessibilityID.wikiAutocomplete)
        XCTAssertTrue(popover.waitForExistence(timeout: 5), "typing `[[` did not show suggestions")
        let suggestion = element(AccessibilityID.wikiAutocompleteBoard(roadmap.id))
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5), "Roadmap is not suggested")
        XCTAssertFalse(element(AccessibilityID.wikiAutocompleteBoard(unrelated.id)).exists, "«Retro» does not match «Roadm»")

        suggestion.click()
        XCTAssertTrue(waitForDisappearance(popover, timeout: 5))
        XCTAssertTrue(waitUntil(timeout: 3) { (editor.value as? String)?.contains("[[Roadmap]]") == true },
                      "the suggestion was not inserted: \(String(describing: editor.value))")
        app.typeKey(.escape, modifierFlags: []) // commit the note
        XCTAssertTrue(waitForDisappearance(editor, timeout: 5))

        // Linked: the note is stored with the wiki link and indexed as a backlink of Roadmap.
        let note = library.wait(timeout: 5) { () -> Item? in
            library.items(on: home.id).first { !before.contains($0.id) && ($0.content.text ?? "").contains("[[Roadmap]]") }
        }
        let linkedNote = try XCTUnwrap(note, "the note with [[Roadmap]] was not saved")
        XCTAssertEqual(linkedNote.content.text, "Ver [[Roadmap]]")
        XCTAssertTrue(try library.store.backlinks(to: .board(roadmap)).contains { $0.kind == .wiki && $0.sourceItemId == linkedNote.id },
                      "the wiki link is not indexed")

        // Opens: clicking the rendered link navigates to Roadmap.
        let noteCard = card(linkedNote.id)
        XCTAssertTrue(noteCard.waitForExistence(timeout: uiTimeout))
        let link = noteCard.links.firstMatch
        if link.waitForExistence(timeout: 3) {
            link.click()
        } else {
            // Some macOS versions expose the rendered note as plain static text without link
            // children; the "Este tablero" panel lists the same link ("Enlaza a") and opens it.
            XCTContext.runActivity(named: "No link element in the rendered note: opening it from «Enlaza a»") { _ in }
            element(AccessibilityID.toolbarBoardInfo).click()
            let linksTo = element(AccessibilityID.boardInfoLinksTo(roadmap.id))
            XCTAssertTrue(linksTo.waitForExistence(timeout: uiTimeout), "Roadmap is not listed in «Enlaza a»")
            linksTo.click()
        }
        waitForCurrentBoard(roadmap.id)
        XCTAssertTrue(card(milestone.id).waitForExistence(timeout: uiTimeout))
    }

    // MARK: CA9

    /// Flash duration for CA9 (`LIENZO_FLASH_DURATION`), seconds.
    private static let flashDuration: TimeInterval = 6

    func test_CA9_refCardToCardInOtherBoardOpensBoardCenteredOnCardAndHighlightsIt() throws {
        let home = try library.makeBoard("Inicio")
        let detail = try library.makeBoard("Investigación")
        // A large board: the target sits far from the others, so "centered on it" is meaningful.
        var target: Item!
        try library.seed { w in
            for row in 0..<5 {
                for column in 0..<6 where !(row == 4 && column == 5) {
                    _ = try w.addNote(to: detail.id, text: "Nota \(row * 6 + column + 1)",
                                      placement: .at(x: Double(column) * 520, y: Double(row) * 360))
                }
            }
            target = try w.addNote(to: detail.id, text: "Hallazgo clave", color: .green, placement: .at(x: 5 * 520 + 400, y: 4 * 360 + 300))
        }
        let intro = try library.makeNote(home.id, "Empieza por aquí", at: (0, 0))
        let ref = try library.seed { try $0.addRef(to: home.id, targetBoardId: detail.id, targetItemId: target.id, placement: .at(x: 280, y: 0)) }
        // The flash lasts 1.8 s, less than the board switch plus XCUITest's ~1 s polling: lengthen it for this
        // run (honored only with LIENZO_EXPOSE_TIMINGS) so the outline drawn on screen can be asserted.
        app.launchEnvironment["LIENZO_FLASH_DURATION"] = String(Self.flashDuration)
        launchApp()
        waitForCurrentBoard(home.id)
        XCTAssertTrue(card(intro.id).waitForExistence(timeout: uiTimeout))

        let refCard = card(ref.id)
        XCTAssertTrue(refCard.waitForExistence(timeout: uiTimeout))
        assertCardShowsKind(ref.id, .ref)
        refCard.doubleClick()

        waitForCurrentBoard(detail.id)
        let targetCard = card(target.id)
        XCTAssertTrue(targetCard.waitForExistence(timeout: uiTimeout), "the target card is not on screen")
        // Highlighted: the flash outline drawn around the target, then the selection that stays afterwards.
        let flash = element(AccessibilityID.cardFlash(target.id))
        XCTAssertTrue(flash.waitForExistence(timeout: Self.flashDuration - 2), "the target card did not flash")
        XCTAssertEqual(flash.label, "Tarjeta resaltada")
        XCTAssertTrue(targetCard.frame.insetBy(dx: -24, dy: -24).contains(flash.frame),
                      "the flash outline \(flash.frame) is not around the card \(targetCard.frame)")
        // Selection: the AX selected state, or the resize handle that only a single selected card shows.
        let resizeHandle = element(AccessibilityID.cardResizeHandle(target.id))
        XCTAssertTrue(waitUntil(timeout: 3) { targetCard.isSelected || resizeHandle.exists },
                      "the target card is not selected/highlighted")
        // The outline fades out; the selection stays.
        XCTAssertTrue(waitForDisappearance(flash, timeout: Self.flashDuration + 3), "the flash outline did not fade")
        XCTAssertTrue(targetCard.isSelected || resizeHandle.exists, "the selection must outlive the flash")

        // Centered on it.
        let canvasFrame = visibleCanvasFrame, cardFrame = targetCard.frame
        XCTAssertEqual(cardFrame.midX, canvasFrame.midX, accuracy: max(24, canvasFrame.width * 0.06), "not centered horizontally")
        XCTAssertEqual(cardFrame.midY, canvasFrame.midY, accuracy: max(24, canvasFrame.height * 0.06), "not centered vertically")
        XCTAssertGreaterThan(cardFrame.width, 100, "the target must be readable (zoom ≥ 60 %)")

        // Back returns to the board with the reference.
        app.typeKey("[", modifierFlags: .command)
        waitForCurrentBoard(home.id)
        XCTAssertTrue(card(ref.id).waitForExistence(timeout: uiTimeout))
    }

    // MARK: CA10

    func test_CA10_appShowsSameTreeLsNeighborsBacklinksAndPathAsCoreQueries() throws {
        let f = try buildGraphFixture()
        launchApp()
        waitForCurrentBoard(f.research)

        // ls: every card of the board is on the canvas with the same title.
        let summaries = try library.store.list(board: f.research)
        XCTAssertEqual(summaries.count, 7)
        for summary in summaries {
            let element = card(summary.id)
            XCTAssertTrue(element.waitForExistence(timeout: uiTimeout), "`ls` card \(summary.id) «\(summary.title)» not on canvas")
            assertCardShowsKind(summary.id, summary.kind)
            if [.note, .column, .board].contains(summary.kind) {
                XCTAssertEqual(element.label, summary.title, "title of \(summary.id)")
            }
        }
        try compareWithCLI(["ls", f.research]) { json in
            Set((json["items"]?.arrayValue ?? []).compactMap { $0["id"]?.stringValue }) == Set(summaries.map(\.id))
        }

        // neighbors: the connections of the hub card are drawn and their ends are on the canvas.
        let hits = try library.store.neighbors(of: .item(try XCTUnwrap(library.item(f.hub))), depth: 1, direction: .both)
        let connected = hits.filter { $0.via == .connection }
        XCTAssertEqual(Set(connected.map(\.node.id)), [f.spoke, f.risk])
        for hit in connected {
            XCTAssertTrue(card(hit.node.id).exists, "neighbor \(hit.node.id) is not on the canvas")
        }
        for connection in try library.store.connections(of: f.hub) {
            XCTAssertTrue(element(AccessibilityID.connection(connection.id)).waitForExistence(timeout: 5),
                          "connection \(connection.id) is not drawn")
        }
        try compareWithCLI(["neighbors", f.hub, "--depth", "1"]) { json in
            Set((json.arrayValue ?? []).compactMap { $0["node"]?["id"]?.stringValue }) == Set(hits.map(\.node.id))
        }

        // tree + backlinks: the "Este tablero" panel.
        element(AccessibilityID.toolbarBoardInfo).click()
        XCTAssertTrue(element(AccessibilityID.boardInfoPanel).waitForExistence(timeout: uiTimeout))
        let path = element(AccessibilityID.boardInfoPath)
        XCTAssertTrue(path.waitForExistence(timeout: uiTimeout))
        XCTAssertEqual(axText(path), try library.store.path(of: f.research))

        let node = try XCTUnwrap(try library.store.tree(from: f.research, depth: 1).first)
        XCTAssertEqual(Set(node.children.map(\.id)), [f.launch, f.roadmap])
        for child in node.children {
            XCTAssertTrue(element(AccessibilityID.boardInfoChild(child.id)).waitForExistence(timeout: 5), "tree child «\(child.title)» missing")
        }
        XCTAssertEqual(shownIdentifiers(prefix: "boardInfo.child."), Set(node.children.map { AccessibilityID.boardInfoChild($0.id) }))
        try compareWithCLI(["tree", f.research, "--depth", "1"]) { json in
            Set((json.arrayValue?.first?["children"]?.arrayValue ?? []).compactMap { $0["id"]?.stringValue }) == Set(node.children.map(\.id))
        }

        let backlinks = try library.store.backlinks(to: .board(try XCTUnwrap(library.board(f.research))))
        XCTAssertEqual(Set(backlinks.map(\.kind)), [.ref, .wiki])
        XCTAssertEqual(shownIdentifiers(prefix: "boardInfo.backlink.").count, backlinks.count, "«Enlazado desde» rows")
        let shownSources = (0..<backlinks.count).map { axText(element(AccessibilityID.boardInfoBacklink($0))) }
        for backlink in backlinks {
            XCTAssertTrue(shownSources.contains { $0.contains(backlink.sourceTitle) },
                          "backlink from «\(backlink.sourceTitle)» not shown: \(shownSources)")
        }
        try compareWithCLI(["backlinks", f.research]) { json in (json.arrayValue ?? []).count == backlinks.count }

        // path: walk the shortest path in the app, hop by hop.
        let steps = try library.store.shortestPath(from: .item(try XCTUnwrap(library.item(f.spoke))),
                                                   to: .item(try XCTUnwrap(library.item(f.milestone))))
        XCTAssertGreaterThanOrEqual(steps.count, 3)
        try compareWithCLI(["path", f.spoke, f.milestone]) { json in
            (json.arrayValue ?? []).compactMap { $0["node"]?["id"]?.stringValue } == steps.map(\.node.id)
        }
        element(AccessibilityID.toolbarBoardInfo).click() // close the inspector
        try walk(steps, startingOn: f.research)
    }

    // MARK: - CA10 helpers

    private struct GraphFixture {
        var research = "", launch = "", roadmap = "", archive = ""
        var hub = "", spoke = "", risk = "", column = "", columnCard = "", milestone = ""
    }

    /// /Investigación (hub → spoke, hub → risk, column with one card, child boards «Lanzamiento Q1»
    /// and «Roadmap»); /Investigación/Roadmap (Hito Q1); /Investigación/Lanzamiento Q1 (note with
    /// `[[Investigación]]`); /Zeta archivo (ref card → Investigación).
    private func buildGraphFixture() throws -> GraphFixture {
        var f = GraphFixture()
        try library.seed { w in
            let research = try w.createBoard(title: "Investigación").board
            f.research = research.id
            f.hub = try w.addNote(to: research.id, text: "Hipótesis", color: .yellow, placement: .at(x: 0, y: 0)).id
            f.spoke = try w.addNote(to: research.id, text: "Entrevistas", placement: .at(x: 320, y: 0)).id
            f.risk = try w.addNote(to: research.id, text: "Riesgo de adopción", color: .red, placement: .at(x: 320, y: 160)).id
            try w.connect(from: f.hub, to: f.spoke, label: "valida")
            try w.connect(from: f.hub, to: f.risk)
            f.column = try w.addColumn(to: research.id, title: "Pendiente", placement: .at(x: 640, y: 0)).id
            f.columnCard = try w.addNote(to: research.id, text: "Encuesta", columnId: f.column).id
            f.launch = try w.createBoard(title: "Lanzamiento Q1", parentId: research.id, placement: .at(x: 0, y: 300)).board.id
            f.roadmap = try w.createBoard(title: "Roadmap", parentId: research.id, placement: .at(x: 280, y: 300)).board.id
            f.milestone = try w.addNote(to: f.roadmap, text: "Hito Q1", placement: .at(x: 0, y: 0)).id
            _ = try w.addNote(to: f.launch, text: "Ver [[Investigación]]", placement: .at(x: 0, y: 0))
            f.archive = try w.createBoard(title: "Zeta archivo").board.id
            _ = try w.addRef(to: f.archive, targetBoardId: research.id, placement: .at(x: 0, y: 0))
        }
        return f
    }

    /// Identifiers on screen starting with `prefix`.
    private func shownIdentifiers(prefix: String) -> Set<String> {
        Set(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
            .allElementsBoundByIndex.map(\.identifier))
    }

    /// Runs a CLI navigation command (when the CLI backend is available) and checks its JSON output
    /// against the core result already compared with the app.
    private func compareWithCLI(_ arguments: [String], file: StaticString = #filePath, line: UInt = #line,
                                _ matches: (JSONValue) -> Bool) throws {
        guard let json = try agent.cliJSON(arguments) else {
            // Only with LIENZO_E2E_AGENT=core (AgentSimulator never falls back on its own).
            XCTAssertTrue(AgentSimulator.coreBackendForced, "CA10 compared nothing: the CLI did not run", file: file, line: line)
            XCTContext.runActivity(named: "CLI comparison skipped (LIENZO_E2E_AGENT=core): lienzo \(arguments.joined(separator: " "))") { _ in }
            return
        }
        XCTAssertTrue(matches(json), "`lienzo \(arguments.joined(separator: " "))` differs from the app: \(json)", file: file, line: line)
    }

    /// Follows `steps` in the app: cards must be on the canvas of their board; moving to another
    /// board goes through the board / ref card of the path (double-click), like a user would.
    private func walk(_ steps: [PathStep], startingOn board: String) throws {
        var current = board
        var previous: GraphNode?
        for step in steps {
            let node = step.node
            let destination = node.entity == .board ? node.id : node.boardId
            if destination != current {
                try enter(destination, from: current, via: previous)
                current = destination
            }
            if node.entity == .item {
                XCTAssertTrue(card(node.id).waitForExistence(timeout: uiTimeout), "path step «\(node.title)» is not on the canvas")
            }
            previous = node
        }
    }

    /// Opens `target` from `current` by double-clicking the card that leads there: the previous path
    /// node when it is a board/ref card, else the board card of `target` on the current board.
    private func enter(_ target: String, from current: String, via previous: GraphNode?) throws {
        var door: String?
        if let previous, previous.entity == .item, previous.kind == .board || previous.kind == .ref {
            door = previous.id
        } else {
            door = library.items(on: current).first {
                ($0.kind == .board || $0.kind == .ref) && $0.content.linkedBoardId == target
            }?.id
        }
        let id = try XCTUnwrap(door, "no card on \(current) leads to \(target)")
        let element = card(id)
        XCTAssertTrue(element.waitForExistence(timeout: uiTimeout))
        element.doubleClick()
        waitForCurrentBoard(target)
    }
}
