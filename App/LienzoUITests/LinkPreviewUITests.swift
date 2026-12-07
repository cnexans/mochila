import AppKit
import LienzoCore
import XCTest

/// CA19 on macOS: pasting a link shows image + title automatically, and the preview still shows
/// offline in another library that imported the board's `.lienzo` archive.
///
/// No live network: the app is launched with `LIENZO_HTTP_FIXTURES` pointing at the recorded
/// GitHub page of the conformance corpus (`conformance/http/github`), which LienzoCore's
/// `LinkPreviewer` replays (`FixtureTransport`). The runner only passes the path; the
/// (non-sandboxed) app reads the files.
final class LinkPreviewUITests: LienzoUITestCase {
    /// `conformance/http/<name>` of this repository.
    private static func fixtures(_ name: String) -> String {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("conformance/http/\(name)", isDirectory: true).path
    }

    private static let url = "https://github.com/apple/swift-argument-parser"
    private static let title = "GitHub - apple/swift-argument-parser: Straightforward, type-safe argument parsing for Swift"

    func test_CA19_pastedLinkShowsImageAndTitleAndStaysOfflineAfterALienzoImport() throws {
        let board = try library.makeBoard("Lecturas")
        let note = try library.makeNote(board.id, "Para leer", at: (0, 0))
        app.launchEnvironment["LIENZO_HTTP_FIXTURES"] = Self.fixtures("github")
        launchApp()
        XCTAssertTrue(card(note.id).waitForExistence(timeout: uiTimeout))

        setPasteboard(strings: [Self.url])
        pasteOnCanvas()
        guard let link = library.waitForNewItems(on: board.id, kind: .link, count: 1, excluding: [note.id])?.first else {
            return XCTFail("pasting the URL did not create a link card")
        }
        XCTAssertTrue(card(link.id).waitForExistence(timeout: uiTimeout), "the link card is not on the canvas")

        // The preview lands in the card's batch: title, stored image, site.
        let filled = library.wait(timeout: 15) { () -> Item? in
            let item = try? self.library.store.item(link.id)
            return item?.content.imageAssetId != nil && item?.content.title != nil ? item : nil
        }
        let item = try XCTUnwrap(filled, "the preview was not written")
        XCTAssertEqual(item.content.title, Self.title)
        XCTAssertEqual(item.content.siteName, "GitHub")
        let batches = Set(((try? library.store.changes(since: 0, limit: 1000)) ?? []).filter { $0.entityId == link.id }.map(\.batchId))
        XCTAssertEqual(batches.count, 1, "card and preview must be one undo step")

        // On screen: the image (drawn from the asset store) and the title.
        let image = element(AccessibilityID.cardPreviewImage(link.id))
        XCTAssertTrue(image.waitForExistence(timeout: uiTimeout), "the preview image is not drawn")
        XCTAssertGreaterThan(image.frame.width, 100)
        XCTAssertTrue(card(link.id).frame.contains(CGPoint(x: image.frame.midX, y: image.frame.midY)), "the image is not inside the card")
        let titleText = element(AccessibilityID.cardTitle(link.id))
        XCTAssertTrue(titleText.waitForExistence(timeout: uiTimeout))
        XCTAssertTrue(waitUntil(timeout: uiTimeout) { self.axText(titleText) == Self.title }, "title shown: \(axText(titleText))")
        XCTAssertFalse(element(AccessibilityID.cardPreviewLoading(link.id)).exists, "the card still shows the loading state")

        // Offline in another library: the board's `.lienzo` archive brings the stored image along.
        let archive = try library.store.exportArchive(boardId: board.id).encoded()
        app.terminate()
        let first = library!
        library = try SharedLibrary()
        first.remove()
        let imported = try library.store.write(actor: Actor.user, intent: "Importar") {
            try $0.importArchive(try LienzoArchive.decode(archive), parentId: nil)
        }.value
        let importedLink = try XCTUnwrap(library.items(on: imported.rootBoardId).first { $0.kind == .link })
        XCTAssertNotNil(importedLink.content.imageAssetId)

        app = XCUIApplication()
        launchApp(network: false)   // LIENZO_NO_NETWORK=1 and no fixtures: nothing can be downloaded
        openBoardFromSidebar(imported.rootBoardId)
        XCTAssertTrue(card(importedLink.id).waitForExistence(timeout: uiTimeout))
        XCTAssertTrue(element(AccessibilityID.cardPreviewImage(importedLink.id)).waitForExistence(timeout: uiTimeout),
                      "the imported preview image does not show offline")
        let importedTitle = element(AccessibilityID.cardTitle(importedLink.id))
        XCTAssertTrue(importedTitle.waitForExistence(timeout: uiTimeout))
        XCTAssertEqual(axText(importedTitle), Self.title)
    }

