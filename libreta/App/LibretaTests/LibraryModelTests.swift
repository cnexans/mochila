import LibretaCore
import XCTest

/// Library actions (docs/SPEC.md "Library").
@MainActor
final class LibraryModelTests: XCTestCase {
    var lib: TempLibrary!
    var model: LibraryModel!

    override func setUp() async throws {
        lib = try TempLibrary()
        model = LibraryModel(store: lib.store)
    }

    override func tearDown() async throws {
        model = nil
        lib = nil
    }

    func testCreateFavoriteAndSections() throws {
        let a = try XCTUnwrap(model.createNotebook(title: "Álgebra", cover: .default, paper: .default))
        _ = model.createNotebook(title: "Biología", cover: CoverSpec(design: .classicBlue), paper: .default)
        XCTAssertEqual(model.notebooks.count, 2)
        model.setFavorite(a.id, true)
        model.section = .favorites
        XCTAssertEqual(model.notebooks.map(\.notebook.id), [a.id])
        model.section = .all
        model.sort = .name
        XCTAssertEqual(model.notebooks.map(\.notebook.title), ["Álgebra", "Biología"])
    }

    func testFoldersNestingAndMove() throws {
        let f = try XCTUnwrap(model.createFolder(title: "Facultad"))
        let sub = try XCTUnwrap(model.createFolder(title: "Primer año", parentId: f.id))
        XCTAssertEqual(model.flatFolders.map(\.folder.title), ["Facultad", "Primer año"])
        XCTAssertEqual(model.flatFolders.last?.depth, 1)
        let nb = try XCTUnwrap(model.createNotebook(title: "Química", cover: .default, paper: .default))
        model.moveNotebook(nb.id, to: sub.id)
        model.section = .folder(sub.id)
        XCTAssertEqual(model.notebooks.map(\.notebook.id), [nb.id])
        XCTAssertEqual(model.currentFolderId, sub.id)
        model.section = .folder(f.id)
        XCTAssertEqual(model.subfolders.map(\.folder.id), [sub.id])
        XCTAssertEqual(model.subfolders.first?.count, 1)
    }

    func testTrashRestoreAndDeleteForever() throws {
        let nb = try XCTUnwrap(model.createNotebook(title: "Borrador", cover: .default, paper: .default))
        model.trashNotebook(nb.id)
        XCTAssertTrue(model.notebooks.isEmpty)
        XCTAssertEqual(model.trashCount, 1)
        model.section = .trash
        XCTAssertEqual(model.trash.notebooks.map(\.id), [nb.id])
        model.restoreNotebook(nb.id)
        XCTAssertEqual(model.trashCount, 0)
        model.trashNotebook(nb.id)
        model.deleteNotebookForever(nb.id)
        XCTAssertEqual(model.trashCount, 0)
        XCTAssertNil(try lib.store.notebook(nb.id))
    }

    func testSearchListsPageResults() throws {
        let m = try lib.editor(pages: 2)
        m.beginNewText(pageId: m.pages[1].id, at: Point(50, 50))
        m.commitText("Mitocondria")
        model.reload()
        model.searchText = "mitocondria"
        let deadline = Date().addingTimeInterval(3)
        while model.searchResults.isEmpty && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertTrue(model.searchResults.contains { $0.hit.pageNumber == 2 })
    }

    func testDuplicateExportImport() throws {
        let nb = try XCTUnwrap(model.createNotebook(title: "Física", cover: .default, paper: .default))
        model.duplicateNotebook(nb.id)
        XCTAssertEqual(model.notebooks.count, 2)
        let file = lib.root.appendingPathComponent("Física.libreta")
        try model.exportLibreta(nb.id, to: file)
        let imported = try XCTUnwrap(model.importFile(file), "streamed from the file")
        XCTAssertEqual(imported.title, "Física")
        XCTAssertEqual(model.notebooks.count, 3)
        let pdf = try model.exportPDF(nb.id)
        let fromPDF = try XCTUnwrap(model.importPDF(data: pdf, fileName: "Apuntes.pdf"))
        XCTAssertFalse(fromPDF.title.isEmpty, "titled from the PDF's metadata or the file name")
        XCTAssertEqual(try lib.store.pages(notebookId: fromPDF.id).count, 1)
        let broken = lib.root.appendingPathComponent("rota.libreta")
        try Data("no".utf8).write(to: broken)
        XCTAssertNil(model.importFile(broken))
        XCTAssertNotNil(model.message, "a broken file shows an error instead of crashing")
    }

    func testFileNames() {
        XCTAssertEqual(LibraryModel.fileName("Mi / libreta: 1", ext: "pdf"), "Mi - libreta- 1.pdf")
    }
}
