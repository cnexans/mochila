import LienzoCore
import XCTest

/// "App + agent" suite: an agent (the `lienzo` CLI, or LienzoCore with an agent actor when the CLI cannot
/// run from the test runner; see `AgentSimulator`) writes to the library while the app is open.
///
/// - CA1: `lienzo add note` appears on the canvas in < 1 s, purple-highlighted.
/// - CA4: a 20-change agent batch is undone with one click (toast "Deshacer todo" and activity panel
///   "Deshacer lote").
final class AgentLiveReloadUITests: LienzoUITestCase {
    /// CA1 latency budget: from the acknowledged agent write to the card on screen.
    static let liveReloadBudget: TimeInterval = 1.0

    func test_CA1_agentAddNoteAppearsOnCanvasWithinOneSecondHighlightedInPurple() throws {
        let board = try library.makeBoard("Lanzamiento")
        let existing = try library.makeNote(board.id, "Objetivos del trimestre", at: (0, 0))
        launchApp()
        XCTAssertTrue(card(existing.id).waitForExistence(timeout: uiTimeout))

        // The FIRST agent write after launch is the one timed: it is the user's first impression, and
        // the change observer (distributed notification + fallback timer) is already running since
        // LibraryModel.start() at launch.
        let (noteId, batchId) = try agent.addNote(board: board.id, text: "Riesgo: proveedor sin confirmar",
                                                  intent: "añadir riesgo")
        try assertAppearsWithinBudget(noteId, batchId: batchId, label: "First agent note")
        XCTAssertTrue(agent.usesCLI || AgentSimulator.coreBackendForced, "CA1 must be driven by `lienzo add note`")

        // A second write, later in the session, must be just as fast.
        let (secondId, secondBatch) = try agent.addNote(board: board.id, text: "Seguimiento con el proveedor", intent: "seguimiento")
        try assertAppearsWithinBudget(secondId, batchId: secondBatch, label: "Second agent note")

        // Purple highlight: outline + "Claude · hace N s" badge (both driven by the same agent edit).
        let badge = element(AccessibilityID.cardAgentBadge(noteId))
        XCTAssertTrue(badge.waitForExistence(timeout: 2), "the agent badge (purple highlight) is missing")
        XCTAssertTrue(axText(badge).contains("Claude"), "badge text: \(axText(badge))")
        XCTAssertEqual(card(noteId).label, "Riesgo: proveedor sin confirmar")

        // AI-native chrome: "Claude conectado" pill and the batch toast.
        XCTAssertTrue(element(AccessibilityID.toolbarAgentIndicator).waitForExistence(timeout: 3))
        XCTAssertTrue(element(AccessibilityID.agentToast).waitForExistence(timeout: 3))

        // The highlight fades after AgentEdit.highlightDuration (10 s); the card stays.
        XCTAssertTrue(waitForDisappearance(badge, timeout: 15), "the purple highlight did not fade")
        XCTAssertTrue(card(noteId).exists)
        XCTAssertEqual(try library.store.batch(batchId)?.actor, AgentSimulator.actor)
    }

    /// CA1 timing of one agent write. Two measurements, both must be under the budget:
    /// - **app**: the app reports when the change appeared on the canvas (`AgentShownAtProbe`, enabled by
    ///   `LIENZO_EXPOSE_TIMINGS`), compared with the batch's `createdAt` (the commit; same machine clock).
    ///   This is the live-reload latency itself, free of XCUITest's polling cadence.
    /// - **observed**: `card.exists` polled every 20 ms on a monotonic clock from the moment the agent's
    ///   command returned. An upper bound that also includes the accessibility queries.
    /// `waitForExistence(timeout:)` is not used: XCUITest checks it about once a second (first check at
    /// +1.0 s, a last one after the timeout), so it cannot tell 50 ms from 1.1 s.
    private func assertAppearsWithinBudget(_ itemId: String, batchId: String, label: String,
                                           file: StaticString = #filePath, line: UInt = #line) throws {
        let started = ProcessInfo.processInfo.systemUptime
        let deadline = started + Self.liveReloadBudget + 2
        var observed: TimeInterval?
        while ProcessInfo.processInfo.systemUptime < deadline {
            if card(itemId).exists { observed = ProcessInfo.processInfo.systemUptime - started; break }
            Thread.sleep(forTimeInterval: 0.02)
        }
        let committed = try XCTUnwrap(try library.store.batch(batchId)?.createdAt, "batch \(batchId) not found", file: file, line: line)
        let probe = element(AccessibilityID.cardAgentShownAt(itemId))
        XCTAssertTrue(probe.waitForExistence(timeout: 3), "\(label): the app did not report when the card appeared", file: file, line: line)
        let shownAt = Double(axText(probe)).map { Date(timeIntervalSince1970: $0) }
        let appLatency = shownAt.map { $0.timeIntervalSince(committed) }
        XCTContext.runActivity(named: String(format: "%@ on canvas: app %.0f ms after the commit, observed %.0f ms after the command returned (%@)",
                                             label, (appLatency ?? -1) * 1000, (observed ?? -1) * 1000,
                                             agent.usesCLI ? "lienzo CLI" : "core")) { _ in }
        let observedLatency = try XCTUnwrap(observed, "\(label) did not appear on the canvas", file: file, line: line)
        let app = try XCTUnwrap(appLatency, "\(label): unreadable appearance time '\(axText(probe))'", file: file, line: line)
        XCTAssertGreaterThanOrEqual(app, 0, "\(label): shown before the commit?", file: file, line: line)
        XCTAssertLessThan(app, Self.liveReloadBudget, "\(label): live reload took \(app) s (budget \(Self.liveReloadBudget) s)", file: file, line: line)
        XCTAssertLessThan(observedLatency, Self.liveReloadBudget, "\(label): seen on screen after \(observedLatency) s", file: file, line: line)
    }

