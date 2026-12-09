import LienzoCore
import XCTest

/// Inserting content on the canvas: ⌘V paste and Finder drops.
///
/// - CA2: pasting a YouTube URL creates a video card that plays inline.
/// - CA3: dropping 5 images from Finder creates 5 non-overlapping image cards.
/// - CA12: exporting a board to `.lienzo` and dropping it on another map imports it with its images
///   and leaves a reference card.
///
/// **Finder drops.** XCUITest cannot synthesize a drag session that originates in Finder (the drag
/// pasteboard with file promises / file URLs is created by Finder's process; `press(forDuration:
/// thenDragTo:)` only moves the pointer inside the app under test). The tests therefore put the same
/// file URLs on the general pasteboard — exactly what Finder writes on ⌘C — and press ⌘V on the canvas.
/// Paste and drop share the insertion pipeline: `AppModel.pasteFromClipboard` and
/// `AppModel.handleDrop(providers:at:)` both turn the files into `InsertPayload.file(URL)` and call
/// `AppModel.insert(_:at:splitLines:gesture:)`, which prepares the files (assets, `.lienzo` archives)
/// and writes all cards in ONE batch with the same placement rules. The drop entry point itself (the
/// canvas accepts Finder's `public.file-url` providers through `PasteboardReader.dropTypes`;
/// `handleDrop(providers:at:)` decodes them with `PasteboardReader.payloads(from: providers)`) is
/// covered by the app logic tests that call it with `NSItemProvider(object: fileURL as NSURL)`, as
/// Finder builds them: `ReviewRound2Tests.testDroppingFiveFinderImagesDecodesTheProvidersIntoFiveNonOverlappingCards`
/// (CA3) and `ReviewRound2Tests.testDroppingAFinderLienzoFileImportsTheBoardWithImagesAndLeavesAReference`
/// (CA12).
final class PasteAndDropUITests: LienzoUITestCase {
    // MARK: CA2

    func test_CA2_pastedYouTubeURLCreatesVideoCardThatPlaysInline() throws {
        let board = try library.makeBoard("Videos")
        let note = try library.makeNote(board.id, "Charlas para ver", at: (0, 0))
        launchApp()
        XCTAssertTrue(card(note.id).waitForExistence(timeout: uiTimeout))

        setPasteboard(strings: ["https://www.youtube.com/watch?v=dQw4w9WgXcQ"])
        pasteOnCanvas()

        guard let video = library.waitForNewItems(on: board.id, kind: .video, count: 1, excluding: [note.id])?.first else {
            return XCTFail("pasting the YouTube URL did not create a video card")
        }
        XCTAssertEqual(video.content.videoId, "dQw4w9WgXcQ")
        XCTAssertEqual(library.items(on: board.id).filter { $0.kind == .link }.count, 0, "a YouTube URL must not become a link card")
        let videoCard = card(video.id)
        XCTAssertTrue(videoCard.waitForExistence(timeout: uiTimeout))
        assertCardShowsKind(video.id, .video)

        let play = element(AccessibilityID.cardPlay(video.id))
        XCTAssertTrue(play.waitForExistence(timeout: uiTimeout), "the video card has no play button")
        play.click()

        // Inline player: a WKWebView (youtube-nocookie embed) laid over the card's thumbnail.
        let player = element(AccessibilityID.videoPlayer(video.id))
        XCTAssertTrue(player.waitForExistence(timeout: uiTimeout), "the inline player did not open")
        let web = element(AccessibilityID.videoPlayerWeb)
        XCTAssertTrue(web.waitForExistence(timeout: uiTimeout), "the inline player has no web view")
        XCTAssertTrue(videoCard.frame.intersects(player.frame), "the player must play inside the card, not in a window")
        XCTAssertGreaterThan(player.frame.width, 100)
        XCTAssertEqual(app.windows.count, 1, "playing inline must not open another window")

        // "Plays inline": the YouTube player reports playback (IFrame API onStateChange = PLAYING), and the
        // "cannot play here" fallback is not drawn. The page needs the network (youtube.com / youtube-nocookie.com).
        let state = element(AccessibilityID.videoPlayerState)
        XCTAssertTrue(state.waitForExistence(timeout: uiTimeout), "the player state probe is missing")
        var lastState = ""
        let playing = waitUntil(timeout: 30) {
            lastState = self.axText(state)
            return lastState == "playing" || lastState.hasPrefix("error:")
        }
        XCTAssertTrue(playing && lastState == "playing",
                      "the inline player did not start playing (state: \(lastState.isEmpty ? "?" : lastState); error:-1 = "
                          + "YouTube unreachable, error:101/150/152/153 = embedding refused)")
        XCTAssertFalse(element(AccessibilityID.videoPlayerFallback).exists, "the player shows its fallback instead of the video")
        XCTAssertEqual(app.windows.count, 1, "playing must not open another window")

        // Closing the player brings back the thumbnail with its play button.
        player.hover()
        let close = element(AccessibilityID.videoPlayerClose)
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.click()
        XCTAssertTrue(waitForDisappearance(player, timeout: 5))
        XCTAssertTrue(play.waitForExistence(timeout: 5))
    }