    /// The hand-made cases of the corpus (`conformance/http/crafted`): a PDF served as a download shows its
    /// first page and the document's title; a page whose only image is an SVG shows its site icon instead.
    func test_CA19_pdfLinkShowsItsFirstPageAndAPageWithoutImageShowsItsSiteIcon() throws {
        let board = try library.makeBoard("Material")
        let note = try library.makeNote(board.id, "Referencias", at: (0, 0))
        app.launchEnvironment["LIENZO_HTTP_FIXTURES"] = Self.fixtures("crafted")
        launchApp()
        XCTAssertTrue(card(note.id).waitForExistence(timeout: uiTimeout))

        // PDF: rendered first page as the preview image, title from the document information.
        setPasteboard(strings: ["https://crafted.test/descarga?id=7"])
        pasteOnCanvas()
        guard let pdf = library.waitForNewItems(on: board.id, kind: .link, count: 1, excluding: [note.id])?.first else {
            return XCTFail("pasting the PDF URL did not create a link card")
        }
        let pdfItem = try XCTUnwrap(library.wait(timeout: 15) { () -> Item? in
            let item = try? self.library.store.item(pdf.id)
            return item?.content.imageAssetId != nil && item?.content.title != nil ? item : nil
        }, "the PDF preview was not written")
        XCTAssertEqual(pdfItem.content.title, "Guía de diseño")
        XCTAssertEqual(pdfItem.content.contentType, "application/pdf")
        let page = element(AccessibilityID.cardPreviewImage(pdf.id))
        XCTAssertTrue(page.waitForExistence(timeout: uiTimeout), "the PDF's first page is not drawn")
        XCTAssertTrue(card(pdf.id).frame.contains(CGPoint(x: page.frame.midX, y: page.frame.midY)))
        let pdfTitle = element(AccessibilityID.cardTitle(pdf.id))
        XCTAssertTrue(waitUntil(timeout: uiTimeout) { self.axText(pdfTitle) == "Guía de diseño" }, "title shown: \(axText(pdfTitle))")

        // SVG-only page: no preview image (SVG is refused), the site icon next to the title.
        setPasteboard(strings: ["https://crafted.test/svg-image"])
        pasteOnCanvas()
        guard let page2 = library.waitForNewItems(on: board.id, kind: .link, count: 1, excluding: [note.id, pdf.id])?.first else {
            return XCTFail("pasting the page URL did not create a link card")
        }
        let iconItem = try XCTUnwrap(library.wait(timeout: 15) { () -> Item? in
            let item = try? self.library.store.item(page2.id)
            return item?.content.iconAssetId != nil && item?.content.title != nil ? item : nil
        }, "the site icon was not written")
        XCTAssertNil(iconItem.content.imageAssetId)
        XCTAssertEqual(iconItem.content.title, "Diagrama \"vectorial\"")
        let icon = element(AccessibilityID.cardSiteIcon(page2.id))
        XCTAssertTrue(icon.waitForExistence(timeout: uiTimeout), "the site icon is not drawn")
        XCTAssertTrue(card(page2.id).frame.contains(CGPoint(x: icon.frame.midX, y: icon.frame.midY)), "the icon is not inside the card")
        XCTAssertFalse(element(AccessibilityID.cardPreviewImage(page2.id)).exists)
    }
}
