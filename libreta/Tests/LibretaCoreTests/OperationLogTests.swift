import XCTest
@_spi(Lecturas) @testable import LibretaCore

/// Operation-based undo/redo (docs/SPEC.md "Undo/redo").
final class OperationLogTests: LibretaTestCase {
    func snapshot(_ n: Notebook) throws -> JSONValue {
        .array(try store.pages(notebookId: n.id, includeDeleted: true).map { p in
            .object(["page": p.json, "elements": .array(try store.elements(pageId: p.id).map(\.json))])
        })
    }

    func test_gestureIsOneStep_undoRedo() throws {
        let n = try makeNotebook()
        let p = try firstPage(n)
        let log = try OperationLog(store: store, notebookId: n.id)
        XCTAssertFalse(log.canUndo)
        let s0 = try snapshot(n)
        // A lasso-like gesture: three element changes in one perform.
        let (els, rec) = try log.perform(.add) { try store.addElements([try stroke(), try stroke(), text("t")], pageId: p.id) }
        XCTAssertEqual(rec?.changes.count, 3)
        let s1 = try snapshot(n)
        var moved = els.map { e -> Element in var c = e; c.zKey = e.zKey; return c }
        moved[0].content = try stroke(50, 50, 60, 60)
        try log.updateElements([moved[0]], kind: .transform)
        let s2 = try snapshot(n)
        XCTAssertEqual(try log.undo().kind, "transform")
        XCTAssertEqual(try snapshot(n), s1)
        XCTAssertEqual(try log.undo().kind, "add")
        XCTAssertEqual(try snapshot(n), s0)
        XCTAssertThrowsError(try log.undo()) { XCTAssertEqual(($0 as? LibretaError)?.code, .conflict) }
        try log.redo()
        try log.redo()
        XCTAssertEqual(try snapshot(n), s2)
        XCTAssertThrowsError(try log.redo()) { XCTAssertEqual(($0 as? LibretaError)?.code, .conflict) }
        try assertIntegrity()
    }

    func test_newOperationClearsRedo() throws {
        let n = try makeNotebook()
        let p = try firstPage(n)
        let log = try OperationLog(store: store, notebookId: n.id)
        try log.addElements([try stroke()], pageId: p.id)
        try log.undo()
        XCTAssertTrue(log.canRedo)
        try log.addElements([text("nuevo")], pageId: p.id)
        XCTAssertFalse(log.canRedo)
        let entries = try OperationLog.entries(store: store, notebookId: n.id)
        XCTAssertEqual(entries.map(\.entry), [.op, .undo, .op])
        XCTAssertEqual(entries.map(\.state), [.done, .applied, .discarded])
    }

    func test_eraseSplit_pageOps_paper_undo() throws {
        let n = try makeNotebook()
        let p = try firstPage(n)
        let log = try OperationLog(store: store, notebookId: n.id)
        let s = try store.addElement(try stroke(), pageId: p.id)
        let s0 = try snapshot(n)
        try log.replaceElements([s.id], with: [try stroke(0, 0, 5, 5), try stroke(8, 8, 9, 9)], pageId: p.id)
        XCTAssertEqual(try store.elementCount(pageId: p.id), 2)
        try log.undo()
        XCTAssertEqual(try snapshot(n), s0)
        // Page add / duplicate / delete / move / bookmark / paper, each one step.
        let p2 = try log.addPage()
        let dup = try log.duplicatePage(p.id)
        try log.movePages([p2.id], to: .start)
        try log.setBookmarked(p.id, true)
        try log.setPaperForAllPages(PaperChange(template: .cornell))
        try log.deletePages([dup.id])
        XCTAssertEqual(try store.pages(notebookId: n.id).map(\.id), [p2.id, p.id])
        for _ in 0..<6 { try log.undo() }
        XCTAssertEqual(try snapshot(n), s0)
        for _ in 0..<6 { try log.redo() }
        XCTAssertEqual(try store.pages(notebookId: n.id).map(\.id), [p2.id, p.id])
        XCTAssertTrue(try store.pages(notebookId: n.id).allSatisfy { $0.paper.template == .cornell })
        try assertIntegrity()
    }

    func test_persistedImmediately_andSessionsAreSeparate() throws {
        let n = try makeNotebook()
        let p = try firstPage(n)
        let log = try OperationLog(store: store, notebookId: n.id, sessionId: "s1")
        try log.addElements([try stroke()], pageId: p.id)
        // Another process (or a relaunch) with the same session can undo it; another session cannot.
        let reopened = try reopen()
        XCTAssertFalse(try OperationLog(store: reopened, notebookId: n.id, sessionId: "s2").canUndo)
        let same = try OperationLog(store: reopened, notebookId: n.id, sessionId: "s1")
        try same.undo()
        XCTAssertEqual(try store.elementCount(pageId: p.id), 0)
    }

    func test_scopeAndEmptyOperations() throws {
        let n = try makeNotebook()
        let other = try makeNotebook("otra")
        let log = try OperationLog(store: store, notebookId: n.id)
        XCTAssertThrowsError(try log.perform(.add) { try store.addElement(try stroke(), pageId: try firstPage(other).id) })
        XCTAssertEqual(try store.elementCount(pageId: try firstPage(other).id), 0, "rolled back")
        let (_, rec) = try log.perform(.other) { () }
        XCTAssertNil(rec)
        XCTAssertFalse(log.canUndo)
    }

    func test_undoOfRemovedImageKeepsItsAsset() throws {
        let n = try makeNotebook()
        let p = try firstPage(n)
        let log = try OperationLog(store: store, notebookId: n.id)
        let asset = try store.importImage(data: TestImages.make(width: 40, height: 40))
        let img = try log.addElements([.image(ImageData(frame: Rect(x: 0, y: 0, w: 40, h: 40), assetId: asset.id))], pageId: p.id)[0]
        try log.removeElements([img.id])
        XCTAssertEqual(try store.collectGarbage(), 0, "the log still references the asset")
        try log.undo()
        XCTAssertEqual(try store.requireElement(img.id).content.assetId, asset.id)
    }
}
