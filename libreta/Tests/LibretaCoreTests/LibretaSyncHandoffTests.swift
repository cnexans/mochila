import XCTest
@_spi(Lecturas) @_spi(Sync) @testable import LibretaCore
import LibretaSync
import MochilaSyncCore

/// RFC «Exclude partial Lecturas handoffs» (WIRE.md «Libreta documents»): a receive from Lecturas is one write, so a
/// capture sees either nothing or the whole notebook, never a staging notebook or half the pages. The handoff state
/// (`notebook_links`, `received_items`) stays on the device that received it.
final class LibretaSyncLecturasHandoffTests: XCTestCase {
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("libreta-sync-handoff-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    static func archive(_ name: String) -> URL { ConformanceTests.root.appendingPathComponent("archives/\(name)") }

    func testReceiveIsCapturedWholeAndLinksStayLocal() async throws {
        let a = try SyncLibrary("a", root: root), b = try SyncLibrary("b", root: root)
        try a.service.trust(b.peer)
        try b.service.trust(a.peer)
        let before = try a.store.syncGeneration()
        let received = try a.store.receiveArchive(fileURL: Self.archive("lecturas-a.libreta"))
        XCTAssertEqual(try a.store.syncGeneration(), before + 1, "one write, one generation")
        let feed = try a.service.adapter.changes(since: before)
        let doc = try a.service.adapter.exporter.logical(document: .notebook, received.notebook.id)
        XCTAssertEqual(feed.documents, [doc], "only the target notebook: no staging notebook")
        let export = try a.service.adapter.exporter.export(doc: doc, rev: .random(), parents: [], author: .random(), visibility: nil)
        XCTAssertEqual(export.manifest.records.filter { $0.type == SyncStructure.page.syncTypeID }.count,
                       received.appendedPageIds.count, "every received page in the first revision")

        try a.service.propose(peer: b.pin, roots: [try a.service.root(notebook: received.notebook.id)])
        try b.service.approve(peer: a.pin)
        let (ta, tb) = SyncMemoryTransport.pair(initiatorPin: a.pin, responderPin: b.pin)
        async let ra = a.service.round(over: ta, localPin: a.pin)
        async let rb = b.service.round(over: tb, localPin: b.pin)
        let (x, _) = await (ra, rb)
        XCTAssertEqual(x.end, .done)
        let title = received.notebook.title
        XCTAssertEqual(try b.notebooks(titled: title).count, 1)
        XCTAssertTrue(try b.store.notebookLinks().isEmpty, "the link to the book stays on the receiving device")
        XCTAssertTrue(try b.store.receivedItems().isEmpty)
        // Documented: a Lecturas send for the same book on the second device starts its own notebook.
        let second = try b.store.receiveArchive(fileURL: Self.archive("lecturas-b.libreta"))
        XCTAssertTrue(second.created)
        XCTAssertEqual(try b.notebooks(titled: title).count, 2)
    }
}
