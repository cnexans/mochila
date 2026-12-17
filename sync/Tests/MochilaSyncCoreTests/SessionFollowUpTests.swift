import Foundation
import XCTest
@testable import MochilaSyncCore

/// Engine regressions found in review round 2 (twin of SessionFollowUpTest.kt): later rounds after a held deletion,
/// deletions an adapter no longer lists, review-mode plans, per-plan capacity and scope arbitration.
final class SessionFollowUpTests: XCTestCase {
    var root: URL!
    var a: TestPeer!
    var b: TestPeer!

    override func setUpWithError() throws {
        root = try Sessions.tempRoot()
        a = try TestPeer("a", root: root)
        b = try TestPeer("b", root: root)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func seed(_ p: TestPeer, _ label: String, note: String = "hola", image: Data? = nil) throws {
        let d = p.doc(label)
        try p.adapter.createDoc(d, title: "Doc " + label)
        try p.adapter.setNote(d, note: SyncIDs.label("note:" + label), text: note)
        if let image { try p.adapter.addImage(d, image: SyncIDs.label("image:" + label), bytes: image) }
    }

    func outcomes(_ s: SyncSessionSummary, _ doc: WireUUID, _ r: Sessions.Result) -> [SyncReceiptOutcome] {
        let plans = Set(r.all.compactMap { m -> WireUUID? in
            if case .plan(let p) = m, p.doc == doc { return p.id } else { return nil }
        })
        return s.sent.filter { plans.contains($0.key) }.map(\.value) + s.received.filter { plans.contains($0.key) }.map(\.value)
    }

    // MARK: A held deletion is decided again

    func testAHeldSubtreeDeletionAppliesInALaterRoundOnceTheChildIsReconciled() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "folder")
        try seed(a, "child")
        let folder = a.doc("folder"), child = a.doc("child")
        _ = await Sessions.run(a, b)
        // A deletes the container (its deletion affects the child) while B edits the child.
        a.adapter.deleteAffects = [folder: [child]]
        try a.adapter.deleteDoc(folder)
        try b.adapter.setNote(child, note: SyncIDs.label("note:child"), text: "editado en B")
        let r1 = await Sessions.run(a, b)
        XCTAssertEqual(r1.a.end, .done)
        XCTAssertEqual(outcomes(r1.a, folder, r1).first.map { if case .conflict = $0 { true } else { false } }, true,
                       "concurrent work below the deleted root holds the deletion")
        XCTAssertNotEqual(try b.adapter.snapshot(folder), ["deleted"])
        // The child's edit reached A in the same round; the next round decides the held deletion again and applies it.
        XCTAssertEqual(try a.store.heads(doc: child).map(\.rev), try b.store.heads(doc: child).map(\.rev))
        let r2 = await Sessions.run(a, b)
        XCTAssertEqual(r2.a.end, .done)
        XCTAssertEqual(outcomes(r2.a, folder, r2), [.committed], "a CONFLICT receipt is not final")
        XCTAssertEqual(try b.adapter.snapshot(folder), ["deleted"])
        XCTAssertEqual(try b.store.receipt(plan: r2.a.sent.keys.first!)?.outcome, .committed)
    }

    // MARK: Deletions an adapter stops listing

    func testADeletionStillReachesThePeerWhenTheAdapterNoLongerListsTheDocument() async throws {
        a.adapter.hideDeleted = true
        b.adapter.hideDeleted = true
        try Sessions.grantAll(a, b)
        try seed(a, "gone")
        try seed(a, "kept")
        let gone = a.doc("gone")
        _ = await Sessions.run(a, b)
        try a.adapter.deleteDoc(gone)
        let r = await Sessions.run(a, b)
        XCTAssertEqual(r.a.end, .done, "never UNAUTHORIZED for a document both sides shared")
        XCTAssertEqual(r.b.end, .done)
        XCTAssertEqual(Array(r.a.sent.values), [.committed])
        XCTAssertEqual(try b.adapter.snapshot(gone), ["deleted"])
        // Both sides keep comparing it: a repeat moves nothing and ends cleanly in both directions.
        let again = await Sessions.run(b, a)
        XCTAssertEqual(again.a.end, .done)
        XCTAssertEqual(again.b.end, .done)
        XCTAssertTrue(again.a.sent.isEmpty && again.b.sent.isEmpty)
    }
}
