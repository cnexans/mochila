import Foundation
import XCTest
@testable import MochilaSyncCore

/// Engine regressions from review round 3 (twin of SessionFixRound3Test.kt).
final class SessionFixRound3Tests: XCTestCase {
    var root: URL!
    var a: TestPeer!
    var b: TestPeer!

    override func setUpWithError() throws {
        root = try Sessions.tempRoot()
        a = try TestPeer("a", root: root)
        b = try TestPeer("b", root: root)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    // MARK: Narrowing judged on both sides

    /// B narrows its grant to a document it created after the last round. A has never held it, so it cannot judge
    /// where it lies: it adopts B's narrowing instead of revoking, and both keep one agreement.
    func testNarrowingToADocumentThePeerNeverHeldIsAdoptedOnBothSides() async throws {
        try Sessions.grantAll(a, b)
        try a.adapter.createDoc(a.doc("a1"), title: "A1")
        _ = await Sessions.run(a, b)
        let x = b.doc("x")
        try b.adapter.createDoc(x, title: "X")
        let narrowed = [SyncMessage.SubscribeRoot(id: x, recursive: false)]
        XCTAssertTrue(try SyncScopeCoverage.narrows(outgoing: narrowed, incoming: [], from: b.activeGrant(a)!, adapter: b.adapter))
        try b.store.saveGrant(SyncGrant(peer: a.pin, epoch: SyncIDs.label("epoch:bx"), outgoing: narrowed, incoming: [],
                                        state: .active, updatedAt: Date()))
        let r = await Sessions.run(a, b)
        XCTAssertEqual(r.a.end, .done)
        XCTAssertEqual(r.b.end, .done)
        XCTAssertEqual(try a.activeGrant(b)?.epoch, SyncIDs.label("epoch:bx"))
        XCTAssertEqual(try b.activeGrant(a)?.epoch, SyncIDs.label("epoch:bx"))
        let r2 = await Sessions.run(b, a)
        XCTAssertEqual(r2.a.end, .done)
        XCTAssertNotNil(try a.adapter.snapshot(x), "the narrowed-to document now syncs")
    }

    /// The narrowed-to document is one A held and deleted: A judges the list uncovered and revokes, B judges it
    /// covered. Both end the round without a protocol error and with no active agreement (never one side only).
    func testANarrowingJudgedDifferentlyRevokesOnBothSidesInTheSameRound() async throws {
        try Sessions.grantAll(a, b)
        let x = b.doc("x")
        try b.adapter.createDoc(x, title: "X")
        _ = await Sessions.run(a, b)
        XCTAssertNotNil(try a.adapter.snapshot(x))
        a.adapter.hideDeleted = true
        try a.adapter.deleteDoc(x)
        let narrowed = [SyncMessage.SubscribeRoot(id: x, recursive: false)]
        try b.store.saveGrant(SyncGrant(peer: a.pin, epoch: SyncIDs.label("epoch:bx"), outgoing: narrowed, incoming: [],
                                        state: .active, updatedAt: Date()))
        let r = await Sessions.run(a, b)
        XCTAssertEqual(r.a.end, .done)
        XCTAssertEqual(r.b.end, .done)
        XCTAssertNil(try a.activeGrant(b))
        XCTAssertNil(try b.activeGrant(a))
    }
}
