import LibretaCore
import XCTest

/// Library acceptance criteria (docs/SPEC.md CA1, CA13).
final class LibraryUITests: LibretaUITestCase {
    /// CA1: a notebook created with a chosen cover and paper appears in the library with that cover.
    func test_CA1_createNotebookWithCoverAndPaper() throws {
        launch()
        click(AccessibilityID.libraryNew)
        XCTAssertTrue(menuItem("Libreta…").waitForExistence(timeout: uiTimeout))
        menuItem("Libreta…").click()
        XCTAssertTrue(element(AccessibilityID.newNotebookSheet).waitForExistence(timeout: uiTimeout), "the sheet did not open")
        // Round 3: in the default window «Foto propia…» was squeezed to a 10 pt sliver and the cover tiles touched.
        let photo = element(AccessibilityID.newNotebookPhoto)
        XCTAssertGreaterThanOrEqual(photo.frame.width, 44, "«Foto propia…» is a usable button (\(photo.frame))")
        let geometric = element(AccessibilityID.cover("geometric")).frame
        let waves = element(AccessibilityID.cover("waves")).frame
        if abs(geometric.midY - waves.midY) < 4 {
            XCTAssertGreaterThanOrEqual(abs(waves.minX - geometric.maxX), 6, "cover tiles have a gap (\(geometric), \(waves))")
        }
        let title = element(AccessibilityID.newNotebookTitle)
        title.click()
        title.typeText("Química orgánica")
        click(AccessibilityID.cover("classic-red"))
        click(AccessibilityID.template("grid-5"))
        click(AccessibilityID.paperColor("yellow"))
        click(AccessibilityID.newNotebookCreate)
        // Creating opens the notebook.
        XCTAssertTrue(page(1).waitForExistence(timeout: 20), "the new notebook did not open")
        let nb = try XCTUnwrap(try library.store.notebooks(.all).first { $0.notebook.title == "Química orgánica" }?.notebook)
        XCTAssertEqual(nb.cover.design, .classicRed)
        XCTAssertEqual(nb.defaultPaper.template, .grid5)
        XCTAssertEqual(nb.defaultPaper.color, .yellow)
        XCTAssertEqual(try library.pages(nb.id).first?.paper.template, .grid5)
        click(AccessibilityID.editorBack)
        let cell = element(AccessibilityID.notebook(nb.id))
        XCTAssertTrue(cell.waitForExistence(timeout: uiTimeout), "the notebook is not in the library")
        XCTAssertTrue(axText(cell).contains("Química orgánica"))
    }

