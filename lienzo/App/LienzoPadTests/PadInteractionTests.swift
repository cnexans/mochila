import LienzoCore
import UIKit
import UniformTypeIdentifiers
import XCTest

/// iPad-specific behavior of the shared model: touch modes (Conectar by tapping two cards,
/// Seleccionar varias), paste from UIPasteboard, export to the share sheet, Files import and the
/// agent authorship of imported archives.
@MainActor
final class PadInteractionTests: XCTestCase {
    private var h: PadHarness!

    override func setUpWithError() throws {
        try super.setUpWithError()
        h = try PadHarness()
    }

    override func tearDown() {
        h.tearDown()
        super.tearDown()
    }

    // MARK: Touch modes

    func testConnectModeConnectsTheTwoTappedCardsInOneBatch() throws {
        let board = try h.makeBoard()
        let a = try h.addNote("Origen", on: board, at: CGPoint(x: 0, y: 0))
        let b = try h.addNote("Destino", on: board, at: CGPoint(x: 400, y: 0))

        h.app.startConnectMode()
        XCTAssertTrue(h.app.pad.isConnecting)
        XCTAssertEqual(h.app.pad.touchModeHint, "Toca la tarjeta de origen")
        h.app.cardTapped(a.id)
        XCTAssertEqual(h.app.pad.connectSourceId, a.id)
        XCTAssertNotNil(h.app.pad.touchModeHint)
        h.app.cardTapped(b.id)

        XCTAssertFalse(h.app.pad.isConnecting, "the mode ends after connecting")
        let connections = try h.store.connections(in: board.id)
        XCTAssertEqual(connections.count, 1)
        XCTAssertEqual(connections.first?.fromId, a.id)
        XCTAssertEqual(connections.first?.toId, b.id)
        h.app.undo()
        XCTAssertTrue(try h.store.connections(in: board.id).isEmpty, "one ⌘Z undoes the connection")
    }

    func testConnectWithTwoSelectedCardsConnectsThemImmediately() throws {
        let board = try h.makeBoard()
        let a = try h.addNote("A", on: board, at: CGPoint(x: 0, y: 0))
        let b = try h.addNote("B", on: board, at: CGPoint(x: 400, y: 0))
        h.app.canvas.select(a.id)
        h.app.canvas.addToSelection(b.id)
        h.app.startConnectMode()
        XCTAssertFalse(h.app.pad.isConnecting)
        XCTAssertEqual(try h.store.connections(in: board.id).count, 1)
    }

    func testMultiSelectModeTogglesCardsAndEscapeEndsIt() throws {
        let board = try h.makeBoard()
        let a = try h.addNote("A", on: board, at: CGPoint(x: 0, y: 0))
        let b = try h.addNote("B", on: board, at: CGPoint(x: 400, y: 0))
        h.app.startMultiSelect(with: a.id)
        h.app.cardTapped(b.id)
        XCTAssertEqual(h.app.canvas.selection, [a.id, b.id])
        h.app.cardTapped(a.id)
        XCTAssertEqual(h.app.canvas.selection, [b.id])
        h.app.endTouchMode()
        h.app.cardTapped(a.id)
        XCTAssertEqual(h.app.canvas.selection, [a.id], "normal taps select one card again")
    }

    func testTwoFingerGestureCancelsACardDrag() throws {
        let board = try h.makeBoard()
        let a = try h.addNote("A", on: board, at: CGPoint(x: 0, y: 0))
        let start = h.app.canvas.viewport.toScreen(CGPoint(x: 20, y: 20))
        h.app.cardDragChanged(a.id, translation: CGSize(width: 40, height: 0), location: CGPoint(x: start.x + 40, y: start.y))
        XCTAssertNotNil(h.app.canvas.drag)
        h.app.cancelSingleTouchGestures()
        XCTAssertNil(h.app.canvas.drag)
        h.app.cardDragEnded(a.id, translation: CGSize(width: 40, height: 0), location: CGPoint(x: start.x + 40, y: start.y))
        XCTAssertEqual(try h.store.item(a.id)?.x, 0, "the cancelled drag does not move the card")
    }

