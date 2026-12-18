import Foundation
import XCTest
@testable import MochilaSyncCore

/// Engine regressions from review round 2 (twin of SessionFixRound2Test.kt): out-of-scope plans, deletions never held,
/// review plans checked against the local relation, revoked selections and re-paired keys.
final class SessionFixRound2Tests: XCTestCase {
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

    // MARK: A held document outside the receiver's scope

    /// Three devices: A↔C and C↔B share everything; A↔B share less on B's side (B moved «relayed» out of the shared
    /// part, or A has not received a move yet). A plans «relayed» as new to B (B never advertised or acknowledged it),
    /// B holds it outside its scope for A: the plan is refused on its own and the rest of the round still syncs.
    func testAPlanForADocumentHeldOutsideTheReceiversScopeIsRefusedWithoutClosingTheRound() async throws {
        let c = try TestPeer("c", root: root)
        try seed(a, "shared")
        try seed(a, "relayed")
        try Sessions.grantAll(a, c, epoch: SyncIDs.label("epoch:ac"))
        _ = await Sessions.run(a, c)
        try Sessions.grantAll(c, b, epoch: SyncIDs.label("epoch:cb"), also: [a.library])
        _ = await Sessions.run(c, b)
        XCTAssertNotNil(try b.adapter.snapshot(a.doc("relayed")), "B holds it through C")
        try a.trust(b)
        try b.trust(a)
        let at = Date(timeIntervalSince1970: 0), epoch = SyncIDs.label("epoch:ab")
        try a.store.saveGrant(SyncGrant(peer: b.pin, epoch: epoch, outgoing: [SyncMessage.SubscribeRoot(id: a.library, recursive: true)],
                                        incoming: [], state: .active, updatedAt: at))
        try b.store.saveGrant(SyncGrant(peer: a.pin, epoch: epoch, outgoing: [],
                                        incoming: [SyncMessage.SubscribeRoot(id: a.doc("shared"), recursive: false)],
                                        state: .active, updatedAt: at))
        try a.adapter.setNote(a.doc("shared"), note: SyncIDs.label("note:shared"), text: "editado en A")
        for (x, y) in [(a!, b!), (b!, a!)] {
            let r = await Sessions.run(x, y)
            XCTAssertEqual(r.a.end, .done, "never UNAUTHORIZED for the whole pair")
            XCTAssertEqual(r.b.end, .done)
            let relayed = outcomes(r.a, a.doc("relayed"), r) + outcomes(r.b, a.doc("relayed"), r)
            XCTAssertTrue(relayed.allSatisfy { $0 == .rejected(.invalidObject) }, "\(relayed)")
        }
        XCTAssertEqual(try b.adapter.snapshot(a.doc("shared")), try a.adapter.snapshot(a.doc("shared")),
                       "the shared document still syncs")
        XCTAssertEqual(try b.store.heads(doc: a.doc("shared")), try a.store.heads(doc: a.doc("shared")))
    }
}

extension SessionFixRound2Tests {
    // MARK: A deletion of a document never held (F-014)

    func testADeletionOfADocumentNeverHeldChangesNothing() async throws {
        let c = try TestPeer("c", root: root)
        try seed(a, "gone")
        let gone = a.doc("gone")
        try Sessions.grantAll(a, c, epoch: SyncIDs.label("epoch:ac"))
        _ = await Sessions.run(a, c)
        try a.adapter.deleteDoc(gone)
        try Sessions.grantAll(a, b)
        let r = await Sessions.run(a, b)
        XCTAssertEqual(r.a.end, .done)
        XCTAssertEqual(Array(r.a.sent.values), [.committed])
        XCTAssertNil(try b.adapter.snapshot(gone), "the adapter is never asked to write it")
        XCTAssertEqual(try b.adapter.totalApplies(), 0)
        let ledger = SyncTrashLedger(store: b.store, adapter: b.adapter, now: Date.init)
        XCTAssertNil(try ledger.marker(doc: gone), "nothing in the Papelera")
        XCTAssertTrue(try ledger.trashed().isEmpty)
        XCTAssertFalse(b.hooks.events.contains { if case .trashed = $0 { true } else { false } })
        XCTAssertEqual(try b.store.heads(doc: gone).map(\.rev), try a.store.heads(doc: gone).map(\.rev))
        let again = await Sessions.run(b, a)
        XCTAssertEqual(again.a.end, .done)
        XCTAssertTrue(again.a.sent.isEmpty && again.b.sent.isEmpty, "both compare equal")
    }
}

extension SessionFixRound2Tests {
    // MARK: A revoked selection keeps no staged bytes

    static let big = Data((0..<600_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })

    func testARevokeMidDataLeavesNoStagedBytesOrPendingRows() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "a1", image: Self.big)
        let store = b.store, peer = a.pin
        final class Once: @unchecked Sendable { var done = false }
        let once = Once()
        b.hooks.onEvent = { e in
            if case .transferred = e, !once.done, var g = try? store.grants(peer: peer).first(where: { $0.state == .active }) {
                once.done = true
                g.state = .revoked
                try? store.saveGrant(g)
            }
        }
        let r = await Sessions.run(a, b)
        XCTAssertEqual(r.b.end, .cancelled)
        XCTAssertEqual(b.stagedBytes(), 0, "no bytes of a revoked selection stay staged")
        XCTAssertEqual(try b.store.pendingTransfers(peer: a.pin), [])
    }

    func testAHostRevokeBetweenRoundsDropsTheInterruptedTransferOnTheNextRound() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "a1", image: Self.big)
        let cut = await Sessions.run(a, b, faultsA: .init(closeBeforeBinary: 3))
        XCTAssertNotEqual(cut.b.end, .done)
        XCTAssertGreaterThan(b.stagedBytes(), 0, "a resumable prefix is kept while the grant is active")
        XCTAssertFalse(try b.store.pendingTransfers(peer: a.pin).isEmpty)
        var g = try XCTUnwrap(try b.activeGrant(a))
        g.state = .revoked
        try b.store.saveGrant(g)
        let next = await Sessions.run(a, b)
        XCTAssertEqual(next.b.end, .done)
        XCTAssertEqual(b.stagedBytes(), 0)
        XCTAssertEqual(try b.store.pendingTransfers(peer: a.pin), [])
    }
}

extension SessionFixRound2Tests {
    // MARK: A key change keeps held plans retryable

    func testReplacingAPeersKeyDropsItsNonFinalReceiptsSoTheSamePlanIsDecidedAgain() throws {
        try a.trust(b)
        let held = SyncIDs.label("plan:held"), done = SyncIDs.label("plan:done")
        let doc = SyncIDs.label("doc:x"), head = SyncIDs.label("rev:x"), hash = SHA256Hex.digest(of: Data([1]))
        try a.store.saveReceipt(SyncStoredReceipt(plan: held, peer: b.pin, doc: doc, head: head, manifestHash: hash,
                                                  outcome: .conflict(heads: [SyncIDs.label("rev:mine"), head]), at: Date()))
        try a.store.saveReceipt(SyncStoredReceipt(plan: done, peer: b.pin, doc: doc, head: SyncIDs.label("rev:y"), manifestHash: hash,
                                                  outcome: .committed, at: Date()))
        // B re-pairs with a new key (same installation): trust replaces the old pin.
        let newPin = SHA256Hex.digest(of: Data("b-new-key".utf8))
        try a.store.trust(SyncPeer(pin: newPin, installation: SyncIDs.label("installation:b"), name: "b", platform: .mac,
                                   pairedAt: Date(timeIntervalSince1970: 0)))
        XCTAssertNil(try a.store.receipt(plan: held), "a conflict is not final: the plan is decided again")
        XCTAssertEqual(try a.store.receipt(plan: done)?.outcome, .committed, "committed stays final")
        XCTAssertNoThrow(try a.store.saveReceipt(SyncStoredReceipt(plan: held, peer: newPin, doc: doc, head: head, manifestHash: hash,
                                                                   outcome: .committed, at: Date())))
    }
}

extension SessionFixRound2Tests {
    // MARK: A review plan is checked against the receiver's own relation

    /// The sender offers a review (it could not verify the base, as at a relay with partial ancestry) while the
    /// receiver finds a fast-forward: it applies as one instead of storing a review against its own ancestor.
    func testAReviewPlanThatIsAFastForwardHereAppliesWithoutAReview() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "a1")
        _ = await Sessions.run(a, b)
        try a.adapter.setNote(a.doc("a1"), note: SyncIDs.label("note:a1"), text: "editado en A")
        let asReview: @Sendable (SyncMessage) -> SyncMessage = { m in
            guard case .plan(var p) = m, p.base != nil else { return m }
            p.mode = .review
            return .plan(p)
        }
        let r = await Sessions.run(a, b, faultsA: .init(rewrite: asReview))
        XCTAssertEqual(r.a.end, .done)
        XCTAssertEqual(Array(r.a.sent.values), [.committed])
        XCTAssertEqual(try b.store.reviews(), [])
        XCTAssertEqual(try b.store.heads(doc: a.doc("a1")), try a.store.heads(doc: a.doc("a1")))
        XCTAssertEqual(try b.adapter.snapshot(a.doc("a1")), try a.adapter.snapshot(a.doc("a1")))
    }
}
