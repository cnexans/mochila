import Foundation
import XCTest
@testable import MochilaSyncCore

/// One device of a pair: an in-memory store, a note adapter and an injectable clock.
final class TestDevice {
    let name: String
    var store: MemorySyncStore
    var adapter = NoteAdapter()
    var clock = Date(timeIntervalSince1970: 1_800_000_000)
    let pin: SHA256Hex

    init(_ name: String) {
        self.name = name
        store = MemorySyncStore(installation: SyncDerivedID.uuid("installation:\(name)"))
        pin = SHA256Hex.digest(of: Array("pin:\(name)".utf8))
    }

    var reviews: SyncReviewLedger { SyncReviewLedger(store: store, adapter: adapter, now: { [unowned self] in clock }) }
    var trash: SyncTrashLedger { SyncTrashLedger(store: store, adapter: adapter, now: { [unowned self] in clock }) }
    var everything: SyncVisibility { SyncVisibility(documents: Set(adapter.notes.keys)) }

    /// A local edit (or deletion when `text` is nil) committed as a new revision on top of the current head.
    @discardableResult
    func edit(_ doc: WireUUID, _ text: String?, rev: WireUUID = .random()) throws -> SyncStoredRevision {
        if let text { adapter.notes[doc] = text } else { adapter.delete(doc: doc) }
        let parents = try store.heads(doc: doc).map(\.rev)
        return try store.transaction {
            let r = try reviews.commit(doc: doc, rev: rev, parents: parents, author: store.installation(),
                                       visibility: everything, kind: nil)
            if text == nil { try trash.recordDeletion(doc: doc, deletion: rev, affected: [doc]) }
            return r
        }
    }

    /// Receives `revision` from `peer` and applies it as a fast-forward (what the session does for `pull`/`trash`).
    func receive(_ revision: SyncStoredRevision, from peer: TestDevice) throws {
        let bytes = try XCTUnwrap(peer.store.manifest(digest: revision.digest))
        let manifest = try SyncManifestCodec.decode(bytes, expecting: nil)
        try store.transaction {
            if manifest.kind == .delete {
                adapter.delete(doc: revision.doc)
                try trash.recordDeletion(doc: revision.doc, deletion: revision.rev, affected: manifest.affected)
            } else if let record = manifest.records.first {
                let text = String(decoding: try XCTUnwrap(peer.adapter.notes[revision.doc]).utf8, as: UTF8.self)
                XCTAssertEqual(SHA256Hex.digest(of: Array(text.utf8)), record.hash)
                adapter.notes[revision.doc] = text
            }
            try store.saveManifest(bytes, digest: revision.digest)
            try store.saveRevision(revision)
            try store.setHead(doc: revision.doc, rev: revision.rev)
        }
    }

    /// The review-mode plan and staged closure this device sends for its head after WANT_BRANCH.
    func branch(_ doc: WireUUID, for peer: TestDevice) throws -> (SyncMessage.Plan, SyncStagedRevision) {
        let head = try XCTUnwrap(store.heads(doc: doc).first)
        let exported = try adapter.export(doc: doc, rev: head.rev, parents: head.parents, author: head.author,
                                          visibility: everything)
        XCTAssertEqual(exported.digest, head.digest)
        let plan = SyncMessage.Plan(id: SyncDerivedID.uuid("plan:\(name):\(head.rev.string)"), doc: doc,
                                    base: try peer.store.heads(doc: doc).first?.rev, head: head.rev,
                                    epoch: SyncDerivedID.uuid("epoch:1"), manifestHash: exported.digest,
                                    bytes: exported.manifestBytes.count,
                                    requiredTypes: exported.manifest.requiredTypes, mode: .review)
        return (plan, adapter.staged(exported, peer: pin))
    }

    /// Classifies local against the peer's head with both histories (what HEADS/HISTORY give the session).
    func decide(_ doc: WireUUID, against peer: TestDevice) throws -> SyncReconcileAction {
        let remote = try XCTUnwrap(peer.store.heads(doc: doc).first)
        guard let local = try store.heads(doc: doc).first else {
            return SyncReconciler.decide(relation: nil, localKind: nil, remoteKind: remote.kind, marker: nil)
        }
        let records = try store.ancestry(doc: doc, from: local.rev, budget: 4096)
            + peer.store.ancestry(doc: doc, from: remote.rev, budget: 4096)
        let relation = SyncRevisionGraph.classify(local: local.ref, remote: remote.ref, records: records)
        return SyncReconciler.decide(relation: relation, localKind: local.kind, remoteKind: remote.kind,
                                     marker: try trash.markerState(doc: doc))
    }
}

