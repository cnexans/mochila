import LienzoCore
import XCTest

/// AI-native UI: agent toast, presence pill, activity panel actions and permissions.
@MainActor
final class AgentActivityTests: XCTestCase {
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

    @discardableResult
    private func agentAdds(cards: Int, connections: Int, on board: Board, actor: String = "agent:claude-code") throws -> WriteResult<[Item]> {
        try cli.write(actor: actor, intent: "brainstorm") { w -> [Item] in
            var items: [Item] = []
            for i in 0..<cards {
                items.append(try w.addNote(to: board.id, text: "Idea \(i)", placement: .at(x: Double(i) * 300, y: 400)))
            }
            for i in 0..<connections { try w.connect(from: items[i].id, to: items[i + 1].id) }
            return items
        }
    }

    func testAgentBatchShowsToastAndPresenceAndUndoAll() throws {
        let board = try harness.makeBoard()
        harness.start()
        harness.open(board)
        let result = try agentAdds(cards: 3, connections: 2, on: board)
        XCTAssertTrue(harness.waitUntil { self.app.agentToast != nil }, "agent toast did not appear")
        let toast = try XCTUnwrap(app.agentToast)
        XCTAssertEqual(toast.message, "Claude añadió 3 tarjetas y 2 conexiones")
        XCTAssertFalse(toast.isPending)
        XCTAssertEqual(toast.batchIds, [result.batch?.id].compactMap { $0 })
        XCTAssertEqual(app.library.agentPresence?.displayName, "Claude")
        XCTAssertTrue(app.library.agentPresence?.isActive(at: Date()) ?? false)
        XCTAssertFalse(app.library.agentPresence?.isActive(at: Date().addingTimeInterval(61)) ?? true)

        // "Ver cambios" selects the agent's cards and opens the activity panel.
        app.showAgentChanges()
        XCTAssertEqual(app.inspector, .activity)
        XCTAssertEqual(Set(app.canvas.selectionOrder), Set(result.value.map(\.id)))

        // "Deshacer todo" in one click.
        app.undoAgentToast()
        XCTAssertNil(app.agentToast)
        XCTAssertTrue(try store.items(in: board.id).isEmpty)
        XCTAssertTrue(try store.connections(in: board.id).isEmpty)
        XCTAssertEqual(try store.batch(try XCTUnwrap(result.batch?.id))?.status, .undone)
        XCTAssertTrue(app.document.items.isEmpty)
        XCTAssertEqual(app.statusMessage?.text, "Se deshicieron los cambios de Claude")
    }

    func testConsecutiveAgentBatchesMergeIntoOneToast() throws {
        let board = try harness.makeBoard()
        harness.start()
        harness.open(board)
        try agentAdds(cards: 2, connections: 1, on: board)
        XCTAssertTrue(harness.waitUntil { self.app.agentToast != nil })
        let first = try cli.write(actor: "agent:claude-code", intent: "editar") { w in
            try w.editItem(try XCTUnwrap(try self.cli.items(in: board.id).first).id, ItemPatch(color: .some(.yellow)))
        }
        XCTAssertTrue(harness.waitUntil { self.app.agentToast?.batchIds.count == 2 })
        XCTAssertEqual(app.agentToast?.message, "Claude añadió 2 tarjetas y 1 conexión, modificó 1 tarjeta")
        XCTAssertEqual(app.agentToast?.batchIds.last, first.batch?.id)
        // A different agent starts a new toast.
        try agentAdds(cards: 1, connections: 0, on: board, actor: "agent:cursor")
        XCTAssertTrue(harness.waitUntil { self.app.agentToast?.actor == "agent:cursor" })
        XCTAssertEqual(app.agentToast?.message, "cursor añadió 1 tarjeta")
    }

    func testTwentyChangeAgentBatchUndoneWithOneClickFromActivity() throws {
        let board = try harness.makeBoard()
        harness.start()
        harness.open(board)
        let result = try agentAdds(cards: 11, connections: 9, on: board)
        XCTAssertEqual(result.changeCount, 20)
        let batchId = try XCTUnwrap(result.batch?.id)
        XCTAssertTrue(harness.waitUntil { self.app.document.items.count == 11 })

        let entries = ActivityDescriber.entries(try store.activity(boardId: board.id, limit: 10), store: store)
        let entry = try XCTUnwrap(entries.first { $0.id == batchId })
        XCTAssertTrue(entry.isAgent)
        XCTAssertEqual(entry.actorName, "Claude")
        XCTAssertEqual(entry.summary, "+11 tarjetas · +9 conexiones")
        XCTAssertEqual(entry.lines.count, 20)
        XCTAssertEqual(entry.lines[0].text, "Añadió nota «Idea 0»")
        XCTAssertEqual(entry.lines[11].text, "Conectó «Idea 0» → «Idea 1»")

        app.undoBatchFromActivity(batchId)
        XCTAssertTrue(app.document.items.isEmpty)
        XCTAssertTrue(try store.connections(in: board.id).isEmpty)
        XCTAssertEqual(try store.batch(batchId)?.status, .undone)
        // The undo is a user operation: ⌘Z brings the agent's work back.
        XCTAssertTrue(app.canUndo)
        app.undo()
        XCTAssertEqual(app.document.items.count, 11)
    }

