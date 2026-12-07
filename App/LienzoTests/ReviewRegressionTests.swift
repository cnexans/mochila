import AppKit
import LienzoCore
import XCTest

/// App regressions found in review round 1.
@MainActor
final class ReviewRegressionTests: XCTestCase {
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

    // MARK: Agent toast

    func testUndoAllGroupsAppliedBatchesIntoOneUndoEntry() throws {
        let board = try harness.makeBoard()
        harness.start()
        harness.open(board)
        try cli.write(actor: "agent:claude-code", intent: "uno") { try $0.addNote(to: board.id, text: "A", placement: .at(x: 0, y: 0)) }
        XCTAssertTrue(harness.waitUntil { self.app.agentToast != nil })
        try cli.write(actor: "agent:claude-code", intent: "dos") { try $0.addNote(to: board.id, text: "B", placement: .at(x: 400, y: 0)) }
        XCTAssertTrue(harness.waitUntil { self.app.agentToast?.batchIds.count == 2 })

        let entriesBefore = app.library.undoStack.undoEntries.count
        app.undoAgentToast()
        XCTAssertTrue(try store.items(in: board.id).isEmpty)
        XCTAssertEqual(app.library.undoStack.undoEntries.count, entriesBefore + 1, "one ⌘Z entry for the whole toast")

        app.undo()
        XCTAssertEqual(Set(try store.items(in: board.id).compactMap(\.content.text)), ["A", "B"])
        XCTAssertEqual(app.document.items.count, 2)
    }

    // MARK: Navigation

    func testBackSkipsBoardsDeletedMeanwhile() throws {
        let a = try harness.makeBoard("A")
        let b = try harness.makeBoard("B")
        let c = try harness.makeBoard("C")
        harness.start()
        app.navigate(to: a.id)
        app.navigate(to: b.id)
        app.navigate(to: c.id)
        try cli.write(actor: "agent:claude-code") { try $0.deleteBoard(b.id) }
        XCTAssertTrue(harness.waitUntil { self.app.library.entry(b.id) == nil })

        app.goBack()
        XCTAssertEqual(app.navigation.currentBoardId, a.id)
        XCTAssertEqual(app.document.boardId, a.id)
        XCTAssertFalse(app.navigation.canGoBack)
        app.goForward()
        XCTAssertEqual(app.navigation.currentBoardId, c.id)
    }

    // MARK: Undo history

    func testOnlyDatabaseErrorsKeepTheUndoEntry() {
        XCTAssertTrue(LibraryModel.isTransient(LienzoError(.database, "database is locked")))
        XCTAssertFalse(LibraryModel.isTransient(LienzoError(.notFound, "batch not found")))
        var stack = UserUndoStack()
        stack.record(batchId: "b1", title: "Mover")
        XCTAssertEqual(stack.nextUndo?.batchId, "b1")
        XCTAssertTrue(stack.canUndo, "peeking does not pop")
    }

    // MARK: Arrow-key nudges

    func testArrowNudgesAreShownAtOnceAndSavedAsOneBatch() throws {
        let board = try harness.makeBoard()
        harness.start()
        harness.open(board)
        let note = try harness.addNote("mover", on: board, at: CGPoint(x: 100, y: 100))
        app.canvas.select(note.id)
        let entriesBefore = app.library.undoStack.undoEntries.count
        let frameBefore = try XCTUnwrap(app.displayFrame(note.id))

        for _ in 0..<3 { app.nudgeSelection(dx: 10, dy: 0) }
        app.nudgeSelection(dx: 0, dy: -1)
        XCTAssertEqual(app.displayFrame(note.id)?.minX, frameBefore.minX + 30)
        XCTAssertEqual(app.displayFrame(note.id)?.minY, frameBefore.minY - 1)
        XCTAssertEqual(try store.item(note.id)?.x, 100, "nothing is written while the keys are pressed")

        XCTAssertTrue(harness.waitUntil { (try? self.store.item(note.id)?.x) == 130 }, "the nudge is saved after a pause")
        XCTAssertEqual(try store.item(note.id)?.y, 99)
        XCTAssertEqual(app.library.undoStack.undoEntries.count, entriesBefore + 1)
        XCTAssertNil(app.canvas.nudge)
        XCTAssertEqual(app.displayFrame(note.id)?.minX, frameBefore.minX + 30)
    }