    // MARK: CA3

    func test_CA3_droppingFiveImagesFromFinderCreatesFiveNonOverlappingImageCards() throws {
        let board = try library.makeBoard("Moodboard")
        let note = try library.makeNote(board.id, "Referencias visuales", at: (0, 0))
        let colors: [(CGFloat, CGFloat, CGFloat)] = [(0.9, 0.3, 0.2), (0.2, 0.6, 0.9), (0.3, 0.8, 0.4), (0.9, 0.8, 0.2), (0.6, 0.3, 0.8)]
        let files = try colors.enumerated().map { index, rgb in
            // Different sizes and aspect ratios: placement must account for each card's height.
            try library.makePNG(named: "foto-\(index + 1).png", width: 400 + index * 60, height: 300 - index * 30, rgb: rgb)
        }
        launchApp()
        XCTAssertTrue(card(note.id).waitForExistence(timeout: uiTimeout))
        let batchesBefore = Set(((try? library.store.batches(limit: 100)) ?? []).map(\.id))

        // Finder ⌘C writes file URLs to the pasteboard; ⌘V runs the same insertion as a drop (see the
        // class documentation).
        setPasteboard(fileURLs: files)
        pasteOnCanvas()

        guard let images = library.waitForNewItems(on: board.id, kind: .image, count: 5, excluding: [note.id]) else {
            return XCTFail("5 image cards were not created")
        }
        XCTAssertEqual(images.count, 5)

        // Database: 5 distinct assets copied into the library, ONE batch, no overlapping frames.
        let assetIds = Set(images.compactMap(\.content.assetId))
        XCTAssertEqual(assetIds.count, 5)
        for id in assetIds {
            XCTAssertNotNil(try library.store.asset(id))
            XCTAssertTrue(FileManager.default.fileExists(atPath: library.store.location.assetURL(id).path))
        }
        let newBatches = ((try? library.store.batches(limit: 100)) ?? []).filter { !batchesBefore.contains($0.id) }
        XCTAssertEqual(newBatches.count, 1, "the 5 images must be inserted as one gesture / one batch")
        XCTAssertEqual(newBatches.first?.actor, Actor.user)
        let frames = Geometry.frames(of: library.items(on: board.id))
        let all = images.map(\.id)
        for (i, a) in all.enumerated() {
            for b in all[(i + 1)...] {
                if let fa = frames[a], let fb = frames[b] {
                    XCTAssertFalse(fa.intersects(fb), "cards \(a) and \(b) overlap in the board: \(fa) / \(fb)")
                }
            }
        }

        // Screen: 5 rendered images whose frames do not overlap. "Encajar todo" (⇧⌘0) first: cards
        // outside the viewport are culled and have no accessibility element.
        app.typeKey("0", modifierFlags: [.command, .shift])
        let imageElements = images.map { element(AccessibilityID.cardImage($0.id)) }
        for (image, element) in zip(images, imageElements) {
            XCTAssertTrue(element.waitForExistence(timeout: uiTimeout), "image \(image.id) is not rendered")
        }
        for i in 0..<imageElements.count {
            for j in (i + 1)..<imageElements.count {
                XCTAssertFalse(Self.overlap(imageElements[i].frame, imageElements[j].frame),
                               "image cards \(images[i].id) and \(images[j].id) overlap on screen")
            }
        }
    }

    // MARK: CA12

