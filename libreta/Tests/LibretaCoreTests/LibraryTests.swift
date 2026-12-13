import XCTest
@_spi(Lecturas) @testable import LibretaCore

/// Folders, notebooks, trash, schema and durability basics.
final class LibraryTests: LibretaTestCase {
    func test_freshLibrary_schemaAndPragmas() throws {
        XCTAssertEqual(store.schemaVersion, LibretaVersion.schema)
        XCTAssertEqual(try store.db.queryOne("PRAGMA journal_mode")?.string("journal_mode"), "wal")
        XCTAssertEqual(try store.db.scalarInt("PRAGMA foreign_keys"), 1)
        XCTAssertEqual(try store.db.scalarInt("PRAGMA synchronous"), 2)
        try assertIntegrity()
        // Reopening does not migrate again; a newer schema is refused.
        _ = try reopen()
        try store.db.setUserVersion(99)
        XCTAssertThrowsError(try reopen()) { XCTAssertEqual(($0 as? LibretaError)?.code, .invalid) }
    }

    func test_libraryLocation_env() {
        let loc = LibraryLocation.resolve(environment: ["LIBRETA_HOME": "/tmp/x-libreta"])
        XCTAssertEqual(loc.root.path, "/tmp/x-libreta")
        XCTAssertEqual(loc.databaseURL.lastPathComponent, "libreta.sqlite")
        XCTAssertEqual(loc.assetURL("abcdef").path, "/tmp/x-libreta/assets/ab/abcdef")
        XCTAssertTrue(LibraryLocation.resolve(environment: [:]).root.path.hasSuffix("Application Support/Libreta"))
    }

    func test_createNotebook_defaultsAndFirstPage() throws {
        let n = try makeNotebook("  Física\nII ")
        XCTAssertEqual(n.title, "Física II")
        XCTAssertEqual(n.cover, .default)
        XCTAssertEqual(n.defaultPaper, .default)
        let pages = try store.pages(notebookId: n.id)
        XCTAssertEqual(pages.count, 1)
        XCTAssertEqual(pages[0].sortKey, "a0")
        XCTAssertEqual(pages[0].paper, .default)
        XCTAssertEqual(try store.createNotebook(title: "").title, "Sin título")
        XCTAssertThrowsError(try store.renameNotebook(n.id, title: "  ")) { XCTAssertEqual(($0 as? LibretaError)?.code, .invalid) }
        XCTAssertEqual(try store.renameNotebook(n.id, title: "Cálculo").title, "Cálculo")
        XCTAssertEqual(try store.search("calculo").first?.notebookId, n.id)
    }

    func test_folders_nestMoveCycle() throws {
        let a = try store.createFolder(title: "Universidad")
        let b = try store.createFolder(title: "Física", parentId: a.id)
        let c = try store.createFolder(title: "Mecánica", parentId: b.id)
        XCTAssertEqual(try store.folders(parentId: a.id).map(\.id), [b.id])
        XCTAssertThrowsError(try store.moveFolder(a.id, to: c.id)) { XCTAssertEqual(($0 as? LibretaError)?.code, .invalid) }
        XCTAssertThrowsError(try store.moveFolder(a.id, to: a.id))
        try store.moveFolder(c.id, to: nil)
        XCTAssertEqual(try store.folders(parentId: nil).map(\.id), [a.id, c.id])
        XCTAssertEqual(try store.renameFolder(b.id, title: "Física I").title, "Física I")
        XCTAssertThrowsError(try store.createFolder(title: "x", parentId: "nope")) { XCTAssertEqual(($0 as? LibretaError)?.code, .notFound) }
    }

