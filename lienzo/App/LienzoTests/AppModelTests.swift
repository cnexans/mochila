import LienzoCore
import XCTest

@MainActor
final class AppModelTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws {
        try await super.setUp()
        harness = try AppHarness()
    }

    override func tearDown() async throws {
        harness.tearDown()
        harness = nil
        try await super.tearDown()
    }

    private var app: AppModel { harness.app }
    private var store: LienzoStore { harness.store }

    func testStartOpensFirstBoardAndRemembersIt() throws {
        let board = try harness.makeBoard("Inicio")
        harness.start()
        XCTAssertEqual(app.navigation.currentBoardId, board.id)
        XCTAssertEqual(app.document.board?.title, "Inicio")
    }

    func testCreateNoteEditAndCommit() throws {
        let board = try harness.makeBoard()
        harness.open(board)
        app.createNote(at: CGPoint(x: 100, y: 100))
        let editing = try XCTUnwrap(app.canvas.editing)
        XCTAssertEqual(editing.mode, .noteText)
        XCTAssertNotNil(editing.creationBatchId)
        app.updateEditingText("# Hola\n- [ ] tarea")
        app.commitEditing()
        XCTAssertNil(app.canvas.editing)
        let item = try XCTUnwrap(store.item(editing.itemId))
        XCTAssertEqual(item.content.text, "# Hola\n- [ ] tarea")
        XCTAssertEqual(item.x, 76)
        XCTAssertEqual(item.updatedBy, Actor.user)
        XCTAssertEqual(app.library.undoStack.undoEntries.count, 2)

        app.toggleChecklist(itemId: item.id, line: 1)
        XCTAssertEqual(try store.item(item.id)?.content.text, "# Hola\n- [x] tarea")
    }

    func testAbandonedEmptyNoteIsRemovedWithoutUndoHistory() throws {
        let board = try harness.makeBoard()
        harness.open(board)
        app.createNote()
        let id = try XCTUnwrap(app.canvas.editing?.itemId)
        app.updateEditingText("   ")
        app.escapeKeyPressed()
        XCTAssertNil(try store.item(id))
        XCTAssertTrue(app.document.items.isEmpty)
        XCTAssertFalse(app.canUndo)
    }

    func testDragMovesSelectionAndUndoRedo() throws {
        let board = try harness.makeBoard()
        harness.open(board)
        let a = try harness.addNote("A", on: board, at: CGPoint(x: 0, y: 0))
        let b = try harness.addNote("B", on: board, at: CGPoint(x: 400, y: 0))
        app.canvas.viewport = Viewport(offset: CGPoint(x: 50, y: 50), scale: 2)
        app.canvas.setSelection([a.id, b.id])

        let start = harness.screen(CGPoint(x: 20, y: 20))
        app.cardDragChanged(a.id, translation: CGSize(width: 100, height: 40), location: CGPoint(x: start.x + 100, y: start.y + 40))
        XCTAssertEqual(app.displayFrame(b.id)?.minX, 450)
        app.cardDragEnded(a.id, translation: CGSize(width: 100, height: 40), location: CGPoint(x: start.x + 100, y: start.y + 40))
        XCTAssertNil(app.canvas.drag)
        XCTAssertEqual(try store.item(a.id)?.x, 50)
        XCTAssertEqual(try store.item(a.id)?.y, 20)
        XCTAssertEqual(try store.item(b.id)?.x, 450)

        app.undo()
        XCTAssertEqual(try store.item(a.id)?.x, 0)
        XCTAssertEqual(try store.item(b.id)?.x, 400)
        XCTAssertTrue(app.canRedo)
        app.redo()
        XCTAssertEqual(try store.item(a.id)?.x, 50)
        app.undo()
        XCTAssertEqual(try store.item(a.id)?.x, 0)
    }

    func testDragIntoAndOutOfColumn() throws {
        let board = try harness.makeBoard()
        harness.open(board)
        let note = try harness.addNote("N", on: board, at: CGPoint(x: 0, y: 0))
        let column = try store.write(actor: Actor.user) {
            try $0.addColumn(to: board.id, title: "Hecho", placement: .at(x: 500, y: 0))
        }.value
        app.reloadCurrentBoard()
        app.canvas.viewport = Viewport(offset: .zero, scale: 1)
        app.canvas.select(note.id)

        // Drop the note inside the column.
        let target = CGPoint(x: 560, y: 80)
        let translation = CGSize(width: target.x - 20, height: target.y - 20)
        app.cardDragChanged(note.id, translation: translation, location: target)
        XCTAssertEqual(app.canvas.drag?.dropTarget?.columnId, column.id)
        app.cardDragEnded(note.id, translation: translation, location: target)
        XCTAssertEqual(try store.item(note.id)?.parentItemId, column.id)
        XCTAssertEqual(app.document.layout.columnOf[note.id], column.id)

        // Drag it back out onto the canvas.
        let childFrame = try XCTUnwrap(app.document.layout.frame(of: note.id))
        let out = CGSize(width: -400, height: 300)
        let location = CGPoint(x: childFrame.midX + out.width, y: childFrame.midY + out.height)
        app.cardDragChanged(note.id, translation: out, location: location)
        XCTAssertNil(app.canvas.drag?.dropTarget)
        app.cardDragEnded(note.id, translation: out, location: location)
        let moved = try XCTUnwrap(store.item(note.id))
        XCTAssertNil(moved.parentItemId)
        XCTAssertEqual(moved.x, Double(childFrame.minX - 400))
    }

    func testConnectByDraggingDot() throws {
        let board = try harness.makeBoard()
        harness.open(board)
        let a = try harness.addNote("A", on: board, at: CGPoint(x: 0, y: 0))
        let b = try harness.addNote("B", on: board, at: CGPoint(x: 400, y: 0))
        app.canvas.viewport = Viewport(offset: .zero, scale: 1)
        let over = CGPoint(x: 450, y: 20)
        app.connectDragChanged(from: a.id, location: over)
        XCTAssertEqual(app.canvas.connectDrag?.targetId, b.id)
        app.connectDragEnded(from: a.id, location: over)
        XCTAssertNil(app.canvas.connectDrag)
        let connections = try store.connections(in: board.id)
        XCTAssertEqual(connections.count, 1)
        XCTAssertEqual(connections.first?.fromId, a.id)
        XCTAssertEqual(connections.first?.toId, b.id)

        // Clicking on the line selects it; ⌫ deletes it.
        app.backgroundTapped(at: CGPoint(x: 300, y: 20))
        XCTAssertEqual(app.canvas.selectedConnectionId, connections.first?.id)
        app.deleteSelection()
        XCTAssertTrue(try store.connections(in: board.id).isEmpty)
    }

    func testMarqueeDuplicateColorDelete() throws {
        let board = try harness.makeBoard()
        harness.open(board)
        let a = try harness.addNote("A", on: board, at: CGPoint(x: 0, y: 0))
        let b = try harness.addNote("B", on: board, at: CGPoint(x: 300, y: 0))
        _ = try harness.addNote("C", on: board, at: CGPoint(x: 0, y: 600))
        app.canvas.viewport = Viewport(offset: .zero, scale: 1)
        app.marqueeChanged(start: CGPoint(x: -10, y: -10), current: CGPoint(x: 600, y: 100))
        app.marqueeEnded()
        XCTAssertEqual(app.canvas.selection, [a.id, b.id])

        app.setColor(.yellow, for: app.canvas.selectionOrder)
        XCTAssertEqual(try store.item(a.id)?.color, .yellow)
        app.duplicateSelection()
        XCTAssertEqual(app.canvas.selection.count, 2)
        XCTAssertEqual(try store.items(in: board.id).count, 5)
        app.deleteSelection()
        XCTAssertEqual(try store.items(in: board.id).count, 3)
        XCTAssertTrue(app.canvas.selection.isEmpty)
    }

    func testResizeChangesWidth() throws {
        let board = try harness.makeBoard()
        harness.open(board)
        let a = try harness.addNote("A", on: board, at: .zero)
        app.canvas.viewport = Viewport(offset: .zero, scale: 0.5)
        app.resizeChanged(a.id, translation: CGSize(width: 40, height: 0))
        XCTAssertEqual(app.displayFrame(a.id)?.width, 300)
        app.resizeEnded(a.id, translation: CGSize(width: 40, height: 0))
        XCTAssertEqual(try store.item(a.id)?.w, 300)
    }

    func testChildBoardCardTitleRenamesBoardAndOpens() throws {
        let board = try harness.makeBoard("Raíz")
        harness.open(board)
        app.createChildBoardCard()
        let editing = try XCTUnwrap(app.canvas.editing)
        XCTAssertEqual(editing.mode, .title)
        app.updateEditingText("Investigación")
        app.commitEditing()
        let card = try XCTUnwrap(app.document.item(editing.itemId))
        let child = try XCTUnwrap(card.content.linkedBoardId)
        XCTAssertEqual(try store.board(child)?.title, "Investigación")
        XCTAssertEqual(app.document.boardCards[card.id]?.title, "Investigación")

        app.openItem(card.id)
        XCTAssertEqual(app.navigation.currentBoardId, child)
        XCTAssertEqual(app.document.ancestors.map(\.id), [board.id])
        app.goToParent()
        XCTAssertEqual(app.navigation.currentBoardId, board.id)
        XCTAssertEqual(app.canvas.selectionOrder, [card.id])
        app.goBack()
        XCTAssertEqual(app.navigation.currentBoardId, child)
        app.goForward()
        XCTAssertEqual(app.navigation.currentBoardId, board.id)
    }

    func testRefCardToItemCentersAndFlashesTarget() throws {
        let a = try harness.makeBoard("A")
        let b = try harness.makeBoard("B")
        let target = try store.write(actor: Actor.user) {
            try $0.addNote(to: b.id, text: "Objetivo", placement: .at(x: 2000, y: 1500))
        }.value
        let ref = try store.write(actor: Actor.user) {
            try $0.addRef(to: a.id, targetBoardId: b.id, targetItemId: target.id, placement: .at(x: 0, y: 0))
        }.value
        harness.open(a)
        XCTAssertEqual(app.document.refCards[ref.id]?.cardTitle, "Objetivo")
        XCTAssertEqual(app.document.refCards[ref.id]?.path, "/B")
        app.cardDoubleTapped(ref.id)
        XCTAssertEqual(app.navigation.currentBoardId, b.id)
        XCTAssertEqual(app.canvas.selectionOrder, [target.id])
        XCTAssertEqual(app.canvas.flash?.itemId, target.id)
        let frame = try XCTUnwrap(app.document.layout.frame(of: target.id))
        let center = app.canvas.viewport.toScreen(CGPoint(x: frame.midX, y: frame.midY))
        XCTAssertEqual(center.x, 600, accuracy: 0.5)
        XCTAssertEqual(center.y, 400, accuracy: 0.5)
    }

    func testDeepLinksAndWikiLinksNavigate() throws {
        let a = try harness.makeBoard("A")
        let roadmap = try harness.makeBoard("Roadmap")
        let hito = try store.write(actor: Actor.user) { try $0.addNote(to: roadmap.id, text: "Hito 1") }.value
        harness.open(a)
        app.handleIncomingURL(try XCTUnwrap(URL(string: hito.deepLink)))
        XCTAssertEqual(app.navigation.currentBoardId, roadmap.id)
        XCTAssertEqual(app.canvas.selectionOrder, [hito.id])
        app.navigate(to: a.id)
        app.openNoteLink(try XCTUnwrap(WikiLinkURL.url(for: "Roadmap")))
        XCTAssertEqual(app.navigation.currentBoardId, roadmap.id)
    }

    func testSidebarBoardActions() throws {
        harness.start()
        XCTAssertNil(app.navigation.currentBoardId)
        app.createBoard(parentId: nil)
        let root = try XCTUnwrap(app.navigation.currentBoardId)
        XCTAssertEqual(app.sidebarRenamingId, root)
        app.renameBoard(root, to: "Proyectos")
        XCTAssertEqual(app.library.entry(root)?.board.title, "Proyectos")
        app.createBoard(parentId: root)
        let child = try XCTUnwrap(app.navigation.currentBoardId)
        XCTAssertEqual(app.library.entry(child)?.board.parentId, root)
        XCTAssertEqual(app.uniqueBoardTitle("Nuevo tablero", parentId: root), "Nuevo tablero 2")
        let tree = BoardTreeNode.build(app.library.boardList)
        XCTAssertEqual(tree.count, 1)
        XCTAssertEqual(tree.first?.children.map(\.id), [child])

        // Deleting the current board's parent falls back to another board (none left → empty).
        app.requestDeleteBoard(root)
        app.confirmDeleteBoard()
        XCTAssertNil(app.navigation.currentBoardId)
        XCTAssertNil(app.document.board)
    }

    /// A board dragged from the sidebar (`.draggable(board.deepLink)`: a plain-text `lienzo://` item)
    /// goes through the real drop path, `handleDrop` → `insert`, and becomes a reference card.
    func testDropBoardDeepLinkFromSidebarCreatesReference() throws {
        let a = try harness.makeBoard("A")
        let b = try harness.makeBoard("B")
        harness.open(a)
        app.canvas.viewport = Viewport(offset: .zero, scale: 1)
        let provider = NSItemProvider(object: b.deepLink as NSString)
        XCTAssertTrue(app.handleDrop(providers: [provider], at: CGPoint(x: 300, y: 200)))
        XCTAssertTrue(harness.waitUntil { self.app.document.items.count == 1 })
        let ref = try XCTUnwrap(app.document.items.first)
        XCTAssertEqual(ref.kind, .ref)
        XCTAssertEqual(ref.content.linkedBoardId, b.id)
        XCTAssertNil(ref.content.linkedItemId)
        XCTAssertEqual(ref.x, (300 - ItemKind.ref.defaultWidth / 2).rounded())
        XCTAssertEqual(ref.y, 180)
        XCTAssertEqual(app.library.undoStack.undoTitle, "Soltar referencia")
        XCTAssertFalse(app.handleDrop(providers: [], at: .zero))
    }

    func testLiveReloadFromAnotherProcessHighlightsAgentCards() throws {
        let board = try harness.makeBoard()
        harness.start()
        harness.open(board)
        // A second store = another process (CLI / MCP server).
        let cli = try LienzoStore(home: harness.home)
        let added = try cli.write(actor: "agent:claude-code", intent: "idea") {
            try $0.addNote(to: board.id, text: "Desde el agente", placement: .at(x: 10, y: 10))
        }.value
        XCTAssertTrue(harness.waitUntil { self.app.document.item(added.id) != nil }, "agent card did not appear")
        XCTAssertEqual(app.library.agentEdits[added.id]?.displayName, "Claude")
        // The agent's batch is not part of the user's undo history.
        XCTAssertFalse(app.canUndo)
    }

    func testUndoSkipsAgentConflicts() throws {
        let board = try harness.makeBoard()
        harness.open(board)
        let a = try harness.addNote("A", on: board, at: .zero)
        app.canvas.select(a.id)
        app.cardDragChanged(a.id, translation: CGSize(width: 50, height: 0), location: CGPoint(x: 150, y: 100))
        app.cardDragEnded(a.id, translation: CGSize(width: 50, height: 0), location: CGPoint(x: 150, y: 100))
        // An agent edits the card afterwards: the user's undo must not clobber it.
        try store.write(actor: "agent:cli") { try $0.editItem(a.id, ItemPatch(x: 999)) }
        app.undo()
        XCTAssertEqual(try store.item(a.id)?.x, 999)
        XCTAssertEqual(app.statusMessage?.style, .info)
    }

    func testBendingAnArrow() throws {
        let board = try harness.makeBoard()
        harness.open(board)
        let a = try harness.addNote("a", on: board, at: CGPoint(x: 0, y: 0))
        let b = try harness.addNote("b", on: board, at: CGPoint(x: 600, y: 0))
        let c = try store.write(actor: Actor.user) { try $0.connect(from: a.id, to: b.id) }.value
        app.reloadCurrentBoard()
        app.canvas.selectedConnectionId = c.id
        let route = try XCTUnwrap(app.connectionRoute(c))
        XCTAssertTrue(route.vertices.isEmpty, "an arrow without a shape stays straight")

        // Dragging its middle bends it through the pointer; nothing is written until the drag ends.
        let target = CGPoint(x: route.midpoint.x, y: route.midpoint.y - 150)
        app.bendDragChanged(c.id, .stretch, 0, location: harness.screen(target))
        XCTAssertNotNil(app.canvas.bend)
        XCTAssertNil(try store.connection(c.id)?.shape)
        app.bendDragEnded(c.id, .stretch, 0, location: harness.screen(target))
        XCTAssertNil(app.canvas.bend)
        let bent = try XCTUnwrap(try store.connection(c.id))
        XCTAssertEqual(bent.shape, .curved)
        XCTAssertEqual(bent.points?.count, 1)
        XCTAssertLessThan(try XCTUnwrap(app.connectionRoute(bent)).distance(toX: Double(target.x), y: Double(target.y)), 1)

        // Escape drops a drag in progress, and the rest of the gesture is ignored.
        app.bendDragChanged(c.id, .vertex, 0, location: harness.screen(CGPoint(x: 0, y: 900)))
        app.cancelBendDrag()
        app.bendDragEnded(c.id, .vertex, 0, location: harness.screen(CGPoint(x: 0, y: 900)))
        XCTAssertEqual(try store.connection(c.id)?.points, bent.points)

        app.removeBendPoint(c.id, at: 0)
        XCTAssertEqual(try store.connection(c.id)?.shape, .straight)
        XCTAssertNil(try store.connection(c.id)?.points)

        app.setConnectionForm(c.id, .elbowU)
        XCTAssertEqual(try store.connection(c.id)?.shape, .elbow)
        XCTAssertEqual(try store.connection(c.id)?.points?.count, 2)
        app.setConnectionForm(c.id, .curveC)
        XCTAssertEqual(try store.connection(c.id)?.shape, .curved)
        XCTAssertNil(try store.connection(c.id)?.points)
    }

    func testOneFormPerShape() {
        XCTAssertEqual(ConnectionPreset.choices.map(\.shape), ConnectionShape.allCases)
        XCTAssertEqual(ConnectionPreset.choices.map(\.title), ["Recta", "Curva", "Con vértices"])
    }

    func testTidyingArrows() throws {
        let board = try harness.makeBoard()
        harness.open(board)
        let a = try harness.addNote("a", on: board, at: CGPoint(x: 0, y: 0))
        let wall = try harness.addNote("wall", on: board, at: CGPoint(x: 500, y: 0))
        let b = try harness.addNote("b", on: board, at: CGPoint(x: 1000, y: 0))
        let c = try store.write(actor: Actor.user) { try $0.connect(from: a.id, to: b.id) }.value
        app.reloadCurrentBoard()
        app.tidyConnections()
        let tidy = try XCTUnwrap(try store.connection(c.id))
        XCTAssertEqual(tidy.shape, .elbow)
        let line = try XCTUnwrap(app.connectionRoute(tidy)).line
        let card = try XCTUnwrap(app.document.layout.frames[wall.id])
        XCTAssertFalse(line.contains { card.contains(CGPoint($0)) })
        XCTAssertEqual(try store.item(wall.id)?.x, 500)
        // Nothing left to do, and one undo brings the arrow back.
        app.tidyConnections()
        XCTAssertEqual(try store.connection(c.id), tidy)
        app.undo()
        XCTAssertNil(try store.connection(c.id)?.shape)
    }

    func testConnectSelectionAndLabelEditing() throws {
        let board = try harness.makeBoard()
        harness.open(board)
        let a = try harness.addNote("A", on: board, at: .zero)
        let b = try harness.addNote("B", on: board, at: CGPoint(x: 400, y: 0))
        let c = try harness.addNote("C", on: board, at: CGPoint(x: 800, y: 0))
        app.canvas.setSelection([a.id, b.id, c.id])
        app.connectSelection()
        let connections = try store.connections(in: board.id)
        XCTAssertEqual(connections.count, 2)
        let first = try XCTUnwrap(connections.first { $0.fromId == a.id })
        app.startLabelEditing(first.id)
        app.canvas.labelEditing?.text = "causa"
        app.commitLabelEditing()
        XCTAssertEqual(try store.connection(first.id)?.label, "causa")
    }
}
