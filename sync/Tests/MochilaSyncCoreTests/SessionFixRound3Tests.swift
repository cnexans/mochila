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

    // MARK: A deletion recorded without ever holding the document

    /// B creates X and syncs it to C, deletes it, then syncs with A, which records the deletion without ever holding X.
    /// A↔C rounds must not refuse C's copy forever: A offers C the deletion and C trashes X.
    func testADeletionRecordedWithoutHoldingTheDocumentReachesAThirdDevice() async throws {
        let c = try TestPeer("c", root: root)
        try Sessions.grantAll(a, b)
        try Sessions.grantAll(a, c, epoch: SyncIDs.label("epoch:ac"), also: [b.library])
        try Sessions.grantAll(b, c, epoch: SyncIDs.label("epoch:bc"))
        let x = b.doc("x")
        try b.adapter.createDoc(x, title: "X")
        _ = await Sessions.run(b, c)
        XCTAssertNotNil(try c.adapter.snapshot(x))
        try b.adapter.deleteDoc(x)
        _ = await Sessions.run(a, b)
        XCTAssertEqual(try a.store.heads(doc: x).first?.kind, .delete)
        XCTAssertNil(try a.adapter.title(doc: x), "A never held X")
        var rounds: [Sessions.Result] = []
        for _ in 0..<2 { rounds.append(await Sessions.run(a, c)) }
        for r in rounds {
            XCTAssertEqual(r.a.end, .done)
            XCTAssertEqual(r.b.end, .done)
        }
        XCTAssertEqual(try c.store.heads(doc: x).first?.kind, .delete, "C received the deletion")
        XCTAssertEqual(try c.sql.query("SELECT deleted FROM fake_docs WHERE doc = ?", [.text(x.string)]).first?.int("deleted"), 1,
                       "C trashed X")
        let again = await Sessions.run(a, c)
        XCTAssertTrue(again.a.received.isEmpty && again.a.sent.isEmpty, "converged: no plan for X any more")
    }

    // MARK: Nothing after a scope exit reaches the source

    /// A peer that sends a deletion on top of this device's scope exit (a hostile peer, or a detached copy deleted
    /// there) never trashes the document here: the commit-time check refuses it with INVALID_OBJECT.
    func testADeletionOnTopOfALocalExitIsRefusedAtCommit() async throws {
        try Sessions.grantAll(a, b)
        let x = a.doc("x")
        try a.adapter.createDoc(x, title: "X")
        _ = await Sessions.run(a, b)
        let head = try XCTUnwrap(a.store.heads(doc: x).first)
        // Both sides hold A's exit for X as their head (A moved X out of the selection; B received it).
        let exit = SyncManifest(app: "fake", doc: x, rev: SyncIDs.label("rev:exit"), author: try a.store.installation(),
                                parents: [head.rev], kind: .exit, root: nil, records: [], affected: [x], group: nil)
        let bytes = try SyncManifestCodec.encode(exit), digest = SHA256Hex.digest(of: bytes)
        for p in [a!, b!] {
            try p.store.saveRevision(SyncStoredRevision(doc: x, rev: exit.rev, parents: exit.parents, digest: digest,
                                                        kind: .exit, author: exit.author))
            try p.store.saveManifest(bytes, digest: digest)
            try p.store.setHead(doc: x, rev: exit.rev)
        }
        try b.store.setAcknowledgedHead(peer: a.pin, doc: x, rev: head.rev) // a peer that ignores the exit
        try b.adapter.deleteDoc(x)
        let r = await Sessions.run(b, a)
        XCTAssertEqual(r.a.end, .done)
        XCTAssertEqual(r.b.end, .done)
        XCTAssertEqual(try a.store.heads(doc: x).first?.rev, exit.rev, "A keeps its exit")
        XCTAssertEqual(try a.sql.query("SELECT deleted FROM fake_docs WHERE doc = ?", [.text(x.string)]).first?.int("deleted"), 0,
                       "A's document is not trashed")
        XCTAssertTrue(r.b.received.values.contains(.rejected(.invalidObject)) || r.a.received.values.contains(.rejected(.invalidObject)))
    }

    // MARK: Resolve and restore wait for a round's capture

    /// Review resolution and trash restore move the head; a round's capture between reading the head and saving its
    /// child must never interleave with them, so both take the process-wide capture lock.
    func testResolveAndRestoreWaitForTheCaptureLock() throws {
        let reviews = SyncReviewLedger(store: a.store, adapter: a.adapter, now: { Date() })
        let trash = SyncTrashLedger(store: a.store, adapter: a.adapter, now: { Date() })
        for (name, call) in [("resolve", { _ = try? reviews.resolve(id: .random(), choice: .keepLocal, visibility: SyncVisibility(documents: [])) }),
                             ("restore", { _ = try? trash.restore(doc: .random(), visibility: SyncVisibility(documents: [])) })] {
            let finished = expectation(description: name)
            SessionRunner.captureLock.lock()
            let flag = SyncFlag()
            DispatchQueue.global().async {
                call()
                flag.set()
                finished.fulfill()
            }
            Thread.sleep(forTimeInterval: 0.2)
            XCTAssertFalse(flag.value, "\(name) ran while a capture held the lock")
            SessionRunner.captureLock.unlock()
            wait(for: [finished], timeout: 5)
        }
    }
}

private final class SyncFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false
    func set() { lock.withLock { fired = true } }
    var value: Bool { lock.withLock { fired } }
}