    /// Both fingers on cards: the drags SwiftUI begins after the pinch did are ignored too, for every card, until
    /// all fingers are lifted.
    func testNoCardGestureCountsUntilEveryFingerIsLifted() throws {
        let board = try h.makeBoard()
        let a = try h.addNote("A", on: board, at: CGPoint(x: 0, y: 0))
        let b = try h.addNote("B", on: board, at: CGPoint(x: 400, y: 0))
        let move = CGSize(width: 40, height: 30)
        let end = h.app.canvas.viewport.toScreen(CGPoint(x: 60, y: 50))

        h.app.touchSequenceBegan()
        h.app.cardDragChanged(a.id, translation: move, location: end)
        h.app.cancelSingleTouchGestures()
        XCTAssertNil(h.app.canvas.drag)
        for id in [a.id, b.id] {
            h.app.cardDragChanged(id, translation: move, location: end)
            h.app.resizeChanged(id, translation: move, location: end)
            h.app.connectDragChanged(from: id, location: end)
            XCTAssertFalse(h.app.canvas.isInteracting)
            h.app.cardDragEnded(id, translation: move, location: end)
            h.app.resizeEnded(id, translation: move, location: end)
            h.app.connectDragEnded(from: id, location: h.app.canvas.viewport.toScreen(CGPoint(x: 420, y: 20)))
        }
        for item in [a, b] {
            let now = try XCTUnwrap(h.store.item(item.id))
            XCTAssertEqual([now.x, now.y, now.w], [item.x, item.y, item.w])
        }
        XCTAssertTrue(try h.store.connections(in: board.id).isEmpty)

        h.app.touchSequenceBegan()
        h.app.cardDragChanged(a.id, translation: move, location: end)
        h.app.cardDragEnded(a.id, translation: move, location: end)
        XCTAssertNotEqual(try h.store.item(a.id)?.x, a.x, "the next one-finger drag moves the card")
    }

    /// Free text with a finger: the corner scales its letters with it, the left-edge handle changes only the wrap
    /// width, and a second finger cancels either.
    func testFingerScalesAndRewrapsFreeText() throws {
        let board = try h.makeBoard()
        let text = try h.store.write(actor: Actor.user) { w in
            try w.addItem(to: board.id, .element(try ElementPreset.required("text"), text: "Título", placement: .at(x: 100, y: 0)))
        }.value
        h.app.reloadCurrentBoard()
        let viewport = h.app.canvas.viewport
        let corner = CGPoint(x: text.x + text.w, y: 30)
        let grown = CGPoint(x: corner.x + text.w, y: 30)
        h.app.touchSequenceBegan()
        h.app.resizeChanged(text.id, translation: .zero, location: viewport.toScreen(corner))
        h.app.resizeEnded(text.id, translation: CGSize(width: text.w * viewport.scale, height: 0), location: viewport.toScreen(grown))
        var now = try XCTUnwrap(h.store.item(text.id))
        XCTAssertEqual(now.w, text.w * 2, accuracy: 1)
        XCTAssertEqual(now.content.fontSize, 36)

        let left = CGPoint(x: now.x, y: 20), wider = CGPoint(x: now.x - 80, y: 20)
        h.app.touchSequenceBegan()
        h.app.resizeChanged(text.id, translation: .zero, location: viewport.toScreen(left), wrap: true)
        h.app.resizeEnded(text.id, translation: CGSize(width: -80 * viewport.scale, height: 0), location: viewport.toScreen(wider), wrap: true)
        let wrapped = try XCTUnwrap(h.store.item(text.id))
        XCTAssertEqual(wrapped.w, now.w + 80, accuracy: 1)
        XCTAssertEqual(wrapped.x + wrapped.w, now.x + now.w, accuracy: 1)
        XCTAssertEqual(wrapped.content.fontSize, 36)
        now = wrapped

        h.app.touchSequenceBegan()
        h.app.resizeChanged(text.id, translation: .zero, location: viewport.toScreen(CGPoint(x: now.x + now.w, y: 30)))
        h.app.cancelSingleTouchGestures()
        h.app.resizeEnded(text.id, translation: CGSize(width: 200, height: 0), location: viewport.toScreen(CGPoint(x: now.x + now.w + 200, y: 30)))
        XCTAssertEqual(try XCTUnwrap(h.store.item(text.id)).w, now.w, "a second finger cancels the resize")
    }

