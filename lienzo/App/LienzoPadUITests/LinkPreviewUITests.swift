import LienzoCore
import XCTest

/// CA19 on the iPad: a link added from the toolbar ("Enlace", the sheet also offers Pegar) appears at
/// once and shows image + title automatically; the board's `.lienzo` archive opened in another,
/// offline library still shows the stored image.
///
/// No live network: the app runs with `LIENZO_HTTP_FIXTURES` = the recorded GitHub page of the
/// conformance corpus (`conformance/http/github`), replayed by LienzoCore's `FixtureTransport`; the
/// simulator shares the Mac's file system, so the app reads the repository's files directly.
final class LinkPreviewUITests: PadUITestCase {
    private static let fixtures = corpus("github")
    /// `conformance/http/<name>` of this repository.
    private static func corpus(_ name: String) -> String {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("conformance/http/\(name)", isDirectory: true).path
    }
    private static let url = "https://github.com/apple/swift-argument-parser"
    private static let title = "GitHub - apple/swift-argument-parser: Straightforward, type-safe argument parsing for Swift"

    private func text(of element: XCUIElement) -> String {
        element.label.isEmpty ? (element.value as? String ?? "") : element.label
    }

    func test_CA19_addedLinkShowsImageAndTitleAndStaysOfflineAfterALienzoImport() throws {
        let board = try makeBoard("Lecturas")
        app.launchEnvironment["LIENZO_HTTP_FIXTURES"] = Self.fixtures
        launch()
        waitForCurrentBoard(board.id)

        tapToolbar(AccessibilityID.toolbarNewLink)
        let field = element(AccessibilityID.urlSheetField)
        XCTAssertTrue(field.waitForExistence(timeout: uiTimeout), "the link sheet did not open")
        field.tap()
        field.typeText(Self.url)
        element(AccessibilityID.urlSheetConfirm).tap()

        var link: Item?
        XCTAssertTrue(waitUntil(timeout: uiTimeout) {
            link = self.items(board.id).first { $0.kind == .link }
            return link != nil
        }, "no link card was created")
        let id = try XCTUnwrap(link).id
        XCTAssertTrue(card(id).waitForExistence(timeout: uiTimeout), "the link card is not on the canvas")

        var filled: Item?
        XCTAssertTrue(waitUntil(timeout: 20) {
            filled = try? self.store.item(id)
            return filled?.content.imageAssetId != nil && filled?.content.title != nil
        }, "the preview was not written")
        XCTAssertEqual(filled?.content.title, Self.title)
        XCTAssertEqual(filled?.content.siteName, "GitHub")

        let image = element(AccessibilityID.cardPreviewImage(id))
        XCTAssertTrue(image.waitForExistence(timeout: uiTimeout), "the preview image is not drawn")
        XCTAssertGreaterThan(image.frame.width, 100)
        let titleText = element(AccessibilityID.cardTitle(id))
        XCTAssertTrue(titleText.waitForExistence(timeout: uiTimeout))
        XCTAssertTrue(waitUntil { self.text(of: titleText) == Self.title }, "title shown: \(text(of: titleText))")

        // Another library, offline (no fixtures, LIENZO_NO_NETWORK=1): open the board's `.lienzo` file.
        let archive = try store.exportArchive(boardId: board.id).encoded()
        let file = root.appendingPathComponent("Lecturas.lienzo")
        try archive.write(to: file)
        app.terminate()
        let otherHome = root.appendingPathComponent("library-offline", isDirectory: true)
        let other = try LienzoStore(location: LibraryLocation(root: otherHome))
        let host = try other.write(actor: Actor.user) { try $0.createBoard(title: "Recibidos") }.value.board
        app.launchEnvironment["LIENZO_HOME"] = otherHome.path
        app.launchEnvironment["LIENZO_HTTP_FIXTURES"] = nil
        launch()
        waitForCurrentBoard(host.id)

        XCUIDevice.shared.system.open(file)
        var ref: Item?
        XCTAssertTrue(waitUntil(timeout: 20) {
            ref = ((try? other.items(in: host.id)) ?? []).first { $0.kind == .ref }
            return ref != nil
        }, "the archive was not imported")
        let refCard = card(try XCTUnwrap(ref).id)
        XCTAssertTrue(refCard.waitForExistence(timeout: uiTimeout))
        refCard.doubleTap()
        let rootId = try XCTUnwrap(ref?.content.linkedBoardId)
        waitForCurrentBoard(rootId)
        let importedLink = try XCTUnwrap((try other.items(in: rootId)).first { $0.kind == .link })
        XCTAssertEqual(importedLink.content.imageAssetId, filled?.content.imageAssetId)
        XCTAssertTrue(element(AccessibilityID.cardPreviewImage(importedLink.id)).waitForExistence(timeout: uiTimeout),
                      "the imported preview image does not show offline")
        XCTAssertEqual(text(of: element(AccessibilityID.cardTitle(importedLink.id))), Self.title)
    }