    func test_notebookListing_filtersAndSorts() throws {
        let f = try store.createFolder(title: "F")
        let b = try makeNotebook("banana")
        let a = try makeNotebook("Árbol", folder: f.id)
        let c = try makeNotebook("cereza")
        try store.setFavorite(c.id, true)
        try store.addElement(try stroke(), pageId: try firstPage(b).id) // b modified last
        XCTAssertEqual(try store.notebooks(.all, sort: .modified).map(\.notebook.id), [b.id, c.id, a.id])
        XCTAssertEqual(try store.notebooks(.all, sort: .created).map(\.notebook.id), [c.id, a.id, b.id])
        XCTAssertEqual(try store.notebooks(.all, sort: .name).map(\.notebook.id), [a.id, b.id, c.id])
        XCTAssertEqual(try store.notebooks(.folder(f.id)).map(\.notebook.id), [a.id])
        XCTAssertEqual(try store.notebooks(.folder(nil), sort: .manual).map(\.notebook.id), [b.id, c.id])
        XCTAssertEqual(try store.notebooks(.favorites).map(\.notebook.id), [c.id])
        XCTAssertEqual(try store.notebooks(.recent(limit: 5)).count, 0)
        try store.markOpened(a.id, pageId: try firstPage(a).id)
        try store.markOpened(c.id)
        XCTAssertEqual(try store.notebooks(.recent(limit: 5)).map(\.notebook.id), [c.id, a.id])
        XCTAssertEqual(try store.requireNotebook(a.id).lastPageId, try firstPage(a).id)
        let summary = try store.notebooks(.all).first { $0.notebook.id == b.id }!
        XCTAssertEqual(summary.pageCount, 1)
        XCTAssertNotNil(summary.firstPage)
        try store.moveNotebook(a.id, to: nil)
        XCTAssertNil(try store.requireNotebook(a.id).folderId)
    }

    func test_coverAndDefaultPaper() throws {
        let n = try makeNotebook()
        try store.setCover(n.id, cover: CoverSpec(design: .waves, color: "#23395b", showTitle: false))
        XCTAssertEqual(try store.requireNotebook(n.id).cover, CoverSpec(design: .waves, color: "#23395B", showTitle: false))
        let photo = CoverSpec(design: .photo, imageAssetId: String(repeating: "a", count: 64))
        XCTAssertThrowsError(try store.setCover(n.id, cover: photo), "asset must exist")
        let asset = try store.importImage(data: TestImages.make(width: 20, height: 30))
        try store.setCover(n.id, cover: CoverSpec(design: .photo, imageAssetId: asset.id))
        let paper = PaperSpec(template: .dots, color: .black, size: .a5, orientation: .landscape)
        try store.setDefaultPaper(n.id, paper: paper)
        XCTAssertEqual(try store.addPage(notebookId: n.id).paper, paper)
    }

    func test_duplicateNotebook_deepCopy() throws {
        let n = try makeNotebook("Original")
        let p = try firstPage(n)
        try store.addElements([try stroke(), text("hola **mundo**")], pageId: p.id)
        let p2 = try store.addPage(notebookId: n.id)
        try store.setBookmarked(p2.id, true)
        try store.setPageText(p2.id, text: "texto del pdf")
        try store.setFavorite(n.id, true)
        let copy = try store.duplicateNotebook(n.id)
        XCTAssertEqual(copy.title, "Original (copia)")
        XCTAssertFalse(copy.favorite)
        XCTAssertGreaterThan(copy.sortKey, n.sortKey)
        let pages = try store.pages(notebookId: copy.id)
        XCTAssertEqual(pages.count, 2)
        XCTAssertTrue(pages[1].bookmarked)
        XCTAssertNotEqual(pages[0].id, p.id)
        let els = try store.elements(pageId: pages[0].id)
        XCTAssertEqual(els.map(\.content), try store.elements(pageId: p.id).map(\.content))
        XCTAssertEqual(Set(try store.search("mundo").map(\.notebookId)), [n.id, copy.id])
        XCTAssertEqual(Set(try store.search("pdf").map(\.notebookId)), [n.id, copy.id])
        try assertIntegrity()
    }

