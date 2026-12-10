import ImageIO
import LibretaCore
import XCTest

/// Library details: the Papelera's confirmations, search thumbnails and the grid's cover slots.
@MainActor
final class LibraryChromeTests: XCTestCase {
    var lib: TempLibrary!

    override func setUp() async throws { lib = try TempLibrary() }
    override func tearDown() async throws { lib = nil }

    /// Finding: «Vaciar Papelera» and «Eliminar definitivamente» deleted at once, without asking (Android asks).
    /// Review round 5: on the Mac the new-notebook sheet does not focus «Título» when it opens: focused, macOS's
    /// AutoFill panel opened under it and covered the cover colors and «Foto propia…».
    func testNewNotebookSheetDoesNotFocusTheTitleOnTheMac() {
        XCTAssertFalse(NewNotebookView.focusesTitleOnAppear)
    }

    func testPermanentDeletionsAskWithAndroidsWording() throws {
        let empty = TrashConfirmation.emptyTrash(count: 3)
        XCTAssertEqual(empty.title, "Vaciar Papelera")
        XCTAssertEqual(empty.message, "Se eliminará para siempre todo lo que hay en la Papelera (3 elementos).")
        XCTAssertEqual(empty.button, "Vaciar Papelera")
        XCTAssertEqual(empty.action, .empty)
        XCTAssertTrue(TrashConfirmation.emptyTrash(count: 1).message.contains("(1 elemento)"))
        let nb = try XCTUnwrap(try? lib.store.createNotebook(title: "Física", paper: .default))
        let one = TrashConfirmation.notebook(nb)
        XCTAssertEqual(one.title, "¿Eliminar «Física» definitivamente?")
        XCTAssertEqual(one.action, .notebook(nb.id))
        XCTAssertEqual(one.button, "Eliminar definitivamente")
    }

    /// Finding: search result thumbnails were always A4-shaped.
    func testSearchThumbnailsTakeThePagesProportions() throws {
        let landscape = PaperSpec(template: .blank, color: .white, size: .letter, orientation: .landscape)
        let m = try lib.editor(paper: landscape)
        let page = m.pages[0]
        m.beginNewText(pageId: page.id, at: Point(40, 40))
        m.commitText("fotosíntesis")
        let model = LibraryModel(store: lib.store)
        model.searchText = "fotosíntesis"
        let hit = try XCTUnwrap(model.searchResults.first { $0.hit.pageId == page.id })
        XCTAssertEqual(hit.pageAspect, landscape.height / landscape.width, accuracy: 1e-9)
        XCTAssertLessThan(hit.pageAspect, 1, "a landscape page is wider than tall")
    }

    /// Finding: captions of the library grid did not line up when covers had different proportions.
    func testCoverSlotIsTheTallestCover() throws {
        let a4 = try lib.store.createNotebook(title: "A4", paper: PaperSpec(template: .blank, color: .white, size: .a4))
        let legal = try lib.store.createNotebook(title: "Oficio", paper: PaperSpec(template: .blank, color: .white, size: .legal))
        let summaries = try lib.store.notebooks(.all).filter { [a4.id, legal.id].contains($0.notebook.id) }
        let slot = NotebookCell.coverSlotHeight(summaries, width: 150)
        XCTAssertEqual(slot, 150 * 14 / 8.5, accuracy: 0.5, "the legal cover is the tallest")
        XCTAssertLessThan(NotebookCell.coverHeight(summaries.first { $0.notebook.id == a4.id }!, width: 150), slot)
    }

    /// Finding: the AppIcon set named a mac-64.png that did not exist (32 pt @2x showed a blank icon).
    func testEveryAppIconFileExistsWithItsPixelSize() throws {
        let set = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Libreta/Resources/Assets.xcassets/AppIcon.appiconset")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: set.appendingPathComponent("Contents.json"))) as! [String: Any]
        for image in json["images"] as! [[String: String]] {
            let name = try XCTUnwrap(image["filename"], "an icon slot without a file")
            let points = Double(image["size"]!.split(separator: "x")[0])!
            let scale = Double(image["scale"]!.dropLast())!
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(set.appendingPathComponent(name) as CFURL, nil), "\(name) is missing")
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            XCTAssertEqual(props?[kCGImagePropertyPixelWidth] as? Int, Int(points * scale), name)
        }
    }

    /// Findings: thumbnails could not be dropped after the last page, and there was no «Marcadas» filter.
    func testThumbnailsDropAtTheEndAndFilterBookmarks() throws {
        let m = try lib.editor(pages: 4)
        let ids = m.pages.map(\.id)
        m.dropPages([ids[0]], before: nil)
        XCTAssertEqual(m.pages.map(\.id), [ids[1], ids[2], ids[3], ids[0]], "dropped after the last page")
        m.selectedPageIds = [ids[1], ids[2]]
        m.dropPages([ids[2]], before: nil)
        XCTAssertEqual(m.pages.map(\.id), [ids[3], ids[0], ids[1], ids[2]], "the selected pages move together")
        m.dropPages([ids[3]], before: ids[2])
        XCTAssertEqual(m.pages.map(\.id), [ids[0], ids[1], ids[3], ids[2]])

        XCTAssertEqual(m.thumbnailPages.count, 4)
        m.toggleBookmark(ids[3])
        m.thumbnailsBookmarkedOnly = true
        XCTAssertEqual(m.thumbnailPages.map(\.page.id), [ids[3]])
        XCTAssertEqual(m.thumbnailPages.first?.index, 2, "the page keeps its number")
        m.thumbnailsBookmarkedOnly = false
        XCTAssertEqual(m.thumbnailPages.count, 4)
    }

    /// Round 3: the hints are worded per platform (the iPad's say «Tocá» and name the Apple Pencil).
    func testMacHintsSpeakOfClicksAndTheMouse() {
        XCTAssertTrue(ToolHints.text.hasPrefix("Hacé clic en la página"))
        XCTAssertTrue(ToolHints.handwriting.contains("mouse"))
        XCTAssertFalse(ToolHints.handwriting.contains("lápiz"), "«Lápiz» is a tool's name")
    }
}