    /// CA13: folders, move, rename, duplicate, favorites, trash with restore, search over titles and text.
    func test_CA13_foldersMoveRenameDuplicateFavoritesTrashAndSearch() throws {
        let bio = try library.makeNotebook("Biología", pages: 2)
        try library.addText(bio.id, page: 2, "La mitocondria produce energía")
        let fis = try library.makeNotebook("Física")
        launch()

        // New folder.
        click(AccessibilityID.libraryNew)
        menuItem("Carpeta…").click()
        let field = element(AccessibilityID.promptField)
        XCTAssertTrue(field.waitForExistence(timeout: uiTimeout))
        field.typeText("Facultad")
        click(AccessibilityID.promptConfirm)
        XCTAssertTrue(waitUntil { (try? self.library.store.allFolders().contains { $0.title == "Facultad" }) == true }, "folder not created")
        let folder = try XCTUnwrap(try library.store.allFolders().first { $0.title == "Facultad" })

        // Rename.
        let fisCell = element(AccessibilityID.notebook(fis.id))
        XCTAssertTrue(fisCell.waitForExistence(timeout: uiTimeout))
        fisCell.rightClick()
        menuItem("Renombrar…").click()
        XCTAssertTrue(field.waitForExistence(timeout: uiTimeout))
        field.typeKey("a", modifierFlags: .command)
        field.typeText("Física II")
        click(AccessibilityID.promptConfirm)
        XCTAssertTrue(waitUntil { (try? self.library.store.notebook(fis.id))??.title == "Física II" }, "not renamed")

        // Duplicate.
        fisCell.rightClick()
        menuItem("Duplicar").click()
        XCTAssertTrue(waitUntil { ((try? self.library.store.notebooks(.all)) ?? []).count == 3 }, "not duplicated")

        // Favorite.
        fisCell.rightClick()
        menuItem("Añadir a Favoritas").click()
        XCTAssertTrue(waitUntil { (try? self.library.store.notebook(fis.id))??.favorite == true }, "not a favorite")
        click(AccessibilityID.sidebarFavorites)
        XCTAssertTrue(waitUntil { self.element(AccessibilityID.notebook(fis.id)).exists && !self.element(AccessibilityID.notebook(bio.id)).exists })
        click(AccessibilityID.sidebarAll)

        // Move into the folder.
        let bioCell = element(AccessibilityID.notebook(bio.id))
        XCTAssertTrue(bioCell.waitForExistence(timeout: uiTimeout))
        bioCell.rightClick()
        menuItem("Mover a…").click()
        click(AccessibilityID.moveTarget(folder.id))
        XCTAssertTrue(waitUntil { (try? self.library.store.notebook(bio.id))??.folderId == folder.id }, "not moved")
        click(AccessibilityID.sidebarFolder(folder.id))
        XCTAssertTrue(bioCell.waitForExistence(timeout: uiTimeout), "the folder does not show its notebook")

        // Trash and restore.
        bioCell.rightClick()
        menuItem("Eliminar").click()
        XCTAssertTrue(waitUntil { (try? self.library.store.notebook(bio.id))??.deletedAt != nil }, "not trashed")
        click(AccessibilityID.sidebarTrash)
        click(AccessibilityID.trashRestore(bio.id))
        XCTAssertTrue(waitUntil { (try? self.library.store.notebook(bio.id))??.deletedAt == nil }, "not restored")

        // Search typed text: the result opens the notebook at its page.
        click(AccessibilityID.sidebarAll)
        let search = element(AccessibilityID.librarySearch)
        search.click()
        search.typeText("mitocondria")
        let hit = element(AccessibilityID.searchHit(0))
        XCTAssertTrue(hit.waitForExistence(timeout: uiTimeout), "no search result")
        hit.click()
        let label = element(AccessibilityID.editorPageLabel)
        XCTAssertTrue(label.waitForExistence(timeout: 20))
        XCTAssertTrue(waitUntil { self.axText(label).hasPrefix("Página 2 de 2") }, "opened at «\(axText(label))», expected page 2")
    }