final class ReviewLedgerTests: XCTestCase {
    let doc = SyncDerivedID.uuid("doc:notebook")
    var a: TestDevice!
    var b: TestDevice!

    override func setUp() async throws {
        a = TestDevice("a")
        b = TestDevice("b")
        let base = try a.edit(doc, "base")
        try b.receive(base, from: a)
    }

    /// Both edit offline; A sees the conflict, opens the review and asks for B's branch.
    private func conflict() throws -> SyncReviewRecord {
        try a.edit(doc, "A version")
        try b.edit(doc, "B version")
        XCTAssertEqual(try a.decide(doc, against: b), .review(.divergent))
        XCTAssertEqual(try b.decide(doc, against: a), .review(.divergent))
        let local = try XCTUnwrap(a.store.heads(doc: doc).first).rev
        let remote = try XCTUnwrap(b.store.heads(doc: doc).first).rev
        return try a.reviews.open(doc: doc, localHead: local, remoteHead: remote, peer: b.pin)
    }

    func testResolutionIsRefusedUntilBothInputsAreDurable() throws {
        let review = try conflict()
        XCTAssertEqual(review.state, .waiting)
        XCTAssertEqual(review.id, SyncDerivedID.review(doc: doc, review.remoteHead, review.localHead))
        XCTAssertThrowsError(try a.reviews.resolve(id: review.id, choice: .keepLocal, visibility: a.everything)) {
            XCTAssertEqual($0 as? SyncReconcileError, .waitingForOtherVersion(review: review.id))
        }
        XCTAssertEqual(a.adapter.resolveCalls, 0)
    }

    func testStoredNeverMovesHeadsAndReplayReturnsTheSameReceipt() throws {
        let review = try conflict()
        let headBefore = try a.store.heads(doc: doc)
        let (plan, staged) = try b.branch(doc, for: a)
        let receipt = try a.reviews.storeRemoteInput(plan: plan, revision: staged)
        XCTAssertEqual(receipt.outcome, .stored)
        XCTAssertEqual(try a.store.heads(doc: doc), headBefore)
        XCTAssertNil(try a.store.acknowledgedHead(peer: b.pin, doc: doc))
        XCTAssertEqual(try a.store.review(id: review.id)?.state, .ready)
        XCTAssertNotNil(try a.store.revision(doc: doc, rev: plan.head))
        XCTAssertEqual(a.adapter.reviewInputs[review.id], "B version")

        a.clock += 60
        XCTAssertEqual(try a.reviews.storeRemoteInput(plan: plan, revision: staged), receipt)
        XCTAssertEqual(a.adapter.storeCalls, 1)

        var changed = plan
        changed.bytes += 1
        changed.head = .random()
        XCTAssertThrowsError(try a.reviews.storeRemoteInput(plan: changed, revision: staged)) {
            XCTAssertEqual($0 as? SyncReconcileError, .replayMismatch(plan: plan.id))
        }
        var applyMode = plan
        applyMode.id = .random()
        applyMode.mode = .apply
        XCTAssertThrowsError(try a.reviews.storeRemoteInput(plan: applyMode, revision: staged)) {
            XCTAssertEqual($0 as? SyncReconcileError, .invalidReviewPlan(plan: applyMode.id))
        }
    }

    /// Review round 3: a review plan once answered CONFLICT (the relation was not divergent then) is decided again when
    /// it returns with the same ID; the old CONFLICT receipt is not replayed and the review input is stored.
    func testAConflictReceiptIsNotReplayedForAReviewPlan() throws {
        let review = try conflict()
        let (plan, staged) = try b.branch(doc, for: a)
        try a.store.saveReceipt(SyncStoredReceipt(plan: plan.id, peer: b.pin, doc: doc, head: plan.head,
                                                  manifestHash: plan.manifestHash,
                                                  outcome: .conflict(heads: [review.localHead, plan.head]), at: a.clock))
        XCTAssertEqual(try a.reviews.storeRemoteInput(plan: plan, revision: staged).outcome, .stored)
        XCTAssertEqual(try a.store.review(id: review.id)?.state, .ready)
        XCTAssertEqual(try a.store.receipt(plan: plan.id)?.outcome, .stored)
    }

