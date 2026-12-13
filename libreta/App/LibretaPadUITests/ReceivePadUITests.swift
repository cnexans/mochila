import LibretaCore
import XCTest

/// LR7 on iPad (docs/SPEC.md «Receiving notes from Lecturas»): Lecturas' «Abrir en Libreta» delivers the package
/// through `onOpenURL` → `AppModel.open(urls:)` (simulated with `LIBRETA_UI_TEST_OPEN_URLS`, which calls exactly
/// that). The notebook «Notas — …» opens at the first appended page with the confirmation banner.
final class ReceivePadUITests: PadUITestCase {
    func testPackageFromLecturasOpensAtTheFirstNewPage() throws {
        // A notebook the user already has from an earlier send (2 sheets), plus a page they added.
        let sender = try LibretaStore(location: LibraryLocation(root: root.appendingPathComponent("sender")))
        let notes = try sender.createNotebook(title: "Notas — Óptica")
        var pages = try sender.pages(notebookId: notes.id)
        for n in 1...3 {
            let id = n == 1 ? pages[0].id : try sender.addPage(notebookId: notes.id, at: .end).id
            _ = try sender.addElements([.text(TextData(frame: Rect(x: 36, y: 36, w: 500, h: 60), markdown: "Hoja \(n)"))], pageId: id)
        }
        pages = try sender.pages(notebookId: notes.id)
        func package(_ count: Int, _ name: String) throws -> URL {
            let items = pages.prefix(count).map { ArchiveAppend.Item(pageId: $0.id, key: "sheet:\($0.id):0123456789abcdef") }
            let url = files.appendingPathComponent(name)
            try sender.exportPages(notebookId: notes.id, pageIds: items.map(\.pageId),
                                   append: ArchiveAppend(notebookKey: "lecturas-book:ui-test", title: "Notas — Óptica",
                                                         source: "Lecturas", items: Array(items)), to: url)
            return url
        }
        let received = try store.receiveArchive(fileURL: try package(2, "primero.libreta"))
        _ = try store.addPage(notebookId: received.notebook.id, at: .end)

        // «Enviar notas» again with a new sheet: it lands after the user's page and the editor shows it.
        app.launchEnvironment["LIBRETA_UI_TEST_OPEN_URLS"] = try package(3, "Notas — Óptica.libreta").path
        launch(waitFor: AccessibilityID.editorTitle)
        let banner = element(AccessibilityID.noticeBanner)
        XCTAssertTrue(banner.waitForExistence(timeout: 20), "no confirmation banner")
        XCTAssertTrue(axText(banner).contains("Se agregó 1 página de Lecturas a «Notas — Óptica»"), axText(banner))
        XCTAssertTrue(waitUntil { self.axText(self.element(AccessibilityID.editorTitle)) == "Notas — Óptica" },
                      axText(element(AccessibilityID.editorTitle)))
        XCTAssertTrue(waitUntil { self.axText(self.element(AccessibilityID.editorPageLabel)).hasPrefix("Página 4 de 4") },
                      axText(element(AccessibilityID.editorPageLabel)))
        // What the user sees, not only the label: page 4 fills the canvas, page 3 hardly shows.
        func onScreen(_ e: XCUIElement) -> CGFloat {
            guard e.exists else { return 0 }
            let r = e.frame.intersection(app.windows.firstMatch.frame)
            return r.isNull ? 0 : r.height
        }
        let window = app.windows.firstMatch.frame.height
        XCTAssertTrue(waitUntil { onScreen(self.page(4)) > window * 0.35 && onScreen(self.page(3)) < window * 0.25 },
                      "the canvas does not show page 4 (\(onScreen(page(4))) pt; page 3: \(onScreen(page(3))) pt)")
        XCTAssertEqual(try store.pages(notebookId: received.notebook.id).count, 4)
        XCTAssertEqual(try store.notebooks(.all).count, 1)
    }
}