    func test_CA4_twentyChangeAgentBatchUndoneWithOneClickOnToast() throws {
        let fixture = try prepareBoardForAgentBatch()
        launchApp()
        XCTAssertTrue(card(fixture.userNote).waitForExistence(timeout: uiTimeout))

        let batch = try runTwentyChangeAgentBatch(on: fixture.board)
        // The toast lives AgentToastState.lifetime (10 s) after the batch arrives: look for it first.
        let undoAll = element(AccessibilityID.agentToastUndoAll)
        XCTAssertTrue(undoAll.waitForExistence(timeout: 5), "the agent toast did not appear")
        assertAgentCardsOnScreen(batch)

        undoAll.click() // the one click

        assertBatchUndone(batch, userNote: fixture.userNote)
    }

    func test_CA4_twentyChangeAgentBatchUndoneWithOneClickInActivityPanel() throws {
        let fixture = try prepareBoardForAgentBatch()
        launchApp()
        XCTAssertTrue(card(fixture.userNote).waitForExistence(timeout: uiTimeout))

        let batch = try runTwentyChangeAgentBatch(on: fixture.board)
        assertAgentCardsOnScreen(batch)
        // Close the toast so the click below is the only undo gesture.
        let closeToast = element(AccessibilityID.agentToastClose)
        if closeToast.waitForExistence(timeout: 5) { closeToast.click() }

        openActivityPanel()
        XCTAssertTrue(element(AccessibilityID.activityBatch(batch.batchId)).waitForExistence(timeout: uiTimeout),
                      "the agent batch is not listed in Actividad")
        let undoBatch = element(AccessibilityID.activityUndoBatch(batch.batchId))
        XCTAssertTrue(undoBatch.waitForExistence(timeout: uiTimeout))

        clickWhenHittable(undoBatch) // the one click

        assertBatchUndone(batch, userNote: fixture.userNote)
        XCTAssertTrue(waitForDisappearance(undoBatch, timeout: 5), "an undone batch must not offer «Deshacer lote» again")
    }

    /// A pending agent batch stays reachable (pinned in Actividad, counted on the toolbar button) after more
    /// than 50 newer batches on its board, and «Aceptar» there confirms it.
    func test_pendingAgentBatchIsPinnedInActivityAfterFiftyNewerBatches() throws {
        let board = try library.makeBoard("Confirmar")
        let mover = try library.makeNote(board.id, "Se mueve", at: (0, 0))
        try library.seed { _ = try $0.setPermission(board.id, .confirm) }
        let pending = try library.store.write(actor: "agent:claude-code", intent: "propuesta del agente") {
            try $0.addNote(to: board.id, text: "Propuesta", placement: .at(x: 0, y: 300))
        }
        let batchId = try XCTUnwrap(pending.batch?.id)
        XCTAssertEqual(pending.batch?.status, .pending)
        for i in 1...55 {
            try library.seed("Mover tarjeta") { _ = try $0.moveItems([mover.id], to: .to(x: Double(i), y: 0)) }
        }
        launchApp()
        waitForCurrentBoard(board.id)

        let activityButton = element(AccessibilityID.toolbarActivity)
        XCTAssertTrue(activityButton.waitForExistence(timeout: uiTimeout))
        // The count is the button's accessibility value (and its title, "Actividad (1)", when the toolbar shows text).
        func showsPending() -> Bool {
            (activityButton.value as? String)?.contains("1 pendiente") == true || activityButton.label.contains("(1)")
        }
        XCTAssertTrue(waitUntil(timeout: 5) { showsPending() },
                      "the toolbar button does not show the pending batch: \(activityButton.label) \(String(describing: activityButton.value))")
        clickWhenHittable(activityButton) // the toolbar button itself (CA4 opens the panel with ⌥⌘2)
        XCTAssertTrue(element(AccessibilityID.activityPanel).waitForExistence(timeout: uiTimeout))
        XCTAssertTrue(element(AccessibilityID.activityPendingHeader).waitForExistence(timeout: uiTimeout))
        let accept = element(AccessibilityID.activityAccept(batchId))
        XCTAssertTrue(accept.waitForExistence(timeout: uiTimeout), "the pending batch is not offered in Actividad")
        clickWhenHittable(accept)
        XCTAssertNotNil(library.wait(timeout: 5) { try library.store.batch(batchId)?.status == .applied ? true : nil },
                        "«Aceptar» did not confirm the batch")
        XCTAssertTrue(waitUntil(timeout: 5) { !showsPending() }, "the pending badge did not clear")
    }