    func testTouchTrackerReportsTheSecondFingerButNotAPalmNextToThePencil() {
        final class Touch: UITouch {
            private let kind: UITouch.TouchType
            init(_ kind: UITouch.TouchType) { self.kind = kind; super.init() }
            override var type: UITouch.TouchType { kind }
        }
        let tracker = CanvasTouchTracker()
        var reports = 0
        tracker.onSecondFinger = { reports += 1 }
        let first = Touch(.direct), second = Touch(.direct), pencil = Touch(.pencil)
        tracker.touchesBegan([pencil], with: nil)
        tracker.touchesBegan([first], with: nil)
        XCTAssertEqual(reports, 0)
        tracker.touchesEnded([pencil], with: nil)
        tracker.touchesBegan([second], with: nil)
        XCTAssertEqual(reports, 1)
        tracker.touchesEnded([first], with: nil)
        XCTAssertFalse(tracker.isIdle, "one finger is still down")
        tracker.touchesCancelled([second], with: nil)
        XCTAssertTrue(tracker.isIdle)
    }

    // MARK: Paste

    func testPasteFromPasteboardCreatesNotesLinksAndImages() throws {
        let board = try h.makeBoard()
        let pasteboard = try XCTUnwrap(UIPasteboard(name: UIPasteboard.Name("lienzo-tests-\(UUID().uuidString)"), create: true))
        defer { UIPasteboard.remove(withName: pasteboard.name) }

        pasteboard.string = "Primera idea"
        h.app.pasteFromClipboard(splitLines: false, pasteboard: pasteboard)
        XCTAssertTrue(h.waitUntil { (try? self.h.items(on: board.id).count) == 1 })
        XCTAssertEqual(try h.items(on: board.id).first?.kind, .note)

        pasteboard.string = "uno\ndos\ntres"
        h.app.pasteFromClipboard(splitLines: true, pasteboard: pasteboard)
        XCTAssertTrue(h.waitUntil { (try? self.h.items(on: board.id).count) == 4 }, "⌥⌘V: one note per line")

        pasteboard.items = [[UTType.png.identifier: makePNG()]]
        h.app.pasteFromClipboard(splitLines: false, pasteboard: pasteboard)
        XCTAssertTrue(h.waitUntil { (try? self.h.items(on: board.id).contains { $0.kind == .image }) == true })
    }

    // MARK: Export / import

    func testExportWritesAFileForTheShareSheet() throws {
        let board = try h.makeBoard("Plan Q1")
        try h.addNote("Hola", on: board, at: .zero)
        h.app.exportBoard(board.id, format: .lienzo)
        XCTAssertTrue(h.waitUntil { self.h.app.pad.share != nil })
        let url = try XCTUnwrap(h.app.pad.share?.url)
        XCTAssertEqual(url.lastPathComponent, "Plan Q1.lienzo")
        let archive = try LienzoArchive.decode(Data(contentsOf: url))
        XCTAssertEqual(archive.items.count, 1)
    }

    /// Titles have no length limit (agents, `import --as`, "Crear tablero" in the share sheet), but a
    /// file name has at most 255 bytes: a long accented title is cut and the export still works.
    func testExportOfABoardWithAVeryLongTitleWritesAShortenedFile() async throws {
        let title = String(repeating: "Investigación ", count: 20).trimmingCharacters(in: .whitespaces)
        XCTAssertGreaterThan(title.utf8.count, 255)
        let board = try h.makeBoard(title)
        try h.addNote("Hola", on: board, at: .zero)
        await h.app.shareExport(boardId: board.id, format: .lienzo, withChildren: false)
        let url = try XCTUnwrap(h.app.pad.share?.url, "status: \(String(describing: h.app.statusMessage))")
        let name = url.lastPathComponent
        XCTAssertLessThanOrEqual(name.decomposedStringWithCanonicalMapping.utf8.count, 255)
        XCTAssertTrue(name.hasPrefix("Investigación Investigación"))
        XCTAssertTrue(name.hasSuffix("….lienzo"), name)
        XCTAssertEqual(h.app.pad.share?.title, title)
        let archive = try LienzoArchive.decode(Data(contentsOf: url))
        XCTAssertEqual(archive.boards.first?.title, title)
    }

