import Foundation
import XCTest
@testable import MochilaSyncCore

final class TrashLedgerTests: XCTestCase {
    let doc = SyncDerivedID.uuid("doc:notebook")
    let day: TimeInterval = 86_400
    var a: TestDevice!
    var b: TestDevice!

    override func setUp() async throws {
        a = TestDevice("a")
        b = TestDevice("b")
        b.clock = a.clock - 5 * day // a different wall clock: retention counts from local receipt
        let base = try a.edit(doc, "base")
        try b.receive(base, from: a)
    }

    func testRemoteDeletionIsTrashedWithDaysLeftAndRestoreSyncsBack() throws {
        let deletion = try b.edit(doc, nil)
        XCTAssertEqual(deletion.kind, .delete)
        XCTAssertEqual(try a.decide(doc, against: b), .trash)
        try a.receive(deletion, from: b)

        let marker = try XCTUnwrap(a.trash.trashed().first)
        XCTAssertEqual(marker.doc, doc)
        XCTAssertEqual(marker.receivedAt, a.clock)
        XCTAssertEqual(SyncTrashLedger.daysLeft(marker, now: a.clock), 30)
        XCTAssertEqual(SyncTrashLedger.daysLeft(marker, now: a.clock + 1.5 * day), 29)
        a.clock += 2 * day
        XCTAssertEqual(try a.trash.recordDeletion(doc: doc, deletion: deletion.rev, affected: [doc]).receivedAt,
                       marker.receivedAt, "a replay never restarts the retention")

        let restore = try a.trash.restore(doc: doc, visibility: SyncVisibility(documents: [doc]))
        XCTAssertEqual(restore.kind, .restore)
        XCTAssertEqual(restore.parents, [deletion.rev])
        XCTAssertEqual(a.adapter.notes[doc], "base")
        XCTAssertEqual(try a.store.heads(doc: doc).first?.rev, restore.rev)
        XCTAssertEqual(try a.trash.trashed(), [])
        XCTAssertEqual(try a.trash.restore(doc: doc, visibility: SyncVisibility(documents: [doc])), restore)
        let manifest = try SyncManifestCodec.decode(try XCTUnwrap(a.store.manifest(digest: restore.digest)),
                                                    expecting: nil)
        XCTAssertEqual(manifest.kind, .restore)

        // The restore reaches B as a descendant of its own deletion and brings the document back.
        XCTAssertEqual(try b.decide(doc, against: a), .pull)
        try b.receive(restore, from: a)
        XCTAssertEqual(b.adapter.notes[doc], "base")
        XCTAssertEqual(try b.trash.trashed(), [])
        XCTAssertEqual(try b.decide(doc, against: a), .acknowledge)
    }

    func testEditConcurrentWithDeleteGoesToReviewOnBothSides() throws {
        try a.edit(doc, "edited on A")
        try b.edit(doc, nil)
        XCTAssertEqual(try a.decide(doc, against: b), .review(.editVersusDelete))
        XCTAssertEqual(try b.decide(doc, against: a), .review(.editVersusDelete))
    }

    func testFolderDeleteWithOneDivergedNotebookHoldsTheSubtree() throws {
        let folder = SyncDerivedID.uuid("doc:folder")
        let nb1 = SyncDerivedID.uuid("doc:nb1")
        let nb2 = SyncDerivedID.uuid("doc:nb2")
        let c = TestDevice("c")
        for d in [folder, nb1, nb2] {
            let r = try a.edit(d, "content of \(d)")
            try b.receive(r, from: a)
            try c.receive(r, from: a)
        }
        try a.edit(nb2, "edited on A while B deletes the folder")
        var deletions: [WireUUID: SyncStoredRevision] = [:]
        for d in [nb1, nb2, folder] { deletions[d] = try b.edit(d, nil) }

        let folderDelete = SyncManifest(app: "libreta", doc: folder, rev: deletions[folder]!.rev,
                                        author: try b.store.installation(), parents: [], kind: .delete, root: nil,
                                        records: [], affected: [nb1, nb2].sorted(), group: nil)
        let held = Set(a.adapter.notes.keys)
        let subtree = SyncSubtreeCheck.deletedDocuments(folderDelete, held: held)
        XCTAssertEqual(subtree, [folder, nb1, nb2].sorted())
        var actions: [WireUUID: SyncReconcileAction] = [:]
        for d in subtree { actions[d] = try a.decide(d, against: b) }
        XCTAssertEqual(actions[nb1], .trash)
        XCTAssertEqual(actions[nb2], .review(.editVersusDelete))
        XCTAssertEqual(SyncSubtreeCheck.evaluate(documents: subtree, actions: actions), .hold(diverged: [nb2]))
        XCTAssertEqual(a.adapter.notes.count, 4, "nothing of the held subtree is applied")

        // A device without concurrent work applies the same deletion as a whole.
        var clean: [WireUUID: SyncReconcileAction] = [:]
        for d in subtree { clean[d] = try c.decide(d, against: b) }
        XCTAssertEqual(SyncSubtreeCheck.evaluate(documents: subtree, actions: clean), .apply(trash: subtree))
    }

    /// A peer offline for more than 30 days (injected clock) reconnects: no resurrection, the marker wins.
    func testLongOfflinePeerCannotResurrectAfterExpiry() throws {
        let deletion = try a.edit(doc, nil)
        a.clock += 31 * day
        XCTAssertEqual(try a.trash.maintenance(pinned: []), [doc])
        XCTAssertEqual(try a.trash.markerState(doc: doc), .expired)
        XCTAssertEqual(try a.store.heads(doc: doc).first?.rev, deletion.rev)
        XCTAssertThrowsError(try a.trash.restore(doc: doc, visibility: SyncVisibility(documents: [doc]))) {
            XCTAssertEqual($0 as? SyncReconcileError, .notRestorable(doc: doc))
        }

        // B still holds the old head: A keeps the deletion and B is the one that moves to trash.
        XCTAssertEqual(try a.decide(doc, against: b), .keepDeleted)
        XCTAssertEqual(try b.decide(doc, against: a), .trash)

        // B edited while offline: A's expired marker still wins; B keeps its edit in review on its own side.
        try b.edit(doc, "offline edit")
        XCTAssertEqual(try a.decide(doc, against: b), .keepDeleted)
        XCTAssertEqual(try b.decide(doc, against: a), .review(.editVersusDelete))
    }

    func testMaintenanceDoesNotPurgeSyncPinnedPayloadsEarly() throws {
        try a.edit(doc, nil)
        a.clock += 29 * day
        XCTAssertEqual(try a.trash.maintenance(pinned: []), [])
        a.clock += 1 * day
        XCTAssertEqual(try a.trash.maintenance(pinned: [doc]), [], "a pending review input is exempt")
        XCTAssertFalse(a.adapter.purged.contains(doc))
        XCTAssertEqual(try a.trash.maintenance(pinned: []), [doc])
        XCTAssertTrue(a.adapter.purged.contains(doc))
        let markers = try a.store.trashMarkers()
        XCTAssertEqual(markers.count, 1, "the compact marker stays")
        XCTAssertEqual(markers.first?.restorable, false)
        XCTAssertEqual(try a.trash.maintenance(pinned: []), [])
    }
}
