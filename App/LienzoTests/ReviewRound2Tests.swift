import AppKit
import LienzoCore
import UniformTypeIdentifiers
import XCTest

/// App regressions found in review round 2: ⌘Z goes back more than one step per card, "Deshacer todo"
/// and "Deshacer lote" over agent batches that create then edit the same card, and real drops
/// (`handleDrop(providers:at:)` with Finder file-URL providers) of images and `.lienzo` files.
@MainActor
final class ReviewRound2Tests: XCTestCase {
    private var harness: AppHarness!
    /// Another process (CLI / MCP server) on the same library.
    private var cli: LienzoStore!
    private var files: URL!

    override func setUp() async throws {
        try await super.setUp()
        harness = try AppHarness()
        harness.app.linkPreviewer = LinkPreviewer(isEnabled: false)
        cli = try LienzoStore(home: harness.home)
        files = FileManager.default.temporaryDirectory.appendingPathComponent("lienzo-round2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        cli = nil
        harness.tearDown()
        try? FileManager.default.removeItem(at: files)
        harness = nil
        try await super.tearDown()
    }

    private var app: AppModel { harness.app }
    private var store: LienzoStore { harness.store }

    private func assertNoUndoConflictMessage(file: StaticString = #filePath, line: UInt = #line) {
        let text = app.statusMessage?.text ?? ""
        XCTAssertFalse(text.contains("no se deshizo") || text.contains("no se deshicieron"), text, file: file, line: line)
    }

    // MARK: ⌘Z ⌘Z on the same card

    func testUndoTwiceAfterCreatingAndEditingANoteRemovesIt() throws {
        let board = try harness.makeBoard()
        harness.open(board)
        app.createNote(at: CGPoint(x: 100, y: 100))
        let id = try XCTUnwrap(app.canvas.editing?.itemId)
        app.updateEditingText("Hola")
        app.commitEditing()
        XCTAssertEqual(app.library.undoStack.undoEntries.count, 2)

        app.undo()
        XCTAssertEqual(try store.item(id)?.content.text, "")
        assertNoUndoConflictMessage()
        app.undo()
        XCTAssertNil(try store.item(id), "the second ⌘Z removes the note created by the first step")
        XCTAssertNil(app.document.item(id))
        assertNoUndoConflictMessage()
        XCTAssertFalse(app.canUndo)

        // And ⇧⌘Z twice brings both steps back.
        app.redo()
        XCTAssertEqual(try store.item(id)?.content.text, "")
        app.redo()
        XCTAssertEqual(try store.item(id)?.content.text, "Hola")
        assertNoUndoConflictMessage()
    }

    func testUndoTwiceAfterDraggingACardTwiceGoesBackToTheStart() throws {
        let board = try harness.makeBoard()
        harness.open(board)
        let a = try harness.addNote("A", on: board, at: .zero)
        app.canvas.viewport = Viewport(offset: .zero, scale: 1)
        for step in 1...2 {
            app.canvas.select(a.id)
            let start = harness.screen(CGPoint(x: 20 + Double(step - 1) * 50, y: 20))
            let end = CGPoint(x: start.x + 50, y: start.y)
            app.cardDragChanged(a.id, translation: CGSize(width: 50, height: 0), location: end)
            app.cardDragEnded(a.id, translation: CGSize(width: 50, height: 0), location: end)
        }
        XCTAssertEqual(try store.item(a.id)?.x, 100)
        app.undo()
        XCTAssertEqual(try store.item(a.id)?.x, 50)
        app.undo()
        XCTAssertEqual(try store.item(a.id)?.x, 0)
        assertNoUndoConflictMessage()
    }

    // MARK: Agent batches that create, then edit the same cards

    private func agentCreatesThenEdits(on board: Board) throws -> (create: Batch, edit: Batch, items: [Item]) {
        let create = try cli.write(actor: "agent:claude-code", intent: "crear") { w -> [Item] in
            let a = try w.addNote(to: board.id, text: "Idea", placement: .at(x: 0, y: 400))
            let b = try w.addNote(to: board.id, text: "Otra", placement: .at(x: 400, y: 400))
            try w.connect(from: a.id, to: b.id)
            return [a, b]
        }
        let edit = try cli.write(actor: "agent:claude-code", intent: "editar") { w in
            _ = try w.editItem(create.value[0].id, ItemPatch(text: "Idea editada", color: .some(.yellow)))
            _ = try w.moveItems([create.value[1].id], to: .by(dx: 0, dy: 80))
        }
        return (try XCTUnwrap(create.batch), try XCTUnwrap(edit.batch), create.value)
    }

    func testUndoAllOverCreateThenEditAgentBatchesRemovesEverything() throws {
        let board = try harness.makeBoard()
        harness.start()
        harness.open(board)
        let agent = try agentCreatesThenEdits(on: board)
        XCTAssertTrue(harness.waitUntil { self.app.agentToast?.batchIds.count == 2 }, "the two batches merge into one toast")

        app.undoAgentToast()
        XCTAssertTrue(try store.items(in: board.id).isEmpty, "the cards created by the first batch are removed too")
        XCTAssertTrue(try store.connections(in: board.id).isEmpty)
        XCTAssertEqual(try store.batch(agent.create.id)?.status, .undone)
        XCTAssertEqual(try store.batch(agent.edit.id)?.status, .undone)
        XCTAssertEqual(app.statusMessage?.text, "Se deshicieron los cambios de Claude")
        XCTAssertTrue(app.document.items.isEmpty)
    }

    func testUndoBatchFromActivityNewestThenOlder() throws {
        let board = try harness.makeBoard()
        harness.start()
        harness.open(board)
        let agent = try agentCreatesThenEdits(on: board)
        XCTAssertTrue(harness.waitUntil { self.app.document.items.count == 2 })

        app.undoBatchFromActivity(agent.edit.id)
        XCTAssertEqual(try store.item(agent.items[0].id)?.content.text, "Idea")
        app.undoBatchFromActivity(agent.create.id)
        XCTAssertNotEqual(app.statusMessage?.style, .error, app.statusMessage?.text ?? "")
        XCTAssertTrue(try store.items(in: board.id).isEmpty)
        XCTAssertEqual(try store.batch(agent.create.id)?.status, .undone)
    }

    // MARK: Real drops (NSItemProvider from Finder)

    private func writeImage(_ name: String, width: Int) throws -> URL {
        let url = files.appendingPathComponent(name)
        try makePNG(width: width, height: 300).write(to: url)
        return url
    }

    /// What Finder puts in a drag session for a file: a provider with a `public.file-url` item.
    private func finderProvider(_ url: URL) -> NSItemProvider {
        let provider = NSItemProvider(object: url as NSURL)
        XCTAssertTrue(PasteboardReader.dropTypes.contains { provider.hasItemConformingToTypeIdentifier($0.identifier) },
                      "the canvas accepts the provider (onDrop(of: PasteboardReader.dropTypes))")
        return provider
    }

    func testDroppingFiveFinderImagesDecodesTheProvidersIntoFiveNonOverlappingCards() throws {
        let board = try harness.makeBoard()
        harness.open(board)
        try harness.addNote("Ya estaba aquí", on: board, at: CGPoint(x: 600, y: 120))
        app.canvas.viewport = Viewport(offset: .zero, scale: 1)
        let providers = try (0..<5).map { finderProvider(try writeImage("foto\($0).png", width: 400 + $0 * 10)) }

        XCTAssertTrue(app.handleDrop(providers: providers, at: CGPoint(x: 100, y: 100)))
        XCTAssertTrue(harness.waitUntil(timeout: 10) { self.app.document.items.filter { $0.kind == .image }.count == 5 },
                      "the drop did not create 5 image cards")
        let images = app.document.items.filter { $0.kind == .image }
        XCTAssertEqual(Set(images.map { try? store.asset($0.content.assetId ?? "")?.originalName }),
                       Set((0..<5).map { "foto\($0).png" }))
        let frames = app.document.items.compactMap { app.document.layout.frame(of: $0.id) }
        XCTAssertEqual(frames.count, 6)
        for (i, a) in frames.enumerated() {
            for b in frames[(i + 1)...] { XCTAssertFalse(a.intersects(b), "\(a) overlaps \(b)") }
        }
        // One drop = one batch.
        let imageIds = Set(images.map(\.id))
        XCTAssertEqual(Set(try store.changes(boardId: board.id).filter { imageIds.contains($0.entityId) }.map(\.batchId)).count, 1)
        XCTAssertEqual(app.library.undoStack.undoTitle, "Soltar 5 imágenes")
    }

    func testDroppingAFinderLienzoFileImportsTheBoardWithImagesAndLeavesAReference() throws {
        let source = try harness.makeBoard("Exportado")
        let asset = try store.importAsset(data: makePNG(width: 20, height: 10), originalName: "logo.png")
        try store.write(actor: Actor.user) { w in
            try w.addImage(to: source.id, assetId: asset.id, placement: .at(x: 0, y: 0))
            try w.addNote(to: source.id, text: "Con imagen", placement: .at(x: 300, y: 0))
        }
        let archiveURL = files.appendingPathComponent("Exportado.lienzo")
        try app.exportData(boardId: source.id, format: .lienzo, withChildren: true).write(to: archiveURL)
        let destination = try harness.makeBoard("Mapa")
        harness.open(destination)
        app.canvas.viewport = Viewport(offset: .zero, scale: 1)

        XCTAssertTrue(app.handleDrop(providers: [finderProvider(archiveURL)], at: CGPoint(x: 400, y: 200)))
        XCTAssertTrue(harness.waitUntil(timeout: 10) { self.app.document.items.contains { $0.kind == .ref } },
                      "the drop did not leave a reference card")
        let ref = try XCTUnwrap(app.document.items.first { $0.kind == .ref })
        XCTAssertEqual(ref.x, (400 - ItemKind.ref.defaultWidth / 2).rounded())
        let importedId = try XCTUnwrap(ref.content.linkedBoardId)
        XCTAssertNotEqual(importedId, source.id)
        let imported = try store.items(in: importedId)
        XCTAssertEqual(imported.count, 2)
        let image = try XCTUnwrap(imported.first { $0.kind == .image })
        let importedAsset = try XCTUnwrap(store.asset(image.content.assetId ?? ""))
        XCTAssertEqual(importedAsset.width, 20)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.assetURL(importedAsset.id).path))
        XCTAssertEqual(app.statusMessage?.text, "Se importó «Exportado»")
    }
}