    func testInterruptedWantBranchResumesAtTheNextEncounter() throws {
        let review = try conflict()
        let (plan, staged) = try b.branch(doc, for: a)
        a.adapter.failNextStore = true
        XCTAssertThrowsError(try a.reviews.storeRemoteInput(plan: plan, revision: staged))
        XCTAssertNil(try a.store.receipt(plan: plan.id))
        XCTAssertEqual(try a.store.review(id: review.id)?.state, .waiting)
        XCTAssertNil(try a.store.revision(doc: doc, rev: plan.head))

        // Next encounter: B is asked again and the copy completes.
        XCTAssertEqual(try a.reviews.storeRemoteInput(plan: plan, revision: staged).outcome, .stored)
        XCTAssertEqual(try a.store.review(id: review.id)?.state, .ready)
    }

    /// PRD «Conflicto sin conexión»: capture both versions, disconnect, restart, resolve offline, reconnect; the retry
    /// creates no extra copy.
    func testOfflineConflictResolvesAfterRestartWithoutExtraCopies() throws {
        let review = try conflict()
        let (planB, stagedB) = try b.branch(doc, for: a)
        _ = try a.reviews.storeRemoteInput(plan: planB, revision: stagedB)
        // B also captures A's version.
        let reviewB = try b.reviews.open(doc: doc, localHead: planB.head, remoteHead: review.localHead, peer: a.pin)
        XCTAssertEqual(reviewB.id, review.id, "both sides key the review by doc and unordered pair")
        let (planA, stagedA) = try a.branch(doc, for: b)
        _ = try b.reviews.storeRemoteInput(plan: planA, revision: stagedA)

        // Disconnect and restart A's process: only durable state survives.
        a.store = a.store.restarted()
        let pending = try a.reviews.pending()
        XCTAssertEqual(pending.map(\.id), [review.id])
        XCTAssertEqual(pending.first?.state, .ready)

        let resolution = try a.reviews.resolve(id: review.id, choice: .keepRemote, visibility: a.everything)
        XCTAssertEqual(resolution.revision.parents, [review.localHead, review.remoteHead].sorted())
        XCTAssertEqual(try a.store.heads(doc: doc).first?.rev, resolution.revision.rev)
        XCTAssertEqual(a.adapter.notes[doc], "B version")
        XCTAssertNil(resolution.fork)

        // A retry (for example after a crash before the UI saw the result) returns the same resolution.
        XCTAssertEqual(try a.reviews.resolve(id: review.id, choice: .keepRemote, visibility: a.everything), resolution)
        XCTAssertEqual(a.adapter.resolveCalls, 1)
        XCTAssertEqual(a.adapter.notes.count, 1)

        // Reconnect: B fast-forwards to the resolution, and both then agree.
        b.adapter.notes[doc] = a.adapter.notes[doc]
        try b.store.saveRevision(try XCTUnwrap(a.store.revision(doc: doc, rev: review.localHead)))
        XCTAssertEqual(try b.decide(doc, against: a), .pull)
        try b.receive(resolution.revision, from: a)
        XCTAssertEqual(try b.decide(doc, against: a), .acknowledge)
    }

    func testKeepBothForksUnderAStableDocumentID() throws {
        let review = try conflict()
        let (plan, staged) = try b.branch(doc, for: a)
        _ = try a.reviews.storeRemoteInput(plan: plan, revision: staged)
        let resolution = try a.reviews.resolve(id: review.id, choice: .keepBoth, visibility: a.everything)
        let fork = try XCTUnwrap(resolution.fork)
        let installation = try a.store.installation()
        XCTAssertEqual(fork.doc, SyncDerivedID.fork(installation: installation, review: review.id))
        XCTAssertEqual(try a.store.logicalID(kind: SyncReviewLedger.forkMapping, local: review.id.string), fork.doc)
        XCTAssertEqual(fork.parents, [])
        XCTAssertEqual(a.adapter.notes[doc], "A version")
        XCTAssertEqual(a.adapter.notes[fork.doc], "B version")
        XCTAssertEqual(try a.store.heads(doc: fork.doc).first?.rev, fork.rev)
        XCTAssertEqual(try a.reviews.resolve(id: review.id, choice: .keepBoth, visibility: a.everything), resolution)

        // The two notebooks replicate independently: B has never seen the fork and pulls it as new content.
        XCTAssertEqual(try b.decide(fork.doc, against: a), .pull)
        try b.receive(fork, from: a)
        XCTAssertEqual(b.adapter.notes[fork.doc], "B version")
        XCTAssertEqual(try b.decide(fork.doc, against: a), .acknowledge)
    }