    /// Adds a link from the toolbar's "Enlace" sheet and returns the new card's id.
    private func addLink(_ url: String, on board: Board, excluding: Set<String>) throws -> String {
        tapToolbar(AccessibilityID.toolbarNewLink)
        let field = element(AccessibilityID.urlSheetField)
        XCTAssertTrue(field.waitForExistence(timeout: uiTimeout), "the link sheet did not open")
        field.tap()
        field.typeText(url)
        element(AccessibilityID.urlSheetConfirm).tap()
        var link: Item?
        XCTAssertTrue(waitUntil(timeout: uiTimeout) {
            link = self.items(board.id).first { $0.kind == .link && !excluding.contains($0.id) }
            return link != nil
        }, "no link card was created for \(url)")
        return try XCTUnwrap(link).id
    }

    /// The hand-made cases of the corpus (`conformance/http/crafted`): a PDF served as a download shows its
    /// first page and the document's title; a page whose only image is an SVG shows its site icon instead.
    func test_CA19_pdfLinkShowsItsFirstPageAndAPageWithoutImageShowsItsSiteIcon() throws {
        let board = try makeBoard("Material")
        app.launchEnvironment["LIENZO_HTTP_FIXTURES"] = Self.corpus("crafted")
        launch()
        waitForCurrentBoard(board.id)

        let pdf = try addLink("https://crafted.test/descarga?id=7", on: board, excluding: [])
        var pdfItem: Item?
        XCTAssertTrue(waitUntil(timeout: 20) {
            pdfItem = try? self.store.item(pdf)
            return pdfItem?.content.imageAssetId != nil && pdfItem?.content.title != nil
        }, "the PDF preview was not written")
        XCTAssertEqual(pdfItem?.content.title, "Guía de diseño")
        XCTAssertTrue(element(AccessibilityID.cardPreviewImage(pdf)).waitForExistence(timeout: uiTimeout), "the PDF's first page is not drawn")
        let pdfTitle = element(AccessibilityID.cardTitle(pdf))
        XCTAssertTrue(waitUntil { self.text(of: pdfTitle) == "Guía de diseño" }, "title shown: \(text(of: pdfTitle))")

        let page = try addLink("https://crafted.test/svg-image", on: board, excluding: [pdf])
        var pageItem: Item?
        XCTAssertTrue(waitUntil(timeout: 20) {
            pageItem = try? self.store.item(page)
            return pageItem?.content.iconAssetId != nil && pageItem?.content.title != nil
        }, "the site icon was not written")
        XCTAssertNil(pageItem?.content.imageAssetId)
        let icon = element(AccessibilityID.cardSiteIcon(page))
        XCTAssertTrue(icon.waitForExistence(timeout: uiTimeout), "the site icon is not drawn")
        XCTAssertTrue(card(page).frame.contains(CGPoint(x: icon.frame.midX, y: icon.frame.midY)), "the icon is not inside the card")
        XCTAssertFalse(element(AccessibilityID.cardPreviewImage(page)).exists)
    }
}