    /// Full round trip in the app: Archivo ▸ Exportar tablero ▸ Archivo Lienzo… (save panel), then the
    /// exported file dropped (pasted, see class documentation) on another board.
    func test_CA12_exportBoardToLienzoFileAndDropItOnAnotherBoard() throws {
        let source = try makeTripBoard(in: library.store)
        let destination = try library.makeBoard("Destinos")   // sorts first → opened at launch
        let anchor = try library.makeNote(destination.id, "Viajes anteriores", at: (0, 0))
        launchApp()
        waitForCurrentBoard(destination.id)

        // Export the source board through the menu and the save panel.
        openBoardFromSidebar(source.board.id)
        let exportDirectory = library.files.appendingPathComponent("exports", isDirectory: true)
        try FileManager.default.createDirectory(at: exportDirectory, withIntermediateDirectories: true)
        let exported = exportDirectory.appendingPathComponent("Viaje a Lisboa.lienzo")
        exportCurrentBoardAsLienzo(to: exported)
        XCTAssertTrue(library.wait(timeout: 10) { FileManager.default.fileExists(atPath: exported.path) ? true : nil } == true,
                      "the .lienzo file was not written")
        let archive = try LienzoArchive.decode(try Data(contentsOf: exported))
        XCTAssertEqual(archive.boards.first { $0.id == archive.root }?.title, "Viaje a Lisboa")
        XCTAssertEqual(archive.assets.count, source.imageIds.count)
        XCTAssertTrue(archive.assets.allSatisfy { $0.data?.isEmpty == false }, "a .lienzo export embeds the image bytes")

        // Drop it on another map.
        openBoardFromSidebar(destination.id)
        XCTAssertTrue(card(anchor.id).waitForExistence(timeout: uiTimeout))
        try dropArchiveAndVerifyImport(exported, on: destination.id, anchor: anchor.id,
                                       expectedImages: source.imageIds.count, rootTitle: "Viaje a Lisboa")
    }

    /// A `.lienzo` file exported from another library (another Mac, `lienzo export --format lienzo`):
    /// its images are not in this library yet, so the import must copy them.
    func test_CA12_lienzoFileFromAnotherLibraryDroppedOnBoardImportsImagesAndLeavesRefCard() throws {
        let otherHome = library.root.appendingPathComponent("other-library", isDirectory: true)
        let other = try LienzoStore(home: otherHome)
        let source = try makeTripBoard(in: other)
        let archiveURL = library.files.appendingPathComponent("Viaje a Lisboa.lienzo")
        try other.export(boardId: source.board.id, format: .lienzo, withChildren: true).write(to: archiveURL)

        let destination = try library.makeBoard("Destinos")
        let anchor = try library.makeNote(destination.id, "Viajes anteriores", at: (0, 0))
        XCTAssertTrue(try library.store.assets().isEmpty, "the app's library starts without the images")
        launchApp()
        waitForCurrentBoard(destination.id)
        XCTAssertTrue(card(anchor.id).waitForExistence(timeout: uiTimeout))

        try dropArchiveAndVerifyImport(archiveURL, on: destination.id, anchor: anchor.id,
                                       expectedImages: source.imageIds.count, rootTitle: "Viaje a Lisboa")
    }

    // MARK: - CA12 helpers

    private struct TripBoard {
        var board: Board
        var imageIds: [String]
    }

    /// "Viaje a Lisboa": 2 images, a note connected to one of them and a sub-board.
    private func makeTripBoard(in store: LienzoStore) throws -> TripBoard {
        let red = try library.makePNG(named: "tranvia.png", width: 480, height: 320, rgb: (0.85, 0.2, 0.15))
        let blue = try library.makePNG(named: "rio.png", width: 360, height: 360, rgb: (0.15, 0.4, 0.85))
        let redAsset = try store.importAsset(fileURL: red)
        let blueAsset = try store.importAsset(fileURL: blue)
        return try store.write(actor: SharedLibrary.seedActor, intent: "seed") { w -> TripBoard in
            let board = try w.createBoard(title: "Viaje a Lisboa").board
            let a = try w.addImage(to: board.id, assetId: redAsset.id, title: "Tranvía 28", placement: .at(x: 0, y: 0))
            let b = try w.addImage(to: board.id, assetId: blueAsset.id, title: "Río Tajo", placement: .at(x: 320, y: 0))
            let note = try w.addNote(to: board.id, text: "Itinerario\n- Alfama\n- Belém", placement: .at(x: 0, y: 320))
            try w.connect(from: note.id, to: a.id, label: "día 1")
            _ = try w.createBoard(title: "Restaurantes", parentId: board.id, placement: .at(x: 320, y: 320))
            return TripBoard(board: board, imageIds: [a.id, b.id])
        }.value
    }

