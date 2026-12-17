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

    // MARK: Capacity per plan

    func testAPlanTooLargeForTheReceiverIsDeferredAndTheOthersStillSync() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "small")
        try seed(a, "big", image: Data(repeating: 7, count: 600_000))
        try seed(b, "fromB")
        b.free.bytes = 100_000
        let r = await Sessions.run(a, b)
        XCTAssertEqual(r.a.end, .done)
        XCTAssertEqual(r.b.end, .done)
        XCTAssertEqual(outcomes(r.a, a.doc("small"), r), [.committed])
        XCTAssertEqual(outcomes(r.a, a.doc("big"), r), [.rejected(.noSpace)], "deferred, not the whole batch")
        XCTAssertEqual(outcomes(r.a, b.doc("fromB"), r), [.committed], "the other direction still syncs")
        XCTAssertNotNil(try b.adapter.snapshot(a.doc("small")))
        XCTAssertNil(try b.adapter.snapshot(a.doc("big")))
        guard case .capacity(let local, _)? = b.hooks.events.first(where: { if case .capacity = $0 { true } else { false } }) else {
            return XCTFail("no capacity event")
        }
        XCTAssertFalse(local.ready, "CAPACITY still reports the whole batch («Sin espacio»)")
        b.free.bytes = 1 << 40
        let later = await Sessions.run(a, b)
        XCTAssertEqual(Array(later.a.sent.values), [.committed])
        XCTAssertNotNil(try b.adapter.snapshot(a.doc("big")))
    }

    func testAHostileObjectsTotalSaturatesInsteadOfTrapping() {
        let huge = [SyncMessage.ObjectEntry(hash: SHA256Hex.digest(of: Data([1])), bytes: Int.max),
                    SyncMessage.ObjectEntry(hash: SHA256Hex.digest(of: Data([2])), bytes: Int.max)]
        XCTAssertEqual(SessionRunner.total(huge), Int.max)
        XCTAssertEqual(SessionRunner.maxListEntries, 100_000)
    }

    // MARK: Scope arbitration and proposals

    /// Overlapping roots (the library and a document inside it) inventory and transfer each document once.
    func testOverlappingRootsSendEachDocumentOnce() async throws {
        try seed(a, "a1")
        try seed(a, "a2")
        try Sessions.grantAll(a, b, also: [a.doc("a1")])
        let r = await Sessions.run(a, b)
        XCTAssertEqual(r.a.end, .done)
        let heads = r.aMessages.flatMap { m -> [WireUUID] in if case .heads(let h) = m { return h.entries.map(\.doc) } else { return [] } }
        XCTAssertEqual(heads.sorted(), [a.doc("a1"), a.doc("a2")].sorted(), "each document listed once")
        XCTAssertEqual(Array(r.a.sent.values), [.committed, .committed])
        XCTAssertNotNil(try b.adapter.snapshot(a.doc("a1")))
        XCTAssertNotNil(try b.adapter.snapshot(a.doc("a2")))
        let again = await Sessions.run(a, b)
        XCTAssertTrue(again.a.sent.isEmpty && again.b.sent.isEmpty)
    }

    func testANarrowingNeverWidensARootToRecursive() {
        let f = SyncIDs.label("folder")
        typealias R = SyncMessage.SubscribeRoot
        XCTAssertTrue(SessionRunner.coveredByName([R(id: f, recursive: false)], by: [R(id: f, recursive: true)]))
        XCTAssertFalse(SessionRunner.coveredByName([R(id: f, recursive: true)], by: [R(id: f, recursive: false)]),
                       "a peer cannot widen a root to recursive through narrowing")
        XCTAssertTrue(SessionRunner.coveredByName([], by: [R(id: f, recursive: true)]))
    }

    func testTheProposerAdoptsExactlyTheRootsItSent() async throws {
        try a.trust(b)
        try b.trust(a)
        try seed(a, "kept")
        try seed(a, "gone")
        let roots = [a.doc("gone"), a.doc("kept")].sorted().map { SyncMessage.SubscribeRoot(id: $0, recursive: false) }
        try a.store.saveGrant(SyncGrant(peer: b.pin, epoch: Sessions.epoch, outgoing: roots, incoming: [], state: .proposed,
                                        updatedAt: Date()))
        // Deleted after the proposal was saved: the adapter no longer lists it, so it is not sent.
        try a.adapter.deleteDoc(a.doc("gone"))
        let r = await Sessions.run(a, b)
        XCTAssertEqual(r.a.end, .done)
        XCTAssertEqual(try a.activeGrant(b)?.outgoing.map(\.id), [a.doc("kept")])
        XCTAssertEqual(try b.activeGrant(a)?.incoming.map(\.id), [a.doc("kept")])
    }

    func testAReceiverRevokeMidObjectSendsScopeRevokeThenCancel() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "a1", image: Data((0..<900_000).map { UInt8(truncatingIfNeeded: $0 &* 13) }))
        let store = b.store, peer = a.pin
        b.hooks.onEvent = { e in
            if case .transferred = e, var g = try? store.grants(peer: peer).first(where: { $0.state == .active }) {
                g.state = .revoked
                try? store.saveGrant(g)
            }
        }
        let r = await Sessions.run(a, b)
        XCTAssertEqual(r.b.end, .cancelled)
        XCTAssertLessThan(r.b.bytesIn, 900_000, "the receiver stops reading the object it no longer accepts")
        let tail = Array(r.bMessages.suffix(2))
        XCTAssertEqual(tail.first, .scope(SyncMessage.Scope(epoch: Sessions.epoch, state: .revoke)), "\(tail)")
        if case .cancel? = tail.last {} else { XCTFail("CANCEL follows SCOPE(revoke): \(tail)") }
        XCTAssertNil(try b.adapter.snapshot(a.doc("a1")))
    }

    /// A local edit made after the round's capture is never mistaken for the side effect of another document's apply:
    /// the peer's plan for the edited document is stale and the edit survives (engine fix round 1).
    func testALocalEditUnderASideEffectIsNotOverwritten() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "x")
        try seed(a, "y")
        _ = await Sessions.run(a, b)
        let x = a.doc("x"), y = a.doc("y")
        try a.adapter.setNote(x, note: SyncIDs.label("note:x"), text: "A x")
        try a.adapter.setNote(y, note: SyncIDs.label("note:y"), text: "A y")
        b.adapter.applyTouches = [x: [y], y: [x]]
        final class State: @unchecked Sendable { var docs: [WireUUID: WireUUID] = [:]; var edited: WireUUID? }
        let state = State(), adapter = b.adapter
        b.hooks.onEvent = { e in
            switch e {
            case .planned(let plan, let doc, .incoming, _, _): state.docs[plan] = doc
            case .transferred(let plan, _, _) where state.edited == nil:
                // While the first document transfers, the user edits the other one on this device.
                let other = state.docs[plan] == x ? y : x
                state.edited = other
                try? adapter.setNote(other, note: SyncIDs.label("note:local"), text: "local B")
            default: break
            }
        }
        let r = await Sessions.run(a, b)
        b.hooks.onEvent = nil
        XCTAssertEqual(r.b.end, .done)
        let edited = try XCTUnwrap(state.edited)
        XCTAssertEqual(try b.adapter.snapshot(edited)?.contains { $0.contains("local B") }, true, "the local edit survives")
        XCTAssertEqual(r.a.sent.values.filter { $0 == .rejected(.staleBase) }.count, 1)
        XCTAssertEqual(r.a.sent.values.filter { $0 == .committed }.count, 1)
    }

    private func diverge(_ d: WireUUID) async throws {
        try Sessions.grantAll(a, b)
        try a.adapter.createDoc(d, title: "D")
        _ = await Sessions.run(a, b)
        try a.adapter.setNote(d, note: SyncIDs.label("note:d"), text: "desde A")
        try b.adapter.setNote(d, note: SyncIDs.label("note:d"), text: "desde B")
        _ = await Sessions.run(a, b)
        XCTAssertEqual(try SyncReviewLedger(store: a.store, adapter: a.adapter).pending().count, 1)
        XCTAssertEqual(try SyncReviewLedger(store: b.store, adapter: b.adapter).pending().count, 1)
    }

    private func everything(_ p: TestPeer) throws -> SyncVisibility {
        SyncVisibility(documents: Set(try p.adapter.documents(in: [SyncMessage.SubscribeRoot(id: p.library, recursive: true)])))
    }

    /// One side resolves; the other fast-forwards to that resolution and its own review closes (it no longer pins the
    /// document or offers a resolution that would drop the head).
    func testAFastForwardToThePeersResolutionClosesTheReview() async throws {
        let d = a.doc("d")
        try await diverge(d)
        let ledgerA = SyncReviewLedger(store: a.store, adapter: a.adapter)
        let resA = try ledgerA.resolve(id: try ledgerA.pending()[0].id, choice: .keepLocal, visibility: everything(a))
        let r = await Sessions.run(a, b)
        XCTAssertEqual(r.b.end, .done)
        XCTAssertEqual(try b.store.heads(doc: d).first?.rev, resA.revision.rev)
        let ledgerB = SyncReviewLedger(store: b.store, adapter: b.adapter)
        XCTAssertEqual(try ledgerB.pending(), [])
        XCTAssertEqual(try ledgerB.pinnedDocuments(), [])
        // A late resolve of the closed review returns the head that superseded it and moves nothing.
        let review = try XCTUnwrap(try b.store.reviews().first { $0.doc == d })
        XCTAssertEqual(try ledgerB.resolve(id: review.id, choice: .keepLocal, visibility: everything(b)).revision.rev,
                       resA.revision.rev)
        XCTAssertEqual(try b.store.heads(doc: d).first?.rev, resA.revision.rev)
        let again = await Sessions.run(a, b)
        XCTAssertTrue(again.a.sent.isEmpty && again.a.received.isEmpty, "no new review ping-pong")
    }

    /// A local edit captured after the review opened stays in the resolution's ancestry.
    func testResolvingAfterALocalEditKeepsTheCurrentHeadAsParent() async throws {
        let d = a.doc("d")
        try await diverge(d)
        try b.adapter.setNote(d, note: SyncIDs.label("note:later"), text: "después")
        _ = await Sessions.run(a, b)  // captures the edit as a new head on B
        let edited = try XCTUnwrap(try b.store.heads(doc: d).first?.rev)
        let ledgerB = SyncReviewLedger(store: b.store, adapter: b.adapter)
        let review = try XCTUnwrap(try ledgerB.pending().first)
        let res = try ledgerB.resolve(id: review.id, choice: .keepLocal, visibility: everything(b))
        XCTAssertTrue(res.revision.parents.contains(edited), "\(res.revision.parents) keeps \(edited)")
        XCTAssertTrue(res.revision.parents.contains(review.remoteHead))
        let r = await Sessions.run(a, b)
        XCTAssertEqual(try a.store.heads(doc: d).first?.rev, res.revision.rev, "A fast-forwards to the resolution")
        XCTAssertEqual(Array(r.a.received.values), [.committed])
        XCTAssertEqual(try SyncReviewLedger(store: a.store, adapter: a.adapter).pending(), [])
    }

    /// Control lists are paged by encoded size as well as by count: 150 individually selected documents with long
    /// titles, and one title far above the JSON frame limit, still make a valid proposal (titles are display-only and
    /// capped at 512 UTF-8 bytes).
    func testAProposalWithLongTitlesIsPagedBySize() async throws {
        try a.trust(b)
        try b.trust(a)
        var docs: [WireUUID] = []
        for i in 0..<150 {
            let d = a.doc("t\(i)")
            try a.adapter.createDoc(d, title: String(repeating: "ñ", count: 300) + "\(i)")
            docs.append(d)
        }
        let huge = a.doc("huge")
        try a.adapter.createDoc(huge, title: String(repeating: "x", count: 70_000))
        docs.append(huge)
        try a.store.saveGrant(SyncGrant(peer: b.pin, epoch: SyncIDs.label("epoch:titles"),
                                        outgoing: docs.map { SyncMessage.SubscribeRoot(id: $0, recursive: false) },
                                        incoming: [], state: .proposed, updatedAt: Date()))
        let r = await Sessions.run(a, b)
        XCTAssertEqual(r.a.end, .done)
        XCTAssertEqual(r.b.end, .done)
        let proposal = try XCTUnwrap(b.hooks.proposals.first)
        XCTAssertEqual(Set(proposal.incoming.map(\.id)), Set(docs))
        XCTAssertEqual(proposal.incoming.first { $0.id == huge }?.title.utf8.count, 512)
        XCTAssertGreaterThan(r.aSent.filter { $0.kind == .json && (try? SyncMessageCodec.decode($0.body))?.type == .roots }.count, 1)
        XCTAssertEqual(try b.activeGrant(a)?.epoch, SyncIDs.label("epoch:titles"))
    }
}