    // MARK: - Helpers

    private struct Fixture {
        var board: String
        var userNote: String
    }

    private func prepareBoardForAgentBatch() throws -> Fixture {
        let board = try library.makeBoard("Retro semanal")
        let note = try library.makeNote(board.id, "Notas del equipo", at: (0, 0))
        return Fixture(board: board.id, userNote: note.id)
    }

    /// 12 notes + 8 connections = 20 changes in ONE agent batch (`lienzo apply`). The notes go in a
    /// compact 4×3 grid around the user's note so they are all inside the viewport (off-screen cards
    /// are culled and have no accessibility element).
    private func runTwentyChangeAgentBatch(on board: String) throws -> AgentSimulator.BatchResult {
        var ops: [JSONValue] = []
        for i in 0..<12 {
            let x = Double(-330 + (i % 4) * 250), y = Double(110 + (i / 4) * 100)
            ops.append(.object(["op": .string("add"), "kind": .string("note"), "ref": .string("n\(i)"),
                                "text": .string("Idea \(i + 1)"), "color": .string(i % 2 == 0 ? "yellow" : "green"),
                                "x": .number(x), "y": .number(y)]))
        }
        for i in 0..<8 {
            ops.append(.object(["op": .string("connect"), "from": .string("$n\(i)"), "to": .string("$n\(i + 1)")]))
        }
        let result = try agent.apply(board: board, plan: .object(["ops": .array(ops)]), intent: "lluvia de ideas")
        XCTAssertEqual(try library.store.changes(inBatch: result.batchId).count, 20, "the batch must have exactly 20 changes")
        let notes = result.createdIds.filter { library.item($0)?.kind == .note }
        XCTAssertEqual(notes.count, 12)
        return result
    }

    /// The 12 notes of the batch are on the canvas (one accessibility query, not one per card).
    private func assertAgentCardsOnScreen(_ batch: AgentSimulator.BatchResult, file: StaticString = #filePath, line: UInt = #line) {
        let notes = batch.createdIds.filter { library.item($0)?.kind == .note }
        XCTAssertTrue(waitForCards(notes, timeout: 5), "the agent's cards did not appear on the canvas", file: file, line: line)
    }

    private func assertBatchUndone(_ batch: AgentSimulator.BatchResult, userNote: String,
                                   file: StaticString = #filePath, line: UInt = #line) {
        let noteIds = batch.createdIds.filter { (try? library.store.item($0, includeDeleted: true))?.kind == .note }
        XCTAssertTrue(waitForCardsToDisappear(noteIds, timeout: 5), "the agent's cards are still on the canvas", file: file, line: line)
        XCTAssertTrue(card(userNote).exists, "the user's card must stay", file: file, line: line)

        let status = library.wait(timeout: 5) { () -> BatchStatus? in
            let status = try library.store.batch(batch.batchId)?.status
            return status == .undone ? status : nil
        }
        XCTAssertEqual(status, .undone, "batch status", file: file, line: line)
        for id in batch.createdIds {
            let item = try? library.store.item(id)
            let connection = try? library.store.connection(id)
            XCTAssertNil(item ?? nil, "card \(id) is still live", file: file, line: line)
            XCTAssertNil(connection ?? nil, "connection \(id) is still live", file: file, line: line)
        }
        // Exactly one undo batch, made by the user.
        let undos = ((try? library.store.batches(limit: 20)) ?? []).filter { $0.undoOf == batch.batchId }
        XCTAssertEqual(undos.count, 1, "one click = one undo batch", file: file, line: line)
        XCTAssertEqual(undos.first?.actor, Actor.user, file: file, line: line)
    }
}
