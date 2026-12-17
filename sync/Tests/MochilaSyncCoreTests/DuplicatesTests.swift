import Foundation
import XCTest
@testable import MochilaSyncCore

/// First pairing of existing libraries (PRD «Existing libraries») and stale move groups. Kotlin twin: DuplicatesTest.
final class DuplicatesTests: XCTestCase {
    func id(_ n: Int) -> WireUUID { WireUUID(String(format: "00000000-0000-4000-8000-%012d", n))! }

    func testSuspectedDuplicatesMatchKindAndNormalizedTitleOnly() {
        let local = [
            SyncRoot(id: id(1), kind: .library, title: "Lienzo", parent: nil, bytes: 0),
            SyncRoot(id: id(2), kind: .document, title: "Plan  de viaje", parent: nil, bytes: 10),
            SyncRoot(id: id(3), kind: .folder, title: "Notas", parent: nil, bytes: 0),
            SyncRoot(id: id(4), kind: .document, title: "Otro", parent: nil, bytes: 0),
            SyncRoot(id: id(5), kind: .document, title: "Compartido", parent: nil, bytes: 0),
            SyncRoot(id: id(6), kind: .document, title: "Cafe\u{301}", parent: nil, bytes: 0),
        ]
        let remote = [
            SyncMessage.RootEntry(id: id(11), kind: .library, title: "Lienzo"),
            SyncMessage.RootEntry(id: id(12), kind: .document, title: " plan de VIAJE "),
            SyncMessage.RootEntry(id: id(13), kind: .folder, title: "NOTAS"),
            SyncMessage.RootEntry(id: id(14), kind: .document, title: "Notas"),
            SyncMessage.RootEntry(id: id(5), kind: .document, title: "Compartido"),
            SyncMessage.RootEntry(id: id(15), kind: .document, title: "Compartido"),
            SyncMessage.RootEntry(id: id(16), kind: .document, title: "Café"),
        ]
        let found = SyncDuplicates.suspected(local: local, remote: remote).map { [$0.local, $0.remote] }
        // The shared document (same logical ID) is lineage, not a duplicate, on either side.
        XCTAssertEqual(found, [[id(2), id(12)], [id(3), id(13)], [id(6), id(16)]])
        XCTAssertEqual(SyncDuplicates.normalizedTitle("  A\tB\n c "), "a b c")
    }

    func testIndependentByDefaultAndConfirmedLinkGoesToReview() throws {
        let a = TestDevice("a"), b = TestDevice("b")
        let local = id(21), remote = id(22)
        let ra = try a.edit(local, "hola")
        let rb = try b.edit(remote, "chau")

        // Default: the remote document is new here (pull); the local one stays as it is.
        XCTAssertEqual(SyncReconciler.decide(relation: nil, localKind: nil, remoteKind: .update, marker: nil), .pull)
        XCTAssertEqual(a.adapter.notes[local], "hola")
        _ = ra

        // Confirmed link: the local content takes the remote ID under a parentless revision.
        let candidate = SyncDuplicateCandidate(local: local, remote: remote, kind: .document, localTitle: "hola",
                                               remoteTitle: "chau")
        let linked = try SyncDuplicates.link(candidate, store: a.store, adapter: a.adapter)
        XCTAssertEqual(linked.parents, [])
        XCTAssertEqual(a.adapter.notes[remote], "hola")
        XCTAssertNil(a.adapter.notes[local])
        XCTAssertEqual(try SyncDuplicates.linkedRemote(of: local, store: a.store), remote)
        // Retry: same revision, nothing new.
        XCTAssertEqual(try SyncDuplicates.link(candidate, store: a.store, adapter: a.adapter), linked)

        let relation = SyncRevisionGraph.classify(local: linked.ref, remote: rb.ref, records: [linked.record, rb.record])
        guard case .unknownBase = relation else { return XCTFail("expected unknown base, got \(relation)") }
        XCTAssertEqual(SyncReconciler.decide(relation: relation, localKind: .update, remoteKind: .update, marker: nil),
                       .review(.unknownBase))
        // The content stays: nothing merged.
        XCTAssertEqual(a.adapter.notes[remote], "hola")
        XCTAssertEqual(b.adapter.notes[remote], "chau")
    }

    func testLinkRefusedWhenRemoteAlreadyHeld() throws {
        let a = TestDevice("a")
        try a.edit(id(31), "uno")
        try a.edit(id(32), "dos")
        let candidate = SyncDuplicateCandidate(local: id(31), remote: id(32), kind: .document, localTitle: "",
                                               remoteTitle: "")
        XCTAssertThrowsError(try SyncDuplicates.link(candidate, store: a.store, adapter: a.adapter))
        XCTAssertEqual(a.adapter.notes[id(31)], "uno")
    }

    func testStaleMoveGroupIsHeldForReview() throws {
        let a = TestDevice("a")
        let peer = SHA256Hex.digest(of: Array("pin:b".utf8))
        let child = try a.edit(id(41), "child")
        let parent = try a.edit(id(42), "parent")
        let edited = try a.edit(id(42), "parent edited")
        let members = [
            SyncMoveGroupCheck.Member(doc: id(41), base: child.rev, head: id(141)),
            SyncMoveGroupCheck.Member(doc: id(42), base: parent.rev, head: id(142)),
        ]
        let held = try SyncMoveGroupCheck.hold(members, peer: peer, ledger: a.reviews)
        XCTAssertEqual(held.verdict, .review(stale: [id(42)]))
        XCTAssertEqual(held.reviews.map(\.doc), [id(42)])
        XCTAssertEqual(held.reviews.first?.localHead, edited.rev)
        XCTAssertEqual(held.reviews.first?.state, .waiting)
        // Prior graph intact.
        XCTAssertEqual(try a.store.heads(doc: id(41)).first?.rev, child.rev)
        XCTAssertEqual(try a.store.heads(doc: id(42)).first?.rev, edited.rev)
        let fresh = [SyncMoveGroupCheck.Member(doc: id(41), base: child.rev, head: id(141))]
        XCTAssertEqual(try SyncMoveGroupCheck.hold(fresh, peer: peer, ledger: a.reviews).verdict, .commit)
    }
}