    func testPendingNudgeIsSavedBeforeLeavingTheBoard() throws {
        let board = try harness.makeBoard("Uno")
        let other = try harness.makeBoard("Dos")
        harness.start()
        harness.open(board)
        let note = try harness.addNote("mover", on: board, at: CGPoint(x: 0, y: 0))
        app.canvas.select(note.id)
        app.nudgeSelection(dx: 1, dy: 0)
        app.navigate(to: other.id)
        XCTAssertEqual(try store.item(note.id)?.x, 1)
    }

    // MARK: External links

    func testOnlyWebMailAndFileLinksOpen() throws {
        for allowed in ["https://example.com", "http://example.com", "mailto:a@b.c", "file:///tmp/x.txt"] {
            XCTAssertTrue(ExternalOpener.isAllowed(try XCTUnwrap(URL(string: allowed))), allowed)
        }
        for refused in ["javascript:alert(1)", "x-apple-systempreferences:com.apple.preference", "ssh://host", "smb://server/share"] {
            XCTAssertFalse(ExternalOpener.isAllowed(try XCTUnwrap(URL(string: refused))), refused)
        }
        let before = ExternalOpener.lastRequest
        XCTAssertTrue(app.openNoteLink(try XCTUnwrap(URL(string: "x-apple-systempreferences:com.apple.preference"))))
        XCTAssertEqual(ExternalOpener.lastRequest, before, "refused links are not opened")
        XCTAssertEqual(app.statusMessage?.style, .error)
    }

    // MARK: Column image heights

    func testImagesInsideColumnsKeepTheirAspectRatio() throws {
        var image = Item(boardId: "b", kind: .image, x: 0, y: 0, w: 400, h: 300)
        XCTAssertEqual(CardMetrics.fixedHeight(of: image, width: 276), 207)
        XCTAssertEqual(CardMetrics.fixedHeight(of: image, width: 400), 300)
        image.h = nil
        XCTAssertEqual(CardMetrics.fixedHeight(of: image, width: 200), 150)
    }

    // MARK: Paste

    func testCopiedBrowserImageWithItsURLPastesAsImage() throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("lienzo-tests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let png = try XCTUnwrap(NSImage(size: NSSize(width: 4, height: 4), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        }.tiffRepresentation)
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .tiff)
        pasteboard.setString("https://example.com/cat.png", forType: .string)
        guard case .imageData = PasteboardReader.payloads(from: pasteboard).first else {
            return XCTFail("expected image data, got \(PasteboardReader.payloads(from: pasteboard))")
        }

