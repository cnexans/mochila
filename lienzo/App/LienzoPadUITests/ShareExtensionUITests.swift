import LienzoCore
import XCTest

/// CA14 (docs/SPEC-MOBILE.md): "Guardar en Lienzo" saves URLs, images and text from other apps to a
/// chosen board, and the app shows them.
///
/// - `test_CA14_sharedItemsAppearInTheOpenApp`: the runner plays the Share Extension: it builds the
///   `NSExtensionItem`s Safari / Photos send, runs the extension's handler (`ShareImporter`, the code
///   the extension runs) against the library the app has open, and the cards appear in the app
///   (live reload), in one undoable batch.
/// - `test_CA14_safariShareSheet`: the real flow: Safari's share sheet → "Lienzo" in the apps row
///   (iOS lists share extensions under their app's name) → the extension's board picker →
///   "Guardar" → the card is in the library the app recorded in the app group, and on screen. Safari
///   loads a page served by the runner on 127.0.0.1 (`LocalPageServer`: no internet needed). It is
///   the only test of the extension itself (its `NSExtensionContext`, board picker and app-group
///   library lookup), so when Safari, its share sheet or the extension cannot be reached it FAILS
///   with the reason; set `LIENZO_ALLOW_SHARE_SKIP=1` (`TEST_RUNNER_LIENZO_ALLOW_SHARE_SKIP=1` for
///   xcodebuild) to skip it instead on a simulator known to lack the share sheet.
final class ShareExtensionUITests: PadUITestCase {
    func test_CA14_sharedItemsAppearInTheOpenApp() async throws {
        let board = try makeBoard("Lecturas")
        let other = try makeBoard("Otro tablero")
        launch()
        openBoard(board)
        // The sidebar says the library is local to this iPad and that sync is off until enabled in
        // «Mis dispositivos».
        let footer = element(AccessibilityID.padSidebarLibraryFooter)
        XCTAssertTrue(footer.waitForExistence(timeout: uiTimeout), "sidebar footer missing")
        XCTAssertTrue(footer.label.contains("Biblioteca local de este iPad"), footer.label)
        XCTAssertTrue(footer.label.contains("Sincronización desactivada"), footer.label)

        let offline = LinkPreviewer(timeout: 1, isEnabled: false)
        // Share 1, from Safari: the page URL plus its title as text.
        let page = NSExtensionItem()
        page.attributedContentText = NSAttributedString(string: "Artículo sobre lienzos")
        page.attachments = [NSItemProvider(object: URL(string: "https://example.com/articulo")! as NSURL)]
        let pageContents = await ShareImporter.contents(from: [page])
        XCTAssertEqual(ShareImporter.summary(of: pageContents), "1 enlace")
        let shared = try await ShareImporter.save(pageContents, to: board.id, store: store, previewer: offline)

        // Share 2: a photo and a piece of selected text, together.
        let photo = NSItemProvider(item: Self.png as NSData, typeIdentifier: "public.png")
        photo.suggestedName = "foto.png"
        let selection = NSItemProvider(object: "Idea subrayada en el artículo" as NSString)
        let extra = NSExtensionItem()
        extra.attachments = [photo, selection]
        let extraContents = await ShareImporter.contents(from: [extra])
        XCTAssertEqual(ShareImporter.summary(of: extraContents), "1 imagen y 1 nota")
        let second = try await ShareImporter.save(extraContents, to: board.id, store: store, previewer: offline)
        let created = shared + second
        XCTAssertEqual(created.count, 3)

        // Live reload brings the cards; "Encajar" frames them all (off-screen cards are not drawn).
        XCTAssertTrue(waitUntil { self.card(created[0].id).exists })
        let fit = element(AccessibilityID.zoomFit)
        XCTAssertTrue(fit.isHittable)
        fit.tap()
        for item in created {
            XCTAssertTrue(card(item.id).waitForExistence(timeout: uiTimeout), "shared \(item.kind) not shown in the app")
        }
        let link = try XCTUnwrap(created.first { $0.kind == .link })
        XCTAssertEqual(card(link.id).label, "Artículo sobre lienzos")
        XCTAssertTrue(element(AccessibilityID.cardImage(try XCTUnwrap(created.first { $0.kind == .image }).id)).exists)
        XCTAssertTrue(items(other.id).isEmpty, "only the chosen board receives the cards")

        // Each share is one batch, listed in Actividad and undone as a whole with "Deshacer lote".
        tapToolbar(AccessibilityID.toolbarActivity)
        let batchId = try XCTUnwrap(try store.changes(since: 0).last { $0.entityId == second[0].id }?.batchId)
        let undo = element(AccessibilityID.activityUndoBatch(batchId))
        XCTAssertTrue(undo.waitForExistence(timeout: uiTimeout), "the shared batch is not in Actividad")
        undo.tap()
        for item in second { XCTAssertTrue(card(item.id).waitForNonExistence(timeout: uiTimeout)) }
        XCTAssertTrue(waitUntil { self.items(board.id).map(\.id) == [link.id] }, "the second share is undone as a whole")
    }