    func testExportOfABoardWithChildrenAsksFirst() throws {
        let board = try h.makeBoard("Padre")
        try h.makeBoard("Hijo", parent: board.id, open: false)
        h.app.exportBoard(board.id, format: .md)
        XCTAssertEqual(h.app.pad.exportRequest?.boardId, board.id)
        XCTAssertNil(h.app.pad.share)
    }

    func testImportingAnArchiveWithAgentCardsShowsAgentAuthorship() throws {
        // An archive made on the Mac: one card by the user, one by Claude.
        let source = try PadHarness()
        defer { source.tearDown() }
        let board = try source.makeBoard("Del Mac", open: false)
        try source.addNote("Mía", on: board, at: .zero)
        let agentNote = try source.addNote("De Claude", on: board, at: CGPoint(x: 400, y: 0), actor: "agent:claude-code")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("del-mac-\(UUID().uuidString).lienzo")
        try source.store.export(boardId: board.id, format: .lienzo).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        h.app.start()
        h.app.importPickedFiles([file], as: .archives)
        XCTAssertTrue(h.waitUntil { self.h.app.currentBoard?.title == "Del Mac" }, "the imported board opens")

        let imported = try h.items(on: XCTUnwrap(h.app.navigation.currentBoardId))
        let agentCopy = try XCTUnwrap(imported.first { $0.content.text == "De Claude" })
        let userCopy = try XCTUnwrap(imported.first { $0.content.text == "Mía" })
        XCTAssertEqual(h.app.library.agentEdits[agentCopy.id]?.actor, "agent:claude-code", "purple highlight")
        XCTAssertNil(h.app.library.agentEdits[userCopy.id])
        let toast = try XCTUnwrap(h.app.agentToast)
        XCTAssertEqual(toast.displayName, "Claude")
        XCTAssertEqual(toast.createdCards, 1)

        // Actividad marks the import batch, and "Deshacer todo" undoes the import.
        let batchId = try XCTUnwrap(toast.batchIds.first)
        XCTAssertEqual(ImportProvenance.agent(forBatch: batchId, store: h.store), "agent:claude-code")
        let entries = ActivityDescriber.entries(try h.store.activity(limit: 5), store: h.store)
        XCTAssertEqual(entries.first { $0.id == batchId }?.importedFrom, "agent:claude-code")
        h.app.undoAgentToast()
        XCTAssertNil(try h.store.item(agentCopy.id).flatMap { $0.deleted ? nil : $0 })
        _ = agentNote
    }

    /// Mac → iPad → Mac: the iPad export keeps `updatedBy` = the agent for the agent's cards and
    /// connections that nobody touched on the iPad, so the Mac still shows them as Claude's.
    func testExportRestoresAgentAuthorshipOfUntouchedImportedCards() async throws {
        let mac = try PadHarness()
        defer { mac.tearDown() }
        let board = try mac.makeBoard("Del Mac", open: false)
        try mac.addNote("Mía", on: board, at: .zero)
        let idea = try mac.addNote("Idea de Claude", on: board, at: CGPoint(x: 400, y: 0), actor: "agent:claude-code")
        let other = try mac.addNote("Otra de Claude", on: board, at: CGPoint(x: 800, y: 0), actor: "agent:claude-code")
        try mac.store.write(actor: "agent:claude-code") { try $0.connect(from: idea.id, to: other.id, label: "sigue") }
        let macFile = FileManager.default.temporaryDirectory.appendingPathComponent("del-mac-\(UUID().uuidString).lienzo")
        try mac.store.export(boardId: board.id, format: .lienzo).write(to: macFile)
        defer { try? FileManager.default.removeItem(at: macFile) }

        // iPad: import, then edit one of Claude's cards.
        h.app.start()
        await h.app.importArchives([macFile])
        let padRoot = try XCTUnwrap(h.app.navigation.currentBoardId)
        let padItems = try h.items(on: padRoot)
        XCTAssertTrue(padItems.allSatisfy { $0.updatedBy == Actor.user }, "the core stamps the importing actor")
        let padOther = try XCTUnwrap(padItems.first { $0.content.text == "Otra de Claude" })
        h.app.perform("Editar") { try $0.editItem(padOther.id, ItemPatch(text: "Otra de Claude, corregida")) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: ImportProvenance.Ledger.fileURL(for: h.store).path))