    func testPendingBatchesAcceptAndDiscard() throws {
        let board = try harness.makeBoard()
        harness.start()
        harness.open(board)
        app.setPermission(.confirm, for: board.id)
        XCTAssertEqual(try store.board(board.id)?.permission, .confirm)
        XCTAssertEqual(app.library.undoStack.undoTitle, "Permisos: Pedir confirmación por lote")

        let pending = try agentAdds(cards: 2, connections: 0, on: board)
        XCTAssertEqual(pending.batch?.status, .pending)
        XCTAssertTrue(harness.waitUntil { self.app.agentToast?.isPending == true })
        app.acceptAgentToast()
        XCTAssertEqual(try store.batch(try XCTUnwrap(pending.batch?.id))?.status, .applied)
        XCTAssertNil(app.agentToast)

        let second = try agentAdds(cards: 1, connections: 0, on: board)
        let secondId = try XCTUnwrap(second.batch?.id)
        XCTAssertTrue(harness.waitUntil { self.app.document.items.count == 3 })
        app.discardBatch(secondId)
        XCTAssertEqual(try store.batch(secondId)?.status, .discarded)
        XCTAssertEqual(app.document.items.count, 2)

        // Read-only boards reject agent writes; the user still edits freely.
        app.setPermission(.readonly, for: board.id)
        XCTAssertThrowsError(try agentAdds(cards: 1, connections: 0, on: board))
        app.createNote(text: "Sigo escribiendo")
        XCTAssertEqual(app.document.items.count, 3)
    }

    func testAgentToastMessages() {
        var toast = AgentToastState(actor: "agent:claude-code")
        XCTAssertEqual(toast.message, "Claude hizo 1 cambio")
        toast.createdCards = 1
        XCTAssertEqual(toast.message, "Claude añadió 1 tarjeta")
        toast.createdConnections = 3
        toast.deletedCards = 2
        toast.createdBoards = 1
        XCTAssertEqual(toast.message, "Claude añadió 1 tarjeta y 3 conexiones, creó 1 tablero, eliminó 2 tarjetas")
        XCTAssertEqual(AgentToastState(actor: "agent:cli", createdCards: 4).message, "cli añadió 4 tarjetas")
    }

    func testActivityDescriberVerbs() throws {
        let board = try harness.makeBoard("Mapa")
        let note = try harness.store.write(actor: Actor.user) { try $0.addNote(to: board.id, text: "**Hola** mundo", placement: .at(x: 0, y: 0)) }.value
        try harness.store.write(actor: Actor.user) { try $0.editItem(note.id, ItemPatch(x: 50, y: 60)) }
        try harness.store.write(actor: Actor.user) { try $0.editItem(note.id, ItemPatch(color: .some(.red))) }
        try harness.store.write(actor: Actor.user) { try $0.editItem(note.id, ItemPatch(w: 400)) }
        try harness.store.write(actor: Actor.user) { try $0.editItem(note.id, ItemPatch(text: "Adiós")) }
        try harness.store.write(actor: Actor.user) { try $0.renameBoard(board.id, title: "Mapa 2") }
        try harness.store.write(actor: Actor.user) { try $0.delete([note.id]) }
        let entries = ActivityDescriber.entries(try store.activity(limit: 20), store: store)
        let texts = entries.reversed().flatMap { $0.lines.map(\.text) }
        XCTAssertEqual(Array(texts.suffix(7)), [
            "Añadió nota «Hola mundo»",
            "Movió nota «Hola mundo»",
            "Cambió el color de nota «Hola mundo»",
            "Cambió el tamaño de nota «Hola mundo»",
            "Editó nota «Adiós»",
            "Renombró «Mapa» a «Mapa 2»",
            "Eliminó nota «Adiós»",
        ])
        XCTAssertTrue(entries.allSatisfy { !$0.isAgent && $0.actorName == "Tú" })
        XCTAssertEqual(ActivityDescriber.summary(counts: ["item.create": 2, "item.update": 1, "item.delete": 1]),
                       "+2 tarjetas · 1 tarjeta editada · 1 eliminado")
    }
}