    func test_CA14_safariShareSheet() throws {
        let board = try makeBoard("Desde Safari")
        let page = try LocalPageServer(title: "Artículo local para compartir")
        try page.start()
        defer { page.stop() }
        launch() // records the library for the extension (app group)
        waitForCurrentBoard(board.id)

        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        safari.open(page.url)
        guard safari.wait(for: .runningForeground, timeout: 20) else { throw shareFlowUnavailable("Safari did not start") }
        let share = safari.buttons["ShareButton"]
        guard share.waitForExistence(timeout: 20) else { throw shareFlowUnavailable("Safari's share button is not reachable") }
        share.tap()

        // The apps row shows share extensions under their app's name ("Lienzo").
        let extensionButton = safari.cells.matching(NSPredicate(format: "label IN %@", ["Lienzo", "Guardar en Lienzo"])).firstMatch
        if !extensionButton.waitForExistence(timeout: 10) {
            let labels = safari.cells.allElementsBoundByIndex.prefix(30).map(\.label)
            throw shareFlowUnavailable("Lienzo is not listed in the share sheet of this simulator (\(labels))")
        }
        extensionButton.tap()

        let target = safari.descendants(matching: .any).matching(identifier: ShareAccessibilityID.board(board.id)).firstMatch
        guard target.waitForExistence(timeout: 15) else { throw shareFlowUnavailable("the extension's UI is not reachable from XCUITest") }
        target.tap()
        safari.descendants(matching: .any).matching(identifier: ShareAccessibilityID.save).firstMatch.tap()

        XCTAssertTrue(waitUntil(timeout: 20) { self.items(board.id).contains { $0.kind == .link } },
                      "the page was not saved to the board")
        app.activate()
        let link = try XCTUnwrap(items(board.id).first { $0.kind == .link })
        XCTAssertTrue(card(link.id).waitForExistence(timeout: uiTimeout))
        let saved = try XCTUnwrap(link.content.url.flatMap(URL.init(string:)))
        XCTAssertEqual(saved.host, "127.0.0.1")
        XCTAssertEqual(saved.port.map(UInt16.init), page.port)
        XCTAssertEqual(saved.path, page.path)
    }

    /// A step of the real share flow that cannot be reached. `make e2e-ipad` must prove CA14 with the
    /// extension itself, so this is a failure unless `LIENZO_ALLOW_SHARE_SKIP=1` asks for a skip.
    private func shareFlowUnavailable(_ reason: String) -> Error {
        if ProcessInfo.processInfo.environment["LIENZO_ALLOW_SHARE_SKIP"] == "1" {
            return XCTSkip(reason)
        }
        return ShareFlowUnavailable(description: "\(reason) (set LIENZO_ALLOW_SHARE_SKIP=1 to skip instead)")
    }

    private struct ShareFlowUnavailable: Error, CustomStringConvertible {
        let description: String
    }

    private static let png: Data = {
        // 2×2 opaque PNG.
        Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAFklEQVR4nGP8z8DwnwEIGBlhDEYGAEMzBP8D8f/9AAAAAElFTkSuQmCC")!
    }()
}