    /// Opens Archivo ▸ Exportar tablero ▸ Archivo Lienzo… and saves to `url` with the save panel.
    private func exportCurrentBoardAsLienzo(to url: URL) {
        openExportMenuItem(title: "Archivo Lienzo…")
        let panel = app.sheets.firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: uiTimeout), "the export save panel did not open")

        // Folder: ⇧⌘G ("Ir a la carpeta"), type the path, ↩.
        panel.typeKey("g", modifierFlags: [.command, .shift])
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        app.typeText(url.deletingLastPathComponent().path)
        app.typeKey(.return, modifierFlags: [])
        RunLoop.current.run(until: Date().addingTimeInterval(1))

        // File name.
        let nameField = panel.textFields["saveAsNameTextField"].exists ? panel.textFields["saveAsNameTextField"]
            : panel.textFields.firstMatch
        XCTAssertTrue(nameField.waitForExistence(timeout: 5), "the save panel has no name field")
        nameField.click()
        nameField.typeKey("a", modifierFlags: .command)
        nameField.typeText(url.lastPathComponent)

        let save = panel.buttons["Exportar"]
        XCTAssertTrue(save.waitForExistence(timeout: 5), "the save panel has no «Exportar» button")
        save.click()
        // macOS may ask to confirm the extension or replacing a file.
        for confirmation in ["Usar .lienzo", "Reemplazar"] {
            let button = app.sheets.buttons[confirmation]
            if button.waitForExistence(timeout: 1) { button.click() }
        }
        XCTAssertTrue(waitForDisappearance(panel, timeout: uiTimeout), "the save panel did not close")
    }

    /// Clicks a format of the "Exportar tablero" submenu (main menu, falling back to the File menu's
    /// English title on machines where the app runs in English).
    private func openExportMenuItem(title: String) {
        let fileMenu = ["Archivo", "File"].lazy.map { self.app.menuBars.menuBarItems[$0] }.first { $0.exists }
        guard let fileMenu else { return XCTFail("the File menu was not found") }
        fileMenu.click()
        let submenu = app.menuItems["Exportar tablero"]
        XCTAssertTrue(submenu.waitForExistence(timeout: 5), "«Exportar tablero» is missing from the File menu")
        submenu.hover()
        let item = app.menuItems[title]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "«\(title)» is missing from «Exportar tablero»")
        item.click()
    }

    /// Pastes the archive's file URL on the current board (`board`) and checks the import: new boards
    /// with new ids, images copied into the library and displayed, a ref card to the imported root on
    /// `board`, which opens the imported map.
    private func dropArchiveAndVerifyImport(_ archive: URL, on board: String, anchor: String,
                                            expectedImages: Int, rootTitle: String) throws {
        let boardsBefore = Set(((try? library.store.boards()) ?? []).map(\.id))
        setPasteboard(fileURLs: [archive])
        pasteOnCanvas()

        guard let refCard = library.waitForNewItems(on: board, kind: .ref, count: 1, excluding: [anchor], timeout: 15)?.first else {
            return XCTFail("dropping the .lienzo file left no reference card")
        }
        let importedRoot = try XCTUnwrap(refCard.content.linkedBoardId.flatMap { try library.store.board($0) })
        XCTAssertEqual(importedRoot.title, rootTitle)
        XCTAssertFalse(boardsBefore.contains(importedRoot.id), "the import must create new boards")
        XCTAssertNil(importedRoot.parentId, "an imported map becomes a root board")
        XCTAssertTrue(try library.store.children(of: importedRoot.id).contains { $0.title == "Restaurantes" },
                      "sub-boards are imported")

        let importedItems = library.items(on: importedRoot.id)
        let images = importedItems.filter { $0.kind == .image }
        XCTAssertEqual(images.count, expectedImages)
        for image in images {
            let assetId = try XCTUnwrap(image.content.assetId)
            XCTAssertNotNil(try library.store.asset(assetId), "asset \(assetId) is not in the library")
            XCTAssertTrue(FileManager.default.fileExists(atPath: library.store.location.assetURL(assetId).path))
        }
        XCTAssertEqual(try library.store.connections(in: importedRoot.id).count, 1, "connections are imported")

        // The ref card is on the canvas and opens the imported map, with its images rendered.
        let refElement = card(refCard.id)
        XCTAssertTrue(refElement.waitForExistence(timeout: uiTimeout), "the ref card is not on the canvas")
        assertCardShowsKind(refCard.id, .ref)
        refElement.doubleClick()
        waitForCurrentBoard(importedRoot.id)
        for image in images {
            XCTAssertTrue(element(AccessibilityID.cardImage(image.id)).waitForExistence(timeout: uiTimeout),
                          "imported image \(image.id) is not displayed")
        }
    }
}
