import LienzoCore
import XCTest

/// Review round 3: pending agent batches stay reachable in the activity panel (pinned, toolbar badge) however
/// many batches come after them.
@MainActor
final class ReviewRound3Tests: XCTestCase {
    private var harness: AppHarness!
    /// Another process (CLI / MCP server) on the same library.
    private var cli: LienzoStore!

    override func setUp() async throws {
        try await super.setUp()
        harness = try AppHarness()
        cli = try LienzoStore(home: harness.home)
    }

    override func tearDown() async throws {
        cli = nil
        harness.tearDown()
        harness = nil
        try await super.tearDown()
    }

    private var app: AppModel { harness.app }
    private var store: LienzoStore { harness.store }

    func testPendingBatchStaysInTheActivityPanelAfterFiftyNewerBatches() throws {
        let board = try harness.makeBoard("Confirmar")
        let other = try harness.makeBoard("Otro")
        _ = try store.write(actor: Actor.user) { try $0.setPermission(board.id, .confirm) }
        let pending = try cli.write(actor: "agent:claude-code", intent: "propuesta") { try $0.addNote(to: board.id, text: "x") }
        let pendingId = try XCTUnwrap(pending.batch?.id)
        XCTAssertEqual(pending.batch?.status, .pending)
        let card = try harness.addNote("mover", on: board, at: CGPoint(x: 400, y: 0))
        for i in 1...(ActivityDescriberLimit.panel + 5) {
            _ = try store.write(actor: Actor.user) { try $0.moveItems([card.id], to: .to(x: Double(400 + i), y: 0)) }
        }

        // The panel's own query, board scope and library scope, and from another board.
        for scope in [board.id, nil, other.id] as [String?] {
            let activities = try ActivityDescriber.panelActivities(store: store, boardId: scope, limit: ActivityDescriberLimit.panel)
            XCTAssertEqual(activities.first?.batch.id, pendingId, "pending batch pinned first (scope \(scope ?? "library"))")
            XCTAssertEqual(activities.filter { $0.batch.id == pendingId }.count, 1, "listed once")
            XCTAssertLessThanOrEqual(activities.count, ActivityDescriberLimit.panel + 1)
        }
        // Without the pin it would have dropped out of the newest 50 batches of the board.
        XCTAssertFalse(try store.activity(boardId: board.id, limit: ActivityDescriberLimit.panel).contains { $0.batch.id == pendingId })

        harness.start()
        XCTAssertEqual(app.library.pendingBatchCount, 1)
        XCTAssertEqual(ActivityToolbarLabel.title(pending: 1), "Actividad (1)")
        XCTAssertEqual(ActivityToolbarLabel.title(pending: 0), "Actividad")

        // Accepting it from the panel clears the badge.
        app.acceptBatch(pendingId)
        XCTAssertEqual(try store.batch(pendingId)?.status, .applied)
        XCTAssertEqual(app.library.pendingBatchCount, 0)
        let after = try ActivityDescriber.panelActivities(store: store, boardId: board.id, limit: ActivityDescriberLimit.panel)
        XCTAssertFalse(after.contains { $0.batch.id == pendingId })
    }

    func testPendingCountFollowsExternalBatches() throws {
        let board = try harness.makeBoard("Confirmar")
        _ = try store.write(actor: Actor.user) { try $0.setPermission(board.id, .confirm) }
        harness.start()
        harness.open(board)
        XCTAssertEqual(app.library.pendingBatchCount, 0)
        let pending = try cli.write(actor: "agent:claude-code") { try $0.addNote(to: board.id, text: "x") }
        XCTAssertTrue(harness.waitUntil { self.app.library.pendingBatchCount == 1 }, "badge did not update")
        _ = try cli.write(actor: "agent:claude-code") { try $0.discardBatch(try XCTUnwrap(pending.batch?.id)) }
        XCTAssertTrue(harness.waitUntil { self.app.library.pendingBatchCount == 0 }, "badge did not clear")
    }
}

/// The activity panel's batch limit (`ActivityPanel.limit` is private to the view).
private enum ActivityDescriberLimit {
    static let panel = 50
}
