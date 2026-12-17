import XCTest
@_spi(Lecturas) @_spi(Sync) @testable import LibretaCore

/// Schema v3 change tracking (docs/2026/12-15-sincronizacion-local RFC «Adapter obligations», M10). Kotlin twin:
/// SyncTrackingTest.kt.
final class SyncTrackingTests: LibretaTestCase {
    private var since: Int64 = 0

    /// Documents marked since the last call, as "kind:id".
    private func dirty(_ s: LibretaStore? = nil) throws -> Set<String> {
        let (generation, docs) = try (s ?? store).syncChanges(since: since)
        since = generation
        return Set(docs.map { "\($0.kind.rawValue):\($0.nativeId)" })
    }

    private func nb(_ id: String) -> String { "notebook:\(id)" }
    private func fd(_ id: String) -> String { "folder:\(id)" }

    private func enable() throws {
        try store.enableSyncTracking()
        _ = try dirty()
    }

    func testSchemaVersionIsThree() throws {
        XCTAssertEqual(store.schemaVersion, 3)
        XCTAssertFalse(try store.isSyncTrackingEnabled)
    }

    /// The Lecturas guarantee: with tracking off no mutator writes a mark, and the generation never moves.
    func testDisabledTrackingMarksNothing() throws {
        let f = try store.createFolder(title: "Carpeta")
        let n = try makeNotebook(folder: f.id)
        let p = try firstPage(n)
        let e = try store.addElement(try stroke(), pageId: p.id)
        try store.updateElements([{ var x = e; x.zKey = try! SortKey.between(e.zKey, nil); return x }()])
        let p2 = try store.addPage(notebookId: n.id)
        try store.deletePages([p2.id])
        try store.removeElements([e.id])
        _ = try store.duplicateNotebook(n.id)
        try store.trashNotebook(n.id)
        try store.trashFolder(f.id)
        let archive = try store.exportNotebook(n.id)
        _ = try store.importNotebook(archive)
        _ = try store.openArchive(archive)
        _ = try store.runMaintenance()
        XCTAssertEqual(try store.db.scalarInt("SELECT COUNT(*) FROM sync_dirty"), 0)
        XCTAssertEqual(try store.syncGeneration(), 0)
        XCTAssertEqual(try dirty(), [])
    }

    func testEnableMarksEveryDocumentAsBaseline() throws {
        let f = try store.createFolder(title: "Carpeta")
        let n = try makeNotebook(folder: f.id)
        let t = try makeNotebook("Papelera")
        try store.trashNotebook(t.id)
        try store.enableSyncTracking()
        XCTAssertTrue(try store.isSyncTrackingEnabled)
        XCTAssertEqual(try dirty(), [fd(f.id), nb(n.id), nb(t.id)])
        XCTAssertEqual(try store.syncGeneration(), 1)
        XCTAssertEqual(try dirty(), [])
    }

    func testFolderMutationsMarkTheFolder() throws {
        try enable()
        let f = try store.createFolder(title: "A")
        XCTAssertEqual(try dirty(), [fd(f.id)])
        try store.renameFolder(f.id, title: "B")
        XCTAssertEqual(try dirty(), [fd(f.id)])
        let g = try store.createFolder(title: "G")
        _ = try dirty()
        try store.moveFolder(f.id, to: g.id)
        XCTAssertEqual(try dirty(), [fd(f.id)])
        let n = try makeNotebook(folder: f.id)
        _ = try dirty()
        try store.trashFolder(g.id)
        XCTAssertEqual(try dirty(), [fd(g.id), fd(f.id), nb(n.id)])
        try store.deleteFolderForever(g.id)
        XCTAssertEqual(try dirty(), [fd(g.id), fd(f.id), nb(n.id)], "FK cascades mark every removed document")
    }

    func testNotebookMutationsMarkTheNotebook() throws {
        try enable()
        let n = try makeNotebook()
        XCTAssertEqual(try dirty(), [nb(n.id)])
        try store.renameNotebook(n.id, title: "Otro")
        XCTAssertEqual(try dirty(), [nb(n.id)])
        try store.setFavorite(n.id, true)
        XCTAssertEqual(try dirty(), [nb(n.id)])
        let copy = try store.duplicateNotebook(n.id)
        XCTAssertEqual(try dirty(), [nb(copy.id)])
        try store.trashNotebook(n.id)
        XCTAssertEqual(try dirty(), [nb(n.id)])
        try store.restoreNotebook(n.id)
        XCTAssertEqual(try dirty(), [nb(n.id)])
        try store.trashNotebook(copy.id)
        _ = try dirty()
        try store.deleteNotebookForever(copy.id)
        XCTAssertEqual(try dirty(), [nb(copy.id)])
        try store.purgeNotebook(n.id)
        XCTAssertEqual(try dirty(), [nb(n.id)])
    }

    func testMarkOpenedMarksNothing() throws {
        let n = try makeNotebook()
        try enable()
        let g = try store.syncGeneration()
        try store.markOpened(n.id, pageId: try firstPage(n).id)
        XCTAssertEqual(try dirty(), [])
        XCTAssertEqual(try store.syncGeneration(), g)
    }