    func test_trash_folderCascadeRestoreAndPurge() throws {
        let f = try store.createFolder(title: "F")
        let g = try store.createFolder(title: "G", parentId: f.id)
        let n1 = try makeNotebook("uno", folder: f.id)
        let n2 = try makeNotebook("dos", folder: g.id)
        let n3 = try makeNotebook("tres", folder: g.id)
        try store.trashNotebook(n3.id) // trashed earlier on its own
        clock.advance(ms: 10)
        try store.trashFolder(f.id)
        XCTAssertEqual(try store.notebooks(.all).count, 0)
        let trash = try store.trash()
        XCTAssertEqual(trash.folders.map(\.id), [f.id], "the subtree comes back with its folder")
        XCTAssertEqual(trash.notebooks.map(\.id), [n3.id])
        XCTAssertTrue(try store.search("dos").isEmpty, "trashed notebooks are not searchable")
        try store.restoreFolder(f.id)
        XCTAssertEqual(Set(try store.notebooks(.all).map(\.notebook.id)), [n1.id, n2.id])
        XCTAssertNotNil(try store.requireNotebook(n3.id).deletedAt, "trashed on its own: stays in the trash")
        // A notebook restored out of a trashed folder goes to the root.
        try store.trashFolder(g.id)
        try store.restoreNotebook(n2.id)
        XCTAssertNil(try store.requireNotebook(n2.id).folderId)
        // Purge after 30 days.
        clock.advance(days: 29)
        XCTAssertEqual(try store.runMaintenance().purgedNotebooks, 0)
        clock.advance(days: 2)
        let report = try store.runMaintenance()
        XCTAssertEqual(report.purgedFolders, 1)
        XCTAssertNil(try store.folder(g.id))
        XCTAssertNil(try store.notebook(n3.id))
        XCTAssertNotNil(try store.notebook(n2.id))
        XCTAssertNotNil(try store.notebook(n1.id))
        try assertIntegrity()
    }

    func test_deleteForever_onlyFromTrash() throws {
        let n = try makeNotebook()
        XCTAssertThrowsError(try store.deleteNotebookForever(n.id)) { XCTAssertEqual(($0 as? LibretaError)?.code, .invalid) }
        try store.addElement(text("x"), pageId: try firstPage(n).id)
        try store.trashNotebook(n.id)
        try store.deleteNotebookForever(n.id)
        XCTAssertNil(try store.notebook(n.id))
        XCTAssertEqual(try store.db.scalarInt("SELECT COUNT(*) FROM elements"), 0)
        XCTAssertEqual(try store.db.scalarInt("SELECT COUNT(*) FROM search_docs"), 0)
        let f = try store.createFolder(title: "F")
        _ = try makeNotebook("in f", folder: f.id)
        try store.trashFolder(f.id)
        try store.deleteFolderForever(f.id)
        XCTAssertEqual(try store.db.scalarInt("SELECT COUNT(*) FROM notebooks"), 0)
        try assertIntegrity()
    }

    func test_cannotUseTrashedFolder() throws {
        let f = try store.createFolder(title: "F")
        try store.trashFolder(f.id)
        XCTAssertThrowsError(try makeNotebook("x", folder: f.id)) { XCTAssertEqual(($0 as? LibretaError)?.code, .invalid) }
    }

    func test_writeIsAtomic() throws {
        let n = try makeNotebook()
        XCTAssertThrowsError(try store.write {
            try store.addElement(try stroke(), pageId: try firstPage(n).id)
            throw LibretaError(.invalid, "boom")
        })
        XCTAssertEqual(try store.elementCount(pageId: try firstPage(n).id), 0)
    }

    func test_twoStoresSeeEachOther() throws {
        let other = try reopen()
        let n = try makeNotebook()
        XCTAssertNotNil(try other.notebook(n.id))
        let v = try store.dataVersion()
        try other.renameNotebook(n.id, title: "Otro")
        XCTAssertNotEqual(try store.dataVersion(), v)
        XCTAssertEqual(try store.requireNotebook(n.id).title, "Otro")
    }
}