    func testForkOutsideRecursiveScopeStaysLocalAndRevocationKeepsReviews() throws {
        let review = try conflict()
        let (plan, staged) = try b.branch(doc, for: a)
        _ = try a.reviews.storeRemoteInput(plan: plan, revision: staged)
        let fork = try XCTUnwrap(try a.reviews.resolve(id: review.id, choice: .keepBoth, visibility: a.everything).fork)

        let epoch = SyncDerivedID.uuid("epoch:1")
        let onlyNotebook = SyncGrant(peer: b.pin, epoch: epoch, outgoing: [.init(id: doc, recursive: false)],
                                     incoming: [], state: .active, updatedAt: a.clock)
        try a.store.saveGrant(onlyNotebook)
        XCTAssertTrue(try a.reviews.propagates(doc: doc, peer: b.pin))
        XCTAssertFalse(try a.reviews.propagates(doc: fork.doc, peer: b.pin))

        var library = onlyNotebook
        library.outgoing = [.init(id: a.adapter.library, recursive: true)]
        try a.store.saveGrant(library)
        XCTAssertTrue(try a.reviews.propagates(doc: fork.doc, peer: b.pin))

        // Revocation stops propagation; B's open review and its saved versions stay and resolve offline.
        let reviewB = try b.reviews.open(doc: doc, localHead: plan.head, remoteHead: review.localHead, peer: a.pin)
        let (planA, stagedA) = try a.branch(doc, for: b)
        _ = try b.reviews.storeRemoteInput(plan: planA, revision: stagedA)
        try b.store.saveGrant(SyncGrant(peer: a.pin, epoch: epoch, outgoing: [.init(id: doc, recursive: false)],
                                        incoming: [], state: .revoked, updatedAt: b.clock))
        XCTAssertFalse(try b.reviews.propagates(doc: doc, peer: a.pin))
        XCTAssertEqual(try b.reviews.pending().map(\.id), [reviewB.id])
        XCTAssertNoThrow(try b.reviews.resolve(id: reviewB.id, choice: .keepLocal, visibility: b.everything))
    }

    func testLocalWorkAdvancingRecomputesAgainstTheLatestHead() throws {
        let review = try conflict()
        let (plan, staged) = try b.branch(doc, for: a)
        _ = try a.reviews.storeRemoteInput(plan: plan, revision: staged)
        let newer = try a.edit(doc, "A version, later")
        let recomputed = try a.reviews.open(doc: doc, localHead: newer.rev, remoteHead: plan.head, peer: b.pin)
        XCTAssertEqual(recomputed.id, review.id)
        XCTAssertEqual(recomputed.localHead, newer.rev)
        XCTAssertEqual(recomputed.state, .ready, "the remote input is still durable")
        XCTAssertEqual(try a.reviews.pending().count, 1)

        // The peer's branch advanced too: the new remote input must be captured again.
        let laterB = try b.edit(doc, "B version, later")
        let waiting = try a.reviews.open(doc: doc, localHead: newer.rev, remoteHead: laterB.rev, peer: b.pin)
        XCTAssertEqual(waiting.state, .waiting)
        XCTAssertThrowsError(try a.reviews.resolve(id: waiting.id, choice: .keepLocal, visibility: a.everything))

        let (plan2, staged2) = try b.branch(doc, for: a)
        _ = try a.reviews.storeRemoteInput(plan: plan2, revision: staged2)
        let resolution = try a.reviews.resolve(id: waiting.id, choice: .keepLocal, visibility: a.everything)
        XCTAssertEqual(resolution.revision.parents, [newer.rev, laterB.rev].sorted())
        XCTAssertEqual(a.adapter.notes[doc], "A version, later")
    }

    func testUnknownBaseGoesToReview() throws {
        // B holds an unrelated history for the same document ID (for example after a reinstall without history).
        let c = TestDevice("c")
        try c.edit(doc, "C only")
        XCTAssertEqual(try a.decide(doc, against: c), .review(.unknownBase))
    }
}