    func testPageMutationsMarkTheNotebook() throws {
        let n = try makeNotebook()
        let other = try makeNotebook("Otra")
        try enable()
        let p1 = try firstPage(n)
        let p2 = try store.addPage(notebookId: n.id)
        XCTAssertEqual(try dirty(), [nb(n.id)])
        try store.movePages([p2.id], to: .start)
        XCTAssertEqual(try dirty(), [nb(n.id)])
        try store.deletePages([p2.id])
        XCTAssertEqual(try dirty(), [nb(n.id)])
        try store.restorePages([p2.id])
        XCTAssertEqual(try dirty(), [nb(n.id)])
        let asset = try store.storeAsset(data: TestImages.pdf(), mime: "application/pdf", pageCount: 1)
        _ = try dirty()
        try store.setBackground(.pdf(assetId: asset.id, pageIndex: 0), pageId: p1.id)
        XCTAssertEqual(try dirty(), [nb(n.id)])
        try store.deletePages([p2.id])
        _ = try dirty()
        try store.deletePagesForever([p2.id])
        XCTAssertEqual(try dirty(), [nb(n.id)])
        let p3 = try store.addPage(notebookId: n.id)
        _ = try dirty()
        try store.purgePages([p3.id])
        XCTAssertEqual(try dirty(), [nb(n.id)])
        _ = other
    }

    func testElementMutationsMarkTheNotebook() throws {
        let n = try makeNotebook()
        let p = try firstPage(n)
        try enable()
        let e = try store.addElement(try stroke(), pageId: p.id)
        XCTAssertEqual(try dirty(), [nb(n.id)])
        var moved = e
        moved.zKey = try SortKey.between(e.zKey, nil)
        try store.updateElements([moved])
        XCTAssertEqual(try dirty(), [nb(n.id)])
        try store.removeElements([e.id])
        XCTAssertEqual(try dirty(), [nb(n.id)])
    }

    func testMaintenancePurgeMarksPurgedDocuments() throws {
        let n = try makeNotebook()
        let keep = try makeNotebook("Queda")
        let p = try store.addPage(notebookId: keep.id)
        try store.deletePages([p.id])
        try store.trashNotebook(n.id)
        try enable()
        clock.advance(days: 31)
        _ = try store.runMaintenance()
        XCTAssertEqual(try dirty(), [nb(n.id), nb(keep.id)])
    }

    func testUndoAndRedoMarkTheNotebook() throws {
        let n = try makeNotebook()
        let p = try firstPage(n)
        let log = try OperationLog(store: store, notebookId: n.id)
        try log.addElements([try stroke()], pageId: p.id)
        try enable()
        try log.undo()
        XCTAssertEqual(try dirty(), [nb(n.id)])
        try log.redo()
        XCTAssertEqual(try dirty(), [nb(n.id)])
    }

    func testImportAndReceiveMarkOnlyTheResult() throws {
        let src = try makeNotebook("Fuente")
        _ = try store.addElement(text("hola"), pageId: try firstPage(src).id)
        let archive = try store.exportNotebook(src.id)
        try enable()
        let imported = try store.importNotebook(archive)
        XCTAssertEqual(try dirty(), [nb(imported.notebook.id)])
        let opened = try store.openArchive(archive)
        XCTAssertEqual(try dirty(), [nb(opened.notebook.id)])
    }

    /// appendPages stages the archive as a notebook in the same write and deletes it: only the target is marked.
    func testAppendPagesStagingNotebookNetsOut() throws {
        let src = try makeNotebook("Fuente")
        let target = try makeNotebook("Destino")
        let archive = try store.exportNotebook(src.id)
        try enable()
        try store.appendPages(fromArchive: archive, into: target.id)
        XCTAssertEqual(try dirty(), [nb(target.id)])
        XCTAssertEqual(try store.db.scalarInt("SELECT COUNT(*) FROM sync_dirty WHERE born = 1"), 0)
    }

    func testOneGenerationPerOuterWriteIncludingSavepoints() throws {
        try enable()
        let g0 = try store.syncGeneration()
        let n = try makeNotebook()
        XCTAssertEqual(try store.syncGeneration(), g0 + 1)
        try store.write {
            let f = try store.createFolder(title: "A")
            try store.write {
                try store.renameNotebook(n.id, title: "B")
                try store.moveNotebook(n.id, to: f.id)
            }
            _ = try store.addPage(notebookId: n.id)
        }
        XCTAssertEqual(try store.syncGeneration(), g0 + 2)
        let rows = try store.db.query("SELECT DISTINCT generation FROM sync_dirty WHERE generation > ?", [g0 + 1])
        XCTAssertEqual(rows.count, 1)
        // A failed write rolls back its marks and the bump.
        XCTAssertThrowsError(try store.write {
            try store.renameNotebook(n.id, title: "C")
            throw LibretaError(.invalid, "fallo")
        })
        XCTAssertEqual(try store.syncGeneration(), g0 + 2)
    }

    func testRawSQLPathsAreStampedAtTheNextRead() throws {
        let n = try makeNotebook()
        try enable()
        try store.db.run("UPDATE notebooks SET title = 'raw' WHERE id = ?", [n.id])
        XCTAssertEqual(try dirty(), [nb(n.id)])
    }

    func testDisableStopsMarking() throws {
        try enable()
        try store.disableSyncTracking()
        _ = try makeNotebook()
        XCTAssertEqual(try dirty(), [])
    }

    func testTrackingSurvivesReopen() throws {
        try enable()
        let n = try makeNotebook()
        let reopened = try reopen()
        XCTAssertTrue(try reopened.isSyncTrackingEnabled)
        try reopened.renameNotebook(n.id, title: "X")
        XCTAssertEqual(try dirty(reopened), [nb(n.id)])
    }
}