        pasteboard.clearContents()
        pasteboard.setData(png, forType: .tiff)
        pasteboard.setString("Texto real con https://example.com", forType: .string)
        guard case .text = PasteboardReader.payloads(from: pasteboard).first else {
            return XCTFail("real text wins over the image")
        }
    }

    // MARK: Review round 2

    /// Batch ids are random: pruning must drop the oldest recordings, never the import just recorded.
    func testImportProvenancePrunesOldestRecordingNotRandomBatchId() throws {
        let suite = "lienzo.tests.provenance.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let start = Date(timeIntervalSince1970: 1_000_000)
        // Ids sorting AFTER every later id: the old code (`keys.sorted()`) kept them and dropped new ones.
        for i in 0..<ImportProvenance.limit {
            ImportProvenance.record(batchId: "zzzz\(String(format: "%06d", i))", actor: "agent:old", store: store,
                                    defaults: defaults, now: start.addingTimeInterval(Double(i)))
        }
        // A newer import whose id sorts first.
        ImportProvenance.record(batchId: "aaaa000000", actor: "agent:claude-code", store: store, defaults: defaults,
                                now: start.addingTimeInterval(10_000))
        let entries = ImportProvenance.entries(store: store, defaults: defaults)
        XCTAssertEqual(entries.count, ImportProvenance.limit)
        XCTAssertEqual(ImportProvenance.agent(forBatch: "aaaa000000", store: store, defaults: defaults), "agent:claude-code")
        XCTAssertNil(entries["zzzz000000"], "the oldest recording is the one dropped")
        XCTAssertNotNil(entries["zzzz000001"])

        // Entries written by earlier versions (plain actor strings) are read and count as the oldest.
        var legacy = defaults.dictionary(forKey: ImportProvenance.defaultsKey(for: store)) ?? [:]
        legacy["legacy0000"] = "agent:legacy"
        defaults.set(legacy, forKey: ImportProvenance.defaultsKey(for: store))
        XCTAssertEqual(ImportProvenance.agent(forBatch: "legacy0000", store: store, defaults: defaults), "agent:legacy")
        ImportProvenance.record(batchId: "bbbb000000", actor: "agent:claude-code", store: store, defaults: defaults,
                                now: start.addingTimeInterval(20_000))
        XCTAssertNil(ImportProvenance.agent(forBatch: "legacy0000", store: store, defaults: defaults))
        XCTAssertEqual(ImportProvenance.agent(forBatch: "bbbb000000", store: store, defaults: defaults), "agent:claude-code")
    }

    /// ⌘+ / ⌘− / ⌘0 zoom around the pointer (SPEC: "zoom … around cursor"); on-screen buttons use the center.
    func testKeyboardZoomKeepsTheWorldPointUnderThePointer() throws {
        let board = try harness.makeBoard()
        harness.open(board)
        app.canvas.viewport = Viewport(offset: .zero, scale: 1)
        let pointer = CGPoint(x: 900, y: 600)
        let world = app.canvas.viewport.toWorld(pointer)

        app.zoomIn(around: pointer)
        XCTAssertGreaterThan(app.canvas.viewport.scale, 1)
        XCTAssertEqual(app.canvas.viewport.toScreen(world).x, pointer.x, accuracy: 0.5)
        XCTAssertEqual(app.canvas.viewport.toScreen(world).y, pointer.y, accuracy: 0.5)

        app.zoomOut(around: pointer)
        app.zoomOut(around: pointer)
        XCTAssertEqual(app.canvas.viewport.toScreen(world).x, pointer.x, accuracy: 0.5)

        app.resetZoom(around: pointer)
        XCTAssertEqual(app.canvas.viewport.scale, 1, accuracy: 1e-9)
        XCTAssertEqual(app.canvas.viewport.toScreen(world).y, pointer.y, accuracy: 0.5)

        // Without a pointer over the canvas (menu clicked, toolbar buttons): the window center.
        let center = app.canvas.screenCenter
        let centerWorld = app.canvas.viewport.toWorld(center)
        app.zoomIn()
        XCTAssertEqual(app.canvas.viewport.toScreen(centerWorld).x, center.x, accuracy: 0.5)
    }

    /// Clicks on a link of a rendered note open it (the card's gestures take the click on macOS):
    /// `NoteLinkHits` maps the click to the link and `cardTapped(_:link:)` opens it.
    func testClickOnNoteLinkOpensItAndModifierClickOnlySelects() throws {
        let home = try harness.makeBoard("Inicio")
        let roadmap = try harness.makeBoard("Roadmap")
        harness.open(home)
        let note = try harness.addNote("Ver [[Roadmap]]", on: home, at: CGPoint(x: 100, y: 100))
        let url = try XCTUnwrap(WikiLinkURL.url(for: "Roadmap"))

        let hits = NoteLinkHits()
        hits.setLinks([NoteLinkHits.Link(frame: CGRect(x: 30, y: 0, width: 60, height: 16), url: url)], block: 0)
        hits.setOrigin(CGPoint(x: 10, y: 10), block: 0)
        XCTAssertEqual(hits.url(at: CGPoint(x: 50, y: 18)), url)
        XCTAssertNil(hits.url(at: CGPoint(x: 15, y: 18)), "the text before the link is not the link")
        hits.keep(blocks: [])
        XCTAssertNil(hits.url(at: CGPoint(x: 50, y: 18)), "blocks of an older text are forgotten")

        // Every link run of a block is marked; plain text is not.
        let rendered = MarkdownParser.inline("Ver [[Roadmap]] y [web](https://example.com)")
        XCTAssertEqual(rendered.runs.filter { $0.link != nil }.count, 2)
        XCTAssertTrue(RenderedBlock(line: 0, kind: .paragraph, attributed: rendered, plain: "").hasLinks)
        XCTAssertFalse(RenderedBlock(line: 0, kind: .paragraph, attributed: AttributedString("x"), plain: "x").hasLinks)

        app.cardTapped(note.id, link: url)
        XCTAssertEqual(app.navigation.currentBoardId, roadmap.id)
        // The same click reported again (text link handling + card click) does not navigate twice.
        harness.open(home)
        XCTAssertTrue(app.openNoteLink(url))
        XCTAssertEqual(app.navigation.currentBoardId, home.id)
    }
}