    /// Permanent deletions from the Papelera ask first (same wording as Android) and «Cancelar» keeps everything.
    func test_trashPermanentDeletionsAreConfirmed() throws {
        let a = try library.makeNotebook("Apuntes viejos")
        let b = try library.makeNotebook("Borrador")
        try library.store.trashNotebook(a.id)
        try library.store.trashNotebook(b.id)
        // Round 6: a trashed page says which page it was and when it goes (as Android).
        let c = try library.makeNotebook("Cálculo", pages: 3)
        let second = try library.store.pages(notebookId: c.id)[1]
        try library.store.deletePages([second.id])
        launch()
        click(AccessibilityID.sidebarTrash)
        let pageName = element(AccessibilityID.trashPageName(second.id))
        XCTAssertTrue(pageName.waitForExistence(timeout: uiTimeout), "no trashed page row")
        XCTAssertEqual(axText(pageName), "Página 2 de «Cálculo»")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "value == %@ OR label == %@", "Se elimina en 30 días",
                                                             "Se elimina en 30 días")).firstMatch.exists, "no purge date")
        click(AccessibilityID.trashRestore(second.id))
        XCTAssertTrue(waitUntil { ((try? self.library.store.page(second.id)) ?? nil)?.deletedAt == nil }, "not restored")

        func dialogButton(_ title: String) -> XCUIElement {
            let sheet = app.sheets.buttons[title]
            return sheet.waitForExistence(timeout: 3) ? sheet : app.dialogs.buttons[title]
        }

        // One notebook: cancel, then confirm.
        click(AccessibilityID.trashDelete(a.id))
        let cancel = dialogButton("Cancelar")
        XCTAssertTrue(cancel.waitForExistence(timeout: uiTimeout), "deleting forever did not ask")
        cancel.click()
        XCTAssertNotNil(try library.store.notebook(a.id), "«Cancelar» must keep the notebook")
        click(AccessibilityID.trashDelete(a.id))
        let confirm = dialogButton("Eliminar definitivamente")
        XCTAssertTrue(confirm.waitForExistence(timeout: uiTimeout))
        confirm.click()
        XCTAssertTrue(waitUntil { ((try? self.library.store.notebook(a.id)) ?? nil) == nil }, "not deleted after confirming")
        XCTAssertNotNil(try library.store.notebook(b.id), "only the confirmed notebook goes")

        // «Vaciar Papelera» shows how much goes.
        click(AccessibilityID.trashEmpty)
        let empty = dialogButton("Vaciar Papelera")
        XCTAssertTrue(empty.waitForExistence(timeout: uiTimeout), "emptying the trash did not ask")
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", "1 elemento", "1 elemento"))
            .firstMatch.exists, "the dialog says how many items")
        empty.click()
        XCTAssertTrue(waitUntil { ((try? self.library.store.notebook(b.id)) ?? nil) == nil }, "the trash was not emptied")
    }

    /// «Recientes» lists the notebooks opened, latest first; «Ordenar» orders the grid by modification, creation or
    /// name (accent-insensitive).
    func test_recentsAndSortOptions() throws {
        let b = try library.makeNotebook("Botánica")
        Thread.sleep(forTimeInterval: 0.02)
        let a = try library.makeNotebook("álgebra")
        Thread.sleep(forTimeInterval: 0.02)
        let c = try library.makeNotebook("Cálculo")
        try library.store.markOpened(c.id)
        Thread.sleep(forTimeInterval: 0.02)
        try library.store.markOpened(b.id)
        launch()
        // Round 4: the sidebar's note is drawn on macOS. Sync is off until enabled in «Mis dispositivos»
        // («Biblioteca local de este dispositivo · Sincronización desactivada · se comparte con .libreta»).
        let footer = element(AccessibilityID.sidebarFooter)
        XCTAssertTrue(footer.waitForExistence(timeout: uiTimeout), "the sidebar footer is missing")
        XCTAssertTrue(axText(footer).contains("Sincronización desactivada"), axText(footer))
        XCTAssertGreaterThan(footer.frame.height, 10, "the footer is not drawn")

        /// The visible notebooks in reading order (rows, then left to right).
        func order() -> [String] {
            [a, b, c].map(\.id).compactMap { id -> (String, CGRect)? in
                let e = element(AccessibilityID.notebook(id))
                return e.exists ? (id, e.frame) : nil
            }
            .sorted { abs($0.1.minY - $1.1.minY) > 20 ? $0.1.minY < $1.1.minY : $0.1.minX < $1.1.minX }
            .map(\.0)
        }
        func sort(by title: String) {
            click(AccessibilityID.librarySort)
            let item = menuItem(title)
            XCTAssertTrue(item.waitForExistence(timeout: uiTimeout), "no «\(title)» in the sort menu")
            item.click()
        }
        XCTAssertTrue(element(AccessibilityID.notebook(c.id)).waitForExistence(timeout: uiTimeout))
        sort(by: "Nombre")
        XCTAssertTrue(waitUntil { order() == [a.id, b.id, c.id] }, "by name: \(order())")
        sort(by: "Creación")
        XCTAssertTrue(waitUntil { order() == [c.id, a.id, b.id] }, "by creation: \(order())")
        sort(by: "Modificación")
        XCTAssertTrue(waitUntil { order() == [c.id, a.id, b.id] }, "by modification (opening is not a change): \(order())")

        click(AccessibilityID.sidebarRecents)
        XCTAssertTrue(waitUntil { order() == [b.id, c.id] }, "Recientes: \(order())")
        XCTAssertFalse(element(AccessibilityID.notebook(a.id)).exists, "never opened: not in Recientes")
    }
}