        let padData = try h.app.exportData(boardId: padRoot, format: .lienzo, withChildren: true)
        let padArchive = try LienzoArchive.decode(padData)
        func author(_ text: String, in archive: LienzoArchive) -> String? {
            archive.items.first { $0.content.text == text }?.updatedBy
        }
        XCTAssertEqual(author("Idea de Claude", in: padArchive), "agent:claude-code", "untouched: still Claude's")
        XCTAssertEqual(author("Otra de Claude, corregida", in: padArchive), Actor.user, "edited on the iPad: the user's")
        XCTAssertEqual(author("Mía", in: padArchive), Actor.user)
        XCTAssertEqual(padArchive.connections.map(\.updatedBy), ["agent:claude-code"])
        // The JSON export carries the same authorship.
        let json = try LienzoArchive.decode(h.app.exportData(boardId: padRoot, format: .json, withChildren: false))
        XCTAssertEqual(author("Idea de Claude", in: json), "agent:claude-code")

        // Back on the Mac (same shared import code): Claude's untouched card is highlighted again.
        let back = try PadHarness()
        defer { back.tearDown() }
        let padFile = FileManager.default.temporaryDirectory.appendingPathComponent("del-ipad-\(UUID().uuidString).lienzo")
        try padData.write(to: padFile)
        defer { try? FileManager.default.removeItem(at: padFile) }
        back.app.start()
        await back.app.importArchives([padFile])
        let backItems = try back.items(on: XCTUnwrap(back.app.navigation.currentBoardId))
        let backIdea = try XCTUnwrap(backItems.first { $0.content.text == "Idea de Claude" })
        XCTAssertEqual(Array(back.app.library.agentEdits.keys), [backIdea.id])
        XCTAssertEqual(back.app.library.agentEdits[backIdea.id]?.imported, true)
        XCTAssertEqual(back.app.agentToast?.displayName, "Claude")
    }

    func testAuthorshipMarksEndWhenTheCardChangesOrIsDeleted() async throws {
        let source = try PadHarness()
        defer { source.tearDown() }
        let board = try source.makeBoard("Del Mac", open: false)
        try source.addNote("Uno", on: board, at: .zero, actor: "agent:claude-code")
        try source.addNote("Dos", on: board, at: CGPoint(x: 400, y: 0), actor: "agent:claude-code")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("marks-\(UUID().uuidString).lienzo")
        try source.store.export(boardId: board.id, format: .lienzo).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        h.app.start()
        await h.app.importArchives([file])
        let root = try XCTUnwrap(h.app.navigation.currentBoardId)
        let items = try h.items(on: root)
        var ledger = ImportProvenance.Ledger.load(store: h.store)
        XCTAssertEqual(Set(ledger.items.keys), Set(items.map(\.id)))
        let uno = try XCTUnwrap(items.first { $0.content.text == "Uno" })
        let dos = try XCTUnwrap(items.first { $0.content.text == "Dos" })
        XCTAssertEqual(ledger.items[uno.id]?.actor, "agent:claude-code")

        h.app.perform("Mover") { try $0.editItem(uno.id, ItemPatch(x: 50)) }
        h.app.perform("Eliminar") { try $0.delete([dos.id]) }
        let archive = try ImportProvenance.exportArchive(boardId: root, withChildren: false, includeAssetData: false, store: h.store)
        XCTAssertEqual(archive.items.map(\.updatedBy), [Actor.user], "moved: the user's; deleted: not exported")
        try ledger.prune(store: h.store)
        XCTAssertTrue(ledger.isEmpty, "pruning drops marks that no longer hold")
    }

    // MARK: Files opened from other apps

    /// "Abrir en Lienzo" / AirDrop: iPadOS copies the file into Documents/Inbox, which it never purges.
    func testOpenedArchiveIsImportedAndRemovedFromTheInbox() async throws {
        let source = try PadHarness()
        defer { source.tearDown() }
        let board = try source.makeBoard("Recibido", open: false)
        try source.addNote("Hola", on: board, at: .zero)
        let documents = h.home.appendingPathComponent("Documents", isDirectory: true)
        let inbox = try XCTUnwrap(AppModel.inboxDirectory(documents: documents))
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let inboxFile = inbox.appendingPathComponent("Recibido.lienzo")
        try source.store.export(boardId: board.id, format: .lienzo).write(to: inboxFile)
        // A file outside the Inbox (e.g. Files with "open in place") is never deleted.
        let outside = h.home.appendingPathComponent("Fuera.lienzo")
        try FileManager.default.copyItem(at: inboxFile, to: outside)

        func pickedCopies() -> Set<String> {
            Set((try? FileManager.default.contentsOfDirectory(atPath: AppModel.pickedDirectory.path)) ?? [])
        }
        let copiesBefore = pickedCopies()
        h.app.start()
        await h.app.openIncomingFile(inboxFile, documents: documents)
        XCTAssertEqual(h.app.currentBoard?.title, "Recibido", "the archive was imported")
        XCTAssertFalse(FileManager.default.fileExists(atPath: inboxFile.path), "the Inbox copy is deleted")
        XCTAssertEqual(pickedCopies(), copiesBefore, "the temporary copy is deleted")

        await h.app.openIncomingFile(outside, documents: documents)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))

        // Unreadable / invalid files are deleted from the Inbox too.
        let broken = inbox.appendingPathComponent("Roto.lienzo")
        try Data("no es json".utf8).write(to: broken)
        await h.app.openIncomingFile(broken, documents: documents)
        XCTAssertFalse(FileManager.default.fileExists(atPath: broken.path))
        XCTAssertEqual(h.app.statusMessage?.style, .error)
    }

    /// A `.lienzo` dropped from Files (Split View / Slide Over) is copied to `tmp/drops` while it is
    /// read; the copy is deleted after the import, also when the archive is invalid.
    func testDroppedArchiveIsImportedAndItsTemporaryCopyDeleted() async throws {
        let source = try PadHarness()
        defer { source.tearDown() }
        let dropped = try source.makeBoard("Soltado", open: false)
        try source.addNote("Desde Archivos", on: dropped, at: .zero)
        let archiveFile = h.home.appendingPathComponent("Soltado.lienzo")
        try FileManager.default.createDirectory(at: h.home, withIntermediateDirectories: true)
        try source.store.export(boardId: dropped.id, format: .lienzo).write(to: archiveFile)
        let brokenFile = h.home.appendingPathComponent("Roto.lienzo")
        try Data("no es json".utf8).write(to: brokenFile)

        func provider(for file: URL) -> NSItemProvider {
            let provider = NSItemProvider()
            provider.suggestedName = file.lastPathComponent
            provider.registerFileRepresentation(forTypeIdentifier: UTType.lienzoBoard.identifier, visibility: .all) { completion in
                completion(file, false, nil)
                return nil
            }
            return provider
        }
        func dropCopies() -> Set<String> {
            Set((try? FileManager.default.contentsOfDirectory(atPath: PasteboardReader.dropsDirectory.path)) ?? [])
        }

        let board = try h.makeBoard("Destino")
        let copiesBefore = dropCopies()
        await h.app.insertDropped([provider(for: archiveFile)], at: CGPoint(x: 100, y: 100))
        let refs = try h.items(on: board.id).filter { $0.kind == .ref }
        XCTAssertEqual(refs.count, 1, "the archive was imported with a reference card")
        let target = try XCTUnwrap(refs.first?.content.linkedBoardId)
        XCTAssertEqual(try h.store.board(target)?.title, "Soltado")
        XCTAssertEqual(dropCopies(), copiesBefore, "the copy in tmp/drops is deleted after the import")
        XCTAssertTrue(FileManager.default.fileExists(atPath: archiveFile.path), "the dropped file itself is never touched")

        await h.app.insertDropped([provider(for: brokenFile)], at: CGPoint(x: 400, y: 100))
        XCTAssertEqual(h.app.statusMessage?.style, .error)
        XCTAssertEqual(dropCopies(), copiesBefore, "the copy of an invalid archive is deleted too")
        XCTAssertTrue(FileManager.default.fileExists(atPath: brokenFile.path))
    }

    /// Files outside `tmp/drops` (macOS Finder drops, the user's files) are never deleted.
    func testRemoveDropCopyOnlyDeletesCopiesUnderTmpDrops() throws {
        try FileManager.default.createDirectory(at: h.home, withIntermediateDirectories: true)
        let own = h.home.appendingPathComponent("Mio.lienzo")
        try Data("{}".utf8).write(to: own)
        PasteboardReader.removeDropCopy(.file(own))
        XCTAssertTrue(FileManager.default.fileExists(atPath: own.path))

        let folder = PasteboardReader.dropsDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appendingPathComponent("Copia.lienzo")
        try Data("{}".utf8).write(to: copy)
        PasteboardReader.removeDropCopy(.text("no es un archivo"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path))
        PasteboardReader.removeDropCopy(.file(copy))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "the copy's own folder is deleted")
        XCTAssertTrue(FileManager.default.fileExists(atPath: PasteboardReader.dropsDirectory.path), "tmp/drops itself stays")
    }

    /// Launch sweep: tmp/picked, tmp/drops, tmp/exports, tmp/preview and Inbox files of earlier runs.
    /// A file the system has just put in the Inbox for this launch is kept for `openIncomingFile`.
    func testLaunchSweepRemovesStaleDropsAndInboxFiles() throws {
        let documents = h.home.appendingPathComponent("Documents", isDirectory: true)
        let inbox = try XCTUnwrap(AppModel.inboxDirectory(documents: documents))
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let leftover = inbox.appendingPathComponent("Viejo.lienzo")
        try Data("{}".utf8).write(to: leftover)
        let drop = PasteboardReader.dropsDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: drop, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: drop.appendingPathComponent("Soltado.lienzo"))

        // Just arrived: kept (it is about to be opened).
        AppModel.removeStaleTemporaryFiles(documents: documents, now: Date())
        XCTAssertTrue(FileManager.default.fileExists(atPath: leftover.path), "a fresh Inbox file is kept")
        XCTAssertFalse(FileManager.default.fileExists(atPath: PasteboardReader.dropsDirectory.path), "tmp/drops is cleared")

        // A later launch: the file is older than the grace period.
        AppModel.removeStaleTemporaryFiles(documents: documents, now: Date().addingTimeInterval(AppModel.inboxGracePeriod + 60))
        XCTAssertFalse(FileManager.default.fileExists(atPath: leftover.path), "a stale Inbox file is deleted")
        XCTAssertTrue(FileManager.default.fileExists(atPath: inbox.path), "the Inbox folder itself stays")
    }

    /// "Importar archivo .lienzo…" also accepts JSON exports (Exportar → JSON): with a board open the
    /// file is imported with a reference card, never turned into a note linking to the deleted
    /// temporary copy. A file that is not an archive is reported in Spanish, by name.
    func testImportingAJSONExportWithABoardOpenImportsIt() throws {
        let source = try PadHarness()
        defer { source.tearDown() }
        let plan = try source.makeBoard("Plan", open: false)
        try source.addNote("Paso uno", on: plan, at: .zero)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("json-\(UUID().uuidString)/Plan.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        try source.store.export(boardId: plan.id, format: .json).write(to: file)

        let board = try h.makeBoard("Destino")
        h.app.importPickedFiles([file], as: .archives)
        XCTAssertTrue(h.waitUntil { (try? self.h.items(on: board.id).isEmpty) == false }, "nothing was imported")
        let items = try h.items(on: board.id)
        XCTAssertEqual(items.map(\.kind), [.ref], "a reference card, not a note linking to the file")
        let target = try XCTUnwrap(items.first?.content.linkedBoardId)
        XCTAssertEqual(try h.store.board(target)?.title, "Plan")
        XCTAssertEqual(try h.items(on: target).compactMap(\.content.text), ["Paso uno"])

        let broken = file.deletingLastPathComponent().appendingPathComponent("Roto.json")
        try Data(#"{"hola": 1}"#.utf8).write(to: broken)
        h.app.importPickedFiles([broken], as: .archives)
        XCTAssertTrue(h.waitUntil { self.h.app.statusMessage?.style == .error })
        XCTAssertEqual(h.app.statusMessage?.text, "No se pudo importar «Roto.json»: No es un archivo .lienzo válido")
        XCTAssertEqual(try h.items(on: board.id).count, 1, "an invalid file adds nothing")
    }

    // MARK: Placement of new cards

    /// SPEC "Auto placement: never overlap existing items": ⌘N / Nota, Columna, Tablero and inserts
    /// without a point go to free space near the center of the view, never on top of a card there.
    func testNewCardsNearTheCenterNeverCoverExistingCards() async throws {
        let board = try h.makeBoard()
        let center = h.app.canvas.visibleCenter
        // A card exactly where a centered note would go.
        try h.addNote("Ya estaba", on: board, at: CGPoint(x: center.x - 110, y: center.y - 30))

        h.app.createNote()
        h.app.updateEditingText("Con ⌘N")
        h.app.commitEditing()
        h.app.createNote(text: "Desde la paleta")
        h.app.createColumn()
        h.app.commitEditing()
        h.app.createChildBoardCard(title: "Sub")
        await h.app.insert([.text("Pegada")], at: nil, splitLines: false, gesture: .paste)
        await h.app.addImages(fileURLs: [try writePNG(width: 300, height: 400)], at: nil)

        h.app.reloadCurrentBoard()
        let layout = h.app.document.layout
        let ids = try h.items(on: board.id).filter { $0.parentItemId == nil }.map(\.id)
        XCTAssertEqual(ids.count, 7)
        let frames = try ids.map { try XCTUnwrap(layout.frame(of: $0)) }
        for i in frames.indices { for j in frames.indices where i < j {
            XCTAssertFalse(frames[i].intersects(frames[j]), "cards \(i) and \(j) overlap: \(frames[i]) \(frames[j])")
        } }
        // Still near the center: every new card is within reach of the view.
        let visible = CGRect(x: center.x - 900, y: center.y - 900, width: 1800, height: 1800)
        XCTAssertTrue(frames.allSatisfy { visible.contains($0) }, "\(frames)")
    }

    func testFreeOriginIsCenteredWhenFreeAndNearestFreeSpotOtherwise() {
        let size = CGSize(width: 220, height: 60)
        let center = CGPoint(x: 500, y: 300)
        XCTAssertEqual(AppModel.freeOrigin(size: size, around: center, occupied: []), CGPoint(x: 390, y: 270))
        // A card far away does not move it.
        let far = CGRect(x: 2000, y: 2000, width: 220, height: 60)
        XCTAssertEqual(AppModel.freeOrigin(size: size, around: center, occupied: [far]), CGPoint(x: 390, y: 270))
        // A card on the center: the result keeps 30 pt from it and stays close.
        let blocker = CGRect(x: 390, y: 262, width: 220, height: 60)
        let origin = AppModel.freeOrigin(size: size, around: center, occupied: [blocker])
        XCTAssertFalse(CGRect(origin: origin, size: size).insetBy(dx: -30, dy: -30).intersects(blocker), "\(origin)")
        XCTAssertLessThanOrEqual(abs(origin.y - 270), 130, "the nearest free spot is just above or below: \(origin)")
        // Everything around is taken: below all the content.
        let wall = CGRect(x: -5000, y: -5000, width: 10_000, height: 10_000)
        let below = AppModel.freeOrigin(size: size, around: center, occupied: [wall])
        XCTAssertGreaterThanOrEqual(below.y, wall.maxY + 30)
    }

    private func writePNG(width: Int, height: Int) throws -> URL {
        let url = h.home.appendingPathComponent("foto-\(UUID().uuidString).png")
        try FileManager.default.createDirectory(at: h.home, withIntermediateDirectories: true)
        try makePNG(width: width, height: height).write(to: url)
        return url
    }

    func testImportedAgentCardsGetTheImportedBadge() {
        let at = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(AgentEdit.badgeText(for: AgentEdit(actor: "agent:claude-code", at: at), now: at.addingTimeInterval(3)),
                       "Claude · hace 3 s")
        XCTAssertEqual(AgentEdit.badgeText(for: AgentEdit(actor: "agent:claude-code", at: at, imported: true), now: at),
                       "Claude · importado (.lienzo)")
    }

    func testArchiveWithoutAgentCardsHasNoProvenance() throws {
        let archive = LienzoArchive(root: "r", boards: [], items: [], connections: [], assets: [])
        XCTAssertNil(ImportProvenance.scan(archive))
    }
}
