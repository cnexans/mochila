import LibretaCore
import XCTest

/// Library acceptance criteria on iPad (docs/SPEC.md CA1, CA10).
final class LibraryPadUITests: PadUITestCase {
    /// CA1: a notebook made with a chosen cover and paper appears in the library with that cover.
    func test_CA1_newNotebookWithCoverAndPaper() throws {
        launch()
        tap(AccessibilityID.libraryNew)
        tap(AccessibilityID.libraryNewNotebook)
        XCTAssertTrue(element(AccessibilityID.newNotebookSheet).waitForExistence(timeout: uiTimeout), "no new-notebook screen")
        tap(AccessibilityID.cover("classic-blue"))
        tap(AccessibilityID.template("dots"))
        tap(AccessibilityID.paperColor("yellow"))
        let title = element(AccessibilityID.newNotebookTitle)
        XCTAssertTrue(title.waitForExistence(timeout: uiTimeout))
        title.tap()
        title.typeText("Fisica 2")
        tap(AccessibilityID.newNotebookCreate)
        XCTAssertTrue(page(1).waitForExistence(timeout: 30), "the new notebook did not open")

        let notebooks = try store.notebooks()
        let nb = try XCTUnwrap(notebooks.first, "stored").notebook
        XCTAssertEqual(notebooks.count, 1)
        XCTAssertEqual(nb.title, "Fisica 2")
        XCTAssertEqual(nb.cover.design, .classicBlue)
        XCTAssertEqual(nb.defaultPaper.template, .dots)
        XCTAssertEqual(nb.defaultPaper.color, .yellow)
        XCTAssertEqual(try store.pages(notebookId: nb.id).first?.paper.template, .dots)

        tap(AccessibilityID.editorBack)
        let cover = element(AccessibilityID.notebookCover(nb.id))
        XCTAssertTrue(cover.waitForExistence(timeout: uiTimeout), "the notebook is not in the library")
        XCTAssertTrue((cover.value as? String ?? "").hasPrefix("classic-blue|"), "cover: \(String(describing: cover.value))")
    }

    /// CA10: a `.libreta` made on the Mac (the CLI's in `make e2e-ipad`) imports identically, and the iPad's own
    /// export of it is identical too.
    func test_CA10_libretaFromTheMacImportsAndExportsIdentically() throws {
        let source = try macArchive()
        let original = try Data(contentsOf: source)
        launch(open: [source])
        tap(AccessibilityID.libraryNew)
        tap(AccessibilityID.libraryImportLibreta)
        XCTAssertTrue(waitUntil(timeout: 20) { ((try? self.store.notebooks()) ?? []).count == 1 }, "not imported")
        let nb = try XCTUnwrap(try store.notebooks().first).notebook
        XCTAssertNil(try ArchiveCanonical.difference(original, try store.exportNotebook(nb.id)), "imported identically")

        // Open it and export it from the editor (the share sheet saves to the test directory).
        openNotebookId = nb.id
        tap(AccessibilityID.notebook(nb.id))
        XCTAssertTrue(page(1).waitForExistence(timeout: 30), "the imported notebook did not open")
        tap(AccessibilityID.editorExport)
        tapButton("Exportar libreta (.libreta)…")
        let file = exports.appendingPathComponent("\(nb.title).libreta")
        XCTAssertTrue(waitUntil(timeout: 20) { FileManager.default.fileExists(atPath: file.path) }, "no .libreta exported")
        XCTAssertNil(try ArchiveCanonical.difference(original, try Data(contentsOf: file)), "exported identically")
        if let dir = ca10Dir {
            try? FileManager.default.copyItem(at: file, to: dir.appendingPathComponent("pad-ui.libreta"))
        }
    }

    private var ca10Dir: URL? {
        ProcessInfo.processInfo.environment["LIBRETA_CA10_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
    }

    /// The CLI's `mac.libreta` (make e2e-ipad), else one made here with another library (strokes, text, image).
    private func macArchive() throws -> URL {
        if let dir = ca10Dir {
            let mac = dir.appendingPathComponent("mac.libreta")
            if FileManager.default.fileExists(atPath: mac.path) {
                let copy = files.appendingPathComponent("CA10 Mac.libreta")
                try FileManager.default.copyItem(at: mac, to: copy)
                return copy
            }
        }
        let other = try LibretaStore(location: LibraryLocation(root: root.appendingPathComponent("other")))
        let nb = try other.createNotebook(title: "CA10 Mac", cover: CoverSpec(design: .classicRed), paper: .default)
        let page = try other.pages(notebookId: nb.id)[0].id
        let points = (0...20).map { StrokePoint(x: 60 + Double($0) * 10, y: 90, pressure: 0.2 + Double($0) / 40, tilt: 20, time: Double($0) * 8) }
        _ = try other.addElements([.stroke(StrokeStyle(tool: .fountain, color: "#2B59C3FF", width: 2), points: points),
                                   .text(TextData(frame: Rect(x: 60, y: 200, w: 300, h: 40), markdown: "**Hola**"))], pageId: page)
        let asset = try other.importImage(data: Data(contentsOf: try writePNG("foto.png", width: 120, height: 90)))
        _ = try other.addElements([.image(ImageData(frame: Rect(x: 240, y: 360, w: 120, h: 90), assetId: asset.id))], pageId: page)
        let url = files.appendingPathComponent("CA10 Mac.libreta")
        try other.exportNotebook(nb.id).write(to: url)
        return url
    }
}
