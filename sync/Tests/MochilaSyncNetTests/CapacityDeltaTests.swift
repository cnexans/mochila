import Foundation
import XCTest
@testable import MochilaSyncCore
@testable import MochilaSyncNet

/// PRD «Before the first transfer»: the estimate before approval counts only what the receiver still lacks. Kotlin
/// twin: `CapacityDeltaTest`.
@MainActor
final class CapacityDeltaTests: XCTestCase {
    /// Expanding a grant whose 20 MB PDF both devices already hold by a 1 MB notebook shows 1 MB, not 21 MB.
    func testExpandingAGrantCountsOnlyTheNewDocuments() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("delta-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SQLSyncStore(sql: try SyncSQLiteConnection(path: root.appendingPathComponent("s.sqlite").path))
        try store.enable(installation: SyncIDs.label("installation:x"))
        let peer = SHA256Hex.digest(of: Data("peer".utf8))
        let library = SyncIDs.label("library"), pdf = SyncIDs.label("pdf"), notebook = SyncIDs.label("notebook")
        let stale = SyncIDs.label("stale")
        let digest = SHA256Hex.digest(of: Data("m".utf8))
        for (doc, rev, ack) in [(pdf, "r1", "r1"), (stale, "r2", "r1")] {
            try store.saveRevision(SyncStoredRevision(doc: doc, rev: SyncIDs.label(rev), parents: [], digest: digest, kind: .update,
                                                      author: SyncIDs.label("a")))
            try store.setHead(doc: doc, rev: SyncIDs.label(rev))
            try store.setAcknowledgedHead(peer: peer, doc: doc, rev: SyncIDs.label(ack))
        }
        let inSync = SyncController.inSync(store: store, peer: peer)
        XCTAssertTrue(inSync(pdf))
        XCTAssertFalse(inSync(stale), "the peer holds an older head")
        XCTAssertFalse(inSync(notebook), "not held here")

        // This device's own tree (outgoing): the library covers everything under it.
        let tree = [
            SyncSelectionItem(id: library, kind: .library, title: "Biblioteca", parent: nil, bytes: 0, selected: true),
            SyncSelectionItem(id: pdf, kind: .document, title: "PDF", parent: library, bytes: 20_000_000, selected: true),
            SyncSelectionItem(id: stale, kind: .document, title: "Editado", parent: library, bytes: 3_000_000, selected: true),
            SyncSelectionItem(id: notebook, kind: .document, title: "E2E Conflicto", parent: library, bytes: 1_000_000, selected: true),
        ]
        XCTAssertEqual(SyncController.selectionBytes(tree), 24_000_000, "without a peer everything counts")
        XCTAssertEqual(SyncController.selectionBytes(tree, inSync: inSync), 4_000_000)

        // A peer's flat offer: documents held in sync count 0, a disclosed container keeps its size.
        let offer = [
            SyncSelectionItem(id: pdf, kind: .document, title: "PDF", parent: nil, bytes: 20_000_000, selected: true),
            SyncSelectionItem(id: notebook, kind: .document, title: "E2E Conflicto", parent: nil, bytes: 1_000_000, selected: true),
            SyncSelectionItem(id: SyncIDs.label("folder"), kind: .folder, title: "Carpeta", parent: nil, bytes: 5_000_000, selected: true),
        ]
        XCTAssertEqual(SyncController.selectionBytes(offer, inSync: inSync), 6_000_000)
    }
}
