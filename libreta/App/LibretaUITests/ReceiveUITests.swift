import LibretaCore
import XCTest

/// LR7 on the Mac (docs/SPEC.md «Receiving notes from Lecturas»): a package Lecturas sends is opened with Libreta the
/// way `open -a Libreta <file>` / `NSWorkspace.open(_:withApplicationAt:)` does (LaunchServices hands the file to the
/// running app: `application(_:open:)`). The notebook «Notas — …» opens at the first appended page with the
/// confirmation banner; a later package appends to it while it is open.
final class ReceiveUITests: LibretaUITestCase {
    /// A package written the way Lecturas writes it (LibretaCore's sender API) into the shared temp directory.
    private func package(_ sender: LibretaStore, _ notebook: Notebook, sheets: Int, name: String) throws -> URL {
        var pages = try sender.pages(notebookId: notebook.id)
        while pages.count < sheets {
            let p = try sender.addPage(notebookId: notebook.id, at: .end)
            _ = try sender.addElements([.text(TextData(frame: Rect(x: 36, y: 36, w: 500, h: 60), markdown: "Hoja \(pages.count + 1)"))],
                                       pageId: p.id)
            pages = try sender.pages(notebookId: notebook.id)
        }
        let items = pages.prefix(sheets).map { ArchiveAppend.Item(pageId: $0.id, key: "sheet:\($0.id):0123456789abcdef") }
        let url = library.files.appendingPathComponent(name)
        try sender.exportPages(notebookId: notebook.id, pageIds: items.map(\.pageId),
                               append: ArchiveAppend(notebookKey: "lecturas-book:ui-test", title: "Notas — Óptica",
                                                     source: "Lecturas", items: Array(items)), to: url)
        return url
    }

    /// Height of `e` inside the window (0 when it is not there).
    private func heightOnScreen(_ e: XCUIElement) -> CGFloat {
        guard e.exists else { return 0 }
        let r = e.frame.intersection(app.windows.firstMatch.frame)
        return r.isNull ? 0 : r.height
    }

    /// Page `n` fills most of the canvas and page `n - 1` hardly shows: what the user sees, not only the toolbar's
    /// «Página n de N» (round 3: the label moved to the new page while the canvas stayed on the old one).
    private func canvasShows(page n: Int) -> Bool {
        let window = app.windows.firstMatch.frame.height
        return heightOnScreen(page(n)) > window * 0.35 && (n == 1 || heightOnScreen(page(n - 1)) < window * 0.25)
    }

    /// Thumbnail `n` is inside the visible part of the thumbnail column.
    private func sidebarShows(thumbnail n: Int) -> Bool {
        let t = element(AccessibilityID.thumbnail(n)), column = element(AccessibilityID.thumbnails)
        guard t.exists, column.exists else { return false }
        return column.frame.contains(CGPoint(x: t.frame.midX, y: t.frame.midY))
    }

    func testPackageFromLecturasOpensAtTheNewPagesWithABanner() throws {
        let sender = try LibretaStore(location: LibraryLocation(root: library.root.appendingPathComponent("sender")))
        let notes = try sender.createNotebook(title: "Notas — Óptica")
        _ = try sender.addElements([.text(TextData(frame: Rect(x: 36, y: 36, w: 500, h: 60), markdown: "Hoja 1"))],
                                   pageId: try sender.pages(notebookId: notes.id)[0].id)
        launch()

        // First package: «Notas — Óptica» is created and opens at its first page.
        app.open(try package(sender, notes, sheets: 10, name: "Notas — Óptica.libreta"))
        let banner = element(AccessibilityID.noticeBanner)
        XCTAssertTrue(banner.waitForExistence(timeout: 20), "no confirmation banner")
        XCTAssertTrue(axText(banner).contains("Se creó «Notas — Óptica» con 10 páginas de Lecturas"), axText(banner))
        XCTAssertTrue(waitUntil { self.axText(self.element(AccessibilityID.editorTitle)) == "Notas — Óptica" })
        XCTAssertTrue(waitUntil { self.axText(self.element(AccessibilityID.editorPageLabel)).hasPrefix("Página 1 de 10") },
                      axText(element(AccessibilityID.editorPageLabel)))
        XCTAssertTrue(waitUntil { self.canvasShows(page: 1) }, "page 1 is not on the canvas")

        // A later package while the notebook is open: the editor reloads at the first new page, and the canvas and the
        // thumbnail column show it.
        app.open(try package(sender, notes, sheets: 11, name: "Notas — Óptica (2).libreta"))
        XCTAssertTrue(waitUntil(timeout: 20) { self.axText(self.element(AccessibilityID.noticeBanner)).contains("Se agregó 1 página de Lecturas") },
                      axText(element(AccessibilityID.noticeBanner)))
        XCTAssertTrue(waitUntil { self.axText(self.element(AccessibilityID.editorPageLabel)).hasPrefix("Página 11 de 11") },
                      axText(element(AccessibilityID.editorPageLabel)))
        XCTAssertTrue(waitUntil { self.canvasShows(page: 11) },
                      "the canvas does not show the received page (page 11: \(heightOnScreen(page(11))) pt, page 10: \(heightOnScreen(page(10))) pt)")
        XCTAssertTrue(waitUntil { self.sidebarShows(thumbnail: 11) }, "thumbnail 11 is not in view")
        // And it stays there (nothing scrolls the canvas back afterwards).
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        XCTAssertTrue(canvasShows(page: 11), "the canvas left page 11: \(axText(element(AccessibilityID.editorPageLabel)))")

        // From the library (a new launch: `open(_:)` hands files over without bringing the app forward, so the test
        // does not click after it), the next package opens the notebook at its new page with its thumbnail in view.
        relaunch()
        app.open(try package(sender, notes, sheets: 12, name: "Notas — Óptica (3).libreta"))
        XCTAssertTrue(waitUntil(timeout: 20) { self.axText(self.element(AccessibilityID.editorPageLabel)).hasPrefix("Página 12 de 12") },
                      axText(element(AccessibilityID.editorPageLabel)))
        XCTAssertTrue(waitUntil { self.canvasShows(page: 12) }, "the canvas does not show page 12")
        XCTAssertTrue(waitUntil { self.sidebarShows(thumbnail: 12) }, "thumbnail 12 is not in view")

        XCTAssertEqual(try library.store.notebookLinks().count, 1)
        XCTAssertEqual(try library.store.notebooks(.all).count, 1)
    }
}
