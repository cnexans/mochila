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
        launch()
        click(AccessibilityID.sidebarTrash)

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
}
