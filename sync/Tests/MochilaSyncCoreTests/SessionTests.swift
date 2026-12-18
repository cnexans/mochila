import Foundation
import XCTest
@testable import MochilaSyncCore

/// The session engine over the in-memory transport with the fake adapter (twin of SessionTest.kt).
final class SessionTests: XCTestCase {
    var root: URL!
    var a: TestPeer!
    var b: TestPeer!

    override func setUpWithError() throws {
        root = try Sessions.tempRoot()
        a = try TestPeer("a", root: root)
        b = try TestPeer("b", root: root)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    static let big = Data((0..<600_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })

    func seed(_ p: TestPeer, _ label: String, note: String = "hola", image: Data? = nil) throws {
        let d = p.doc(label)
        try p.adapter.createDoc(d, title: "Doc " + label)
        try p.adapter.setNote(d, note: SyncIDs.label("note:" + label), text: note)
        if let image { try p.adapter.addImage(d, image: SyncIDs.label("image:" + label), bytes: image) }
    }

    func assertConverged(_ x: TestPeer, _ y: TestPeer, file: StaticString = #filePath, line: UInt = #line) throws {
        let docs = Set(try x.adapter.allDocs()).union(try y.adapter.allDocs())
        for d in docs {
            XCTAssertEqual(try x.adapter.snapshot(d), try y.adapter.snapshot(d), "doc \(d)", file: file, line: line)
            XCTAssertEqual(try x.store.heads(doc: d).map(\.rev), try y.store.heads(doc: d).map(\.rev), file: file, line: line)
        }
    }

    func testFirstSyncTransfersBothWaysAndARepeatMovesNoPayload() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "a1", image: Self.big)
        try seed(b, "b1")
        let r = await Sessions.run(a, b)
        XCTAssertEqual(r.a.end, .done)
        XCTAssertEqual(r.b.end, .done)
        XCTAssertEqual(Array(r.a.sent.values), [.committed])
        XCTAssertEqual(Array(r.a.received.values), [.committed])
        XCTAssertGreaterThan(r.b.bytesIn, 600_000)
        try assertConverged(a, b)
        let head = try a.store.heads(doc: a.doc("a1")).first!.rev
        XCTAssertEqual(try a.store.acknowledgedHead(peer: b.pin, doc: a.doc("a1")), head)
        let again = await Sessions.run(a, b)
        XCTAssertEqual(again.a.end, .done)
        XCTAssertEqual([again.a.bytesIn, again.a.bytesOut, again.b.bytesIn, again.b.bytesOut], [0, 0, 0, 0])
        XCTAssertFalse(again.all.contains { if case .plan = $0 { return true } else { return false } })
        XCTAssertEqual(try b.adapter.applyCount(doc: a.doc("a1"), rev: head), 1)
    }

    // MARK: Negotiate

    func testWrongAppOrAdapterIsIncompatibleBeforeAnyMetadata() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "a1")
        for change in [{ (p: TestPeer) in p.app = "otra" }, { (p: TestPeer) in p.adapterVersion = 2 }] {
            change(b)
            let r = await Sessions.run(a, b)
            XCTAssertEqual(r.a.end, .error(.incompatible))
            XCTAssertEqual(r.all.filter(\.isMetadata), [], "only HELLO and ERROR frames")
            XCTAssertTrue(r.aMessages.contains(.error(SyncMessage.ErrorReport(code: .incompatible, id: nil))))
            b.app = "fake"
            b.adapterVersion = 1
        }
    }

    func testAnUnpairedPeerGetsUnauthorizedBeforeAnyMetadata() async throws {
        try a.trust(b)
        let r = await Sessions.run(a, b)
        XCTAssertEqual(r.b.end, .error(.unauthorized))
        XCTAssertEqual(r.bMessages.filter(\.isMetadata), [], "the side that does not trust its peer discloses nothing")
    }

    // MARK: Grants

    func propose(_ p: TestPeer, to q: TestPeer, epoch: String, roots: [WireUUID]) throws {
        let prior = try p.activeGrant(q)
        try p.store.saveGrant(SyncGrant(peer: q.pin, epoch: SyncIDs.label(epoch),
                                        outgoing: roots.map { SyncMessage.SubscribeRoot(id: $0, recursive: $0 == p.library) },
                                        incoming: prior?.incoming ?? [], state: .proposed, updatedAt: Date()))
    }

    func testAProposalActivatesOnlyAfterBothApprovals() async throws {
        try a.trust(b)
        try b.trust(a)
        try seed(a, "a1")
        try propose(a, to: b, epoch: "epoch:p", roots: [a.library])
        b.hooks.approve = false
        let declined = await Sessions.run(a, b)
        XCTAssertEqual(declined.a.end, .done)
        XCTAssertEqual(b.hooks.proposals.map(\.epoch), [SyncIDs.label("epoch:p")])
        XCTAssertEqual(b.hooks.proposals.first?.incoming.map(\.title), ["Biblioteca"])
        XCTAssertNil(try a.activeGrant(b))
        XCTAssertNil(try b.activeGrant(a))
        XCTAssertFalse(declined.all.contains { if case .heads = $0 { return true } else { return false } })
        XCTAssertNil(try b.adapter.snapshot(a.doc("a1")))

        // Approved, but the connection drops before the proposer's ACTIVE: nothing is active on either side.
        try propose(a, to: b, epoch: "epoch:q", roots: [a.library])
        b.hooks.approve = true
        // A sends HELLO, ROOTS, SUBSCRIBE, SCOPE(propose), SCOPE(revoke), then SCOPE(approve) and SCOPE(active).
        let dropped = await Sessions.run(a, b, faultsA: .init(closeBeforeSend: 6))
        XCTAssertNotEqual(dropped.a.end, .done)
        XCTAssertNil(try a.activeGrant(b))
        XCTAssertNil(try b.activeGrant(a))
        let approvals = b.hooks.proposals.count
        let done = await Sessions.run(a, b)
        XCTAssertEqual(done.a.end, .done)
        XCTAssertEqual(b.hooks.proposals.count, approvals, "an approval already given is not asked again")
        XCTAssertEqual(try a.activeGrant(b)?.epoch, SyncIDs.label("epoch:q"))
        XCTAssertEqual(try b.activeGrant(a)?.epoch, SyncIDs.label("epoch:q"))
        try assertConverged(a, b)
        XCTAssertNotNil(try b.adapter.snapshot(a.doc("a1")))
    }

    func testRevokeOrNarrowingTakesEffectWithoutThePeerAndStopsInventory() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "a1")
        try seed(a, "a2")
        _ = await Sessions.run(a, b)
        try assertConverged(a, b)

        // A narrows to one document on its own: a fresh epoch, effective at once.
        let narrowed = SyncIDs.label("epoch:narrow")
        try a.store.saveGrant(SyncGrant(peer: b.pin, epoch: narrowed, outgoing: [.init(id: a.doc("a1"), recursive: false)],
                                        incoming: [], state: .active, updatedAt: Date()))
        try a.adapter.setNote(a.doc("a2"), note: SyncIDs.label("note:a2"), text: "privado")
        let mismatch = await Sessions.run(a, b)
        XCTAssertEqual(mismatch.a.end, .done)
        XCTAssertFalse(mismatch.all.contains { if case .heads = $0 { return true } else { return false } },
                       "an epoch mismatch suspends inventory")
        XCTAssertEqual(try b.activeGrant(a)?.epoch, narrowed)
        XCTAssertEqual(try b.activeGrant(a).map { SessionRunner.effective($0).map(\.id) }, [a.doc("a1")])
        let next = await Sessions.run(a, b)
        let heads = next.all.flatMap { m -> [WireUUID] in if case .heads(let h) = m { return h.entries.map(\.doc) } else { return [] } }
        XCTAssertEqual(Set(heads), [a.doc("a1")])
        XCTAssertNotEqual(try a.adapter.snapshot(a.doc("a2")), try b.adapter.snapshot(a.doc("a2")))

        // B revokes; A learns it at the next encounter and no inventory is exchanged again.
        var g = try b.activeGrant(a)!
        g.state = .revoked
        try b.store.saveGrant(g)
        let revoked = await Sessions.run(a, b)
        XCTAssertEqual(revoked.a.end, .done)
        XCTAssertNil(try a.activeGrant(b))
        XCTAssertFalse(revoked.all.contains { if case .heads = $0 { return true } else { return false } })
        let later = await Sessions.run(a, b)
        XCTAssertFalse(later.all.contains { if case .heads = $0 { return true } else { return false } })
    }

    func testConcurrentProposalsAreSerializedByTheLowerPin() async throws {
        try a.trust(b)
        try b.trust(a)
        try propose(a, to: b, epoch: "epoch:a", roots: [a.library])
        try propose(b, to: a, epoch: "epoch:b", roots: [b.library])
        let (low, high) = a.pin < b.pin ? (a!, b!) : (b!, a!)
        let first = await Sessions.run(a, b)
        XCTAssertEqual(first.a.end, .done)
        XCTAssertEqual(high.hooks.proposals.count, 1)
        XCTAssertEqual(low.hooks.proposals.count, 0)
        XCTAssertEqual(try low.activeGrant(high)?.epoch, SyncIDs.label(low === a ? "epoch:a" : "epoch:b"))
        XCTAssertEqual(try high.store.grants(peer: low.pin).filter { $0.state == .proposed }.count, 1, "waits for a later round")
        _ = await Sessions.run(a, b)
        XCTAssertEqual(low.hooks.proposals.count, 1)
        XCTAssertEqual(try a.activeGrant(b)?.epoch, try b.activeGrant(a)?.epoch)
        XCTAssertEqual(Set(try a.activeGrant(b).map { SessionRunner.effective($0).map(\.id) } ?? []), [a.library, b.library])
    }

    func testACancelledProposalKeepsThePriorGrant() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "a1")
        try propose(a, to: b, epoch: "epoch:wider", roots: [a.library, a.doc("a1")])
        b.hooks.approve = false
        let r = await Sessions.run(a, b)
        XCTAssertEqual(r.a.end, .done)
        XCTAssertEqual(try a.activeGrant(b)?.epoch, Sessions.epoch)
        XCTAssertEqual(try b.activeGrant(a)?.epoch, Sessions.epoch)
        try assertConverged(a, b)
    }

    func testAPartialRootsPageIsNeverActivated() async throws {
        try a.trust(b)
        try b.trust(a)
        let (ta, tb) = SyncMemoryTransport.pair(initiatorPin: a.pin, responderPin: b.pin)
        let session = b.session()
        async let run = session.run(over: tb)
        try await ta.send(SyncMessageCodec.frame(.hello(.init(v: 1, app: "fake", adapter: 1, features: [], types: SyncFakeAdapter.allTypes, maxBytes: 1000))))
        try await ta.send(SyncMessageCodec.frame(.roots(.init(entries: [.init(id: a.library, kind: .library, title: "x")], last: false))))
        ta.close()
        let summary = await run
        XCTAssertEqual(summary.end, .transport(.closed))
        XCTAssertEqual(b.hooks.proposals.count, 0)
        XCTAssertEqual(try b.store.grants(peer: a.pin), [])
    }

    func testIdleSessionsExpireAfter120Seconds() async throws {
        try a.trust(b)
        let clock = SyncManualClock()
        let (ta, tb) = SyncMemoryTransport.pair(initiatorPin: b.pin, responderPin: a.pin)
        let session = a.session(clock: clock)
        async let run = session.run(over: tb)
        _ = try await ta.receive()  // HELLO
        while clock.sleeperCount == 0 { await Task.yield() }
        clock.advance(seconds: 119)
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(clock.sleeperCount, 1, "still waiting")
        clock.advance(seconds: 1)
        let summary = await run
        XCTAssertEqual(summary.end, .timedOut)
    }

    // MARK: Transfer, apply and recovery

    func testAnInterruptedSessionRetriesWithoutDuplicateCommitsOrLostAcks() async throws {
        // Disconnect before every frame index of either side, then retry once cleanly.
        var k = 0
        var cuts = 0
        while true {
            let base = try Sessions.tempRoot()
            defer { try? FileManager.default.removeItem(at: base) }
            let x = try TestPeer("a", root: base), y = try TestPeer("b", root: base)
            try Sessions.grantAll(x, y)
            try seed(x, "a1", image: Self.big)
            try seed(y, "b1")
            let side = k % 2 == 0
            let faults = SyncFaultTransport.Faults(closeBeforeSend: k / 2)
            let cut = await Sessions.run(x, y, faultsA: side ? faults : .init(), faultsB: side ? .init() : faults)
            if cut.a.end == .done && cut.b.end == .done {
                if !side { break }
                k += 1
                continue
            }
            cuts += 1
            let retry = await Sessions.run(x, y)
            XCTAssertEqual(retry.a.end, .done, "cut \(k)")
            XCTAssertEqual(retry.b.end, .done, "cut \(k)")
            try assertConverged(x, y)
            for (p, q, d) in [(x, y, x.doc("a1")), (y, x, y.doc("b1"))] {
                let head = try p.store.heads(doc: d).first!.rev
                XCTAssertEqual(try q.adapter.applyCount(doc: d, rev: head), 1, "cut \(k)")
                XCTAssertEqual(try p.store.acknowledgedHead(peer: q.pin, doc: d), head, "cut \(k)")
            }
            k += 1
        }
        XCTAssertGreaterThan(cuts, 20)
    }

    func testACrashAfterCommitBeforeCommittedReplaysTheReceipt() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "a1")
        let lost = await Sessions.run(a, b, faultsB: .init(closeBeforeType: .committed))
        XCTAssertNotEqual(lost.a.end, .done)
        let d = a.doc("a1"), head = try a.store.heads(doc: d).first!.rev
        XCTAssertEqual(try b.adapter.applyCount(doc: d, rev: head), 1)
        XCTAssertNil(try a.store.acknowledgedHead(peer: b.pin, doc: d))
        // The next round sees equal heads; the receipt itself replays for the same plan ID.
        let plan = SyncIDs.plan(author: try a.store.installation(), doc: d, base: nil, head: head, mode: .apply)
        XCTAssertEqual(try b.store.receipt(plan: plan)?.outcome, .committed)
        let retry = await Sessions.run(a, b)
        XCTAssertEqual(retry.a.end, .done)
        XCTAssertEqual(try b.adapter.applyCount(doc: d, rev: head), 1)
        XCTAssertEqual(try a.store.acknowledgedHead(peer: b.pin, doc: d), head)
    }

    func testReplayingACommittedPlanReturnsTheStoredReceipt() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "a1")
        let d = a.doc("a1")
        _ = await Sessions.run(a, b, faultsB: .init(closeBeforeType: .committed))
        // B's HEADS hide the document, so A plans the same operation (same plan ID) again.
        let hide: @Sendable (SyncMessage) -> SyncMessage = { m in
            if case .heads(let h) = m { return .heads(.init(entries: h.entries.filter { $0.doc != d }, last: h.last)) }
            return m
        }
        let retry = await Sessions.run(a, b, faultsB: .init(rewrite: hide))
        XCTAssertEqual(retry.a.end, .done)
        XCTAssertEqual(Array(retry.a.sent.values), [.committed])
        XCTAssertEqual(try b.adapter.applyCount(doc: d, rev: try a.store.heads(doc: d).first!.rev), 1, "not reapplied")
    }

    func testACrashBeforeCommitLeavesNothingAndTheRetryApplies() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "a1")
        try seed(a, "a2")
        b.adapter.failApply = true
        let crashed = await Sessions.run(a, b)
        // An adapter failure inside the apply transaction rejects that plan only (rolled back, nothing written) and
        // the round goes on with the other documents.
        XCTAssertEqual(crashed.b.end, .done)
        XCTAssertEqual(Array(crashed.a.sent.values), [.rejected(.invalidObject), .rejected(.invalidObject)])
        XCTAssertNil(try b.adapter.snapshot(a.doc("a1")))
        XCTAssertEqual(try b.store.heads(doc: a.doc("a1")), [])
        b.adapter.failApply = false
        let retry = await Sessions.run(a, b)
        XCTAssertEqual(retry.b.end, .done)
        try assertConverged(a, b)
        XCTAssertEqual(try b.adapter.totalApplies(), 2)
    }

    /// F-033: an adapter that writes and then declines (stale base, deferred) publishes nothing: the engine rolls the
    /// transaction back and answers STALE_BASE; the retry applies once.
    func testAnAdapterThatWritesAndThenDeclinesPublishesNothing() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "a1")
        for outcome in [SyncApplyOutcome.staleBase, .deferred] {
            b.adapter.declineAfterWriting = outcome
            let r = await Sessions.run(a, b)
            XCTAssertEqual(r.b.end, .done)
            XCTAssertEqual(Array(r.a.sent.values), [.rejected(.staleBase)], "\(outcome)")
            XCTAssertNil(try b.adapter.snapshot(a.doc("a1")), "\(outcome)")
            XCTAssertEqual(try b.store.heads(doc: a.doc("a1")), [])
            XCTAssertEqual(try b.adapter.totalApplies(), 0)
        }
        b.adapter.declineAfterWriting = nil
        let retry = await Sessions.run(a, b)
        XCTAssertEqual(retry.b.end, .done)
        try assertConverged(a, b)
        XCTAssertEqual(try b.adapter.totalApplies(), 1)
    }

    func testWantingAnUnauthorizedHashGetsUnauthorizedAndClose() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "a1")
        let stranger = SHA256Hex.digest(of: Data("secret".utf8))
        let r = await Sessions.run(a, b, faultsB: .init(rewrite: { m in
            if case .want(let w) = m { return .want(SyncMessage.Want(hash: stranger, offset: w.offset)) }
            return m
        }))
        XCTAssertEqual(r.a.end, .error(.unauthorized))
        XCTAssertTrue(r.aMessages.contains(.error(SyncMessage.ErrorReport(code: .unauthorized, id: nil))))
        XCTAssertNil(try b.adapter.snapshot(a.doc("a1")))
    }

    func testARevokeMidDataCancelsAndCommitsNothing() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "a1", image: Self.big)
        let store = b.store, peer = a.pin
        b.hooks.onEvent = { e in
            if case .transferred = e, var g = try? store.grants(peer: peer).first(where: { $0.state == .active }) {
                g.state = .revoked
                try? store.saveGrant(g)
            }
        }
        let r = await Sessions.run(a, b)
        XCTAssertEqual(r.b.end, .cancelled)
        XCTAssertEqual(r.a.end, .cancelled)
        XCTAssertTrue(r.bMessages.contains { if case .cancel = $0 { return true } else { return false } })
        XCTAssertNil(try b.adapter.snapshot(a.doc("a1")))
        XCTAssertNil(try a.activeGrant(b), "the revoke reached the peer")
    }

    // MARK: Scope at commit (security review round 1)

    /// H7: a peer whose epoch claims a wider scope pushes a document new to the receiver and outside the receiver's
    /// approved roots. Nothing is written. Since the engine fix round (WIRE «Session engine» 8), a new document outside
    /// every agreed root, recursive or listed, is refused at PLAN time and closes the session with UNAUTHORIZED; the
    /// commit-time recheck (rule 9) stays as a second line for recursive roots.
    func testANewDocumentOutsideTheApprovedRootsIsNeverWritten() async throws {
        try a.trust(b)
        try b.trust(a)
        try seed(a, "shared")
        try seed(a, "private")
        let at = Date(timeIntervalSince1970: 0)
        let shared = [SyncMessage.SubscribeRoot(id: a.doc("shared"), recursive: false)]
        try a.store.saveGrant(SyncGrant(peer: b.pin, epoch: Sessions.epoch, outgoing: [SyncMessage.SubscribeRoot(id: a.library, recursive: true)],
                                        incoming: [], state: .active, updatedAt: at))
        try b.store.saveGrant(SyncGrant(peer: a.pin, epoch: Sessions.epoch, outgoing: [], incoming: shared, state: .active, updatedAt: at))
        let r = await Sessions.run(a, b)
        XCTAssertEqual(r.b.end, .error(.unauthorized))
        XCTAssertNil(try b.adapter.snapshot(a.doc("private")))
        XCTAssertEqual(try b.store.heads(doc: a.doc("private")), [])
        XCTAssertLessThanOrEqual(try b.adapter.totalApplies(), 1, "at most the approved document commits")
    }

    /// The same check under a recursive grant: a document new to the receiver and placed under a granted root commits.
    func testANewDocumentUnderAGrantedRecursiveRootCommits() async throws {
        try a.trust(b)
        try b.trust(a)
        try seed(a, "inside")
        let at = Date(timeIntervalSince1970: 0)
        let lib = [SyncMessage.SubscribeRoot(id: a.library, recursive: true)]
        try a.store.saveGrant(SyncGrant(peer: b.pin, epoch: Sessions.epoch, outgoing: lib, incoming: [], state: .active, updatedAt: at))
        try b.store.saveGrant(SyncGrant(peer: a.pin, epoch: Sessions.epoch, outgoing: [], incoming: lib, state: .active, updatedAt: at))
        let ok = await Sessions.run(a, b)
        XCTAssertEqual(Array(ok.a.sent.values), [.committed])
        XCTAssertNotNil(try b.adapter.snapshot(a.doc("inside")))
    }

    // MARK: Limits (security review round 1)

    /// H3: a DATA header announcing more than the planned `size - offset` is refused before anything is staged.
    func testADataHeaderLongerThanThePlannedSizeIsRefusedBeforeStaging() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "a1", image: Self.big)
        let r = await Sessions.run(a, b, faultsA: .init(rewrite: { m in
            if case .data(let h) = m { return .data(SyncMessage.DataHeader(hash: h.hash, offset: h.offset, length: h.length + 1_000_000)) }
            return m
        }))
        XCTAssertEqual(r.b.end, .error(.protocolViolation))
        XCTAssertEqual(b.stagedBytes(), 0)
        XCTAssertNil(try b.adapter.snapshot(a.doc("a1")))
    }

    func testADataHeaderShorterThanThePlannedSizeIsRefused() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "a1")
        let r = await Sessions.run(a, b, faultsA: .init(rewrite: { m in
            if case .data(let h) = m, h.length > 0 { return .data(SyncMessage.DataHeader(hash: h.hash, offset: h.offset, length: h.length - 1)) }
            return m
        }))
        XCTAssertEqual(r.b.end, .error(.protocolViolation))
        XCTAssertNil(try b.adapter.snapshot(a.doc("a1")))
    }

    func testAManifestOverTheManifestCapIsRejectedWithoutFetching() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "a1")
        b.maxManifestBytes = 64
        let r = await Sessions.run(a, b)
        XCTAssertEqual(r.b.end, .done)
        XCTAssertEqual(Array(r.a.sent.values), [.rejected(.invalidObject)])
        XCTAssertEqual(r.b.bytesIn, 0)
        XCTAssertNil(try b.adapter.snapshot(a.doc("a1")))
    }

    func testTheMailboxReadsAheadAtMostItsCapacity() async throws {
        let box = SyncMailbox(capacity: 2)
        let frame = try SyncFrame(kind: .binary, body: Data([1]))
        let pushed = MailboxCounter()
        let producer = Task {
            for _ in 0..<5 {
                await box.push(.frame(frame))
                pushed.add()
            }
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(box.queued, 2)
        XCTAssertEqual(pushed.value, 2, "the third push waits for room")
        for _ in 0..<5 {
            guard case .frame = await box.next(clock: SyncSystemClock(), timeout: 5) else { return XCTFail("frame") }
        }
        await producer.value
        XCTAssertEqual(pushed.value, 5)
        box.cancel()
        await box.push(.end)
        XCTAssertEqual(box.queued, 0, "a cancelled mailbox drops pushes and never blocks the reader")
    }

    func testACorruptedByteIsInvalidAndKeepsThePriorHead() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "a1")
        _ = await Sessions.run(a, b)
        let d = a.doc("a1")
        let prior = try b.store.heads(doc: d).first!.rev
        try a.adapter.setNote(d, note: SyncIDs.label("note:a1"), text: "cambiado")
        let r = await Sessions.run(a, b, faultsA: .init(corruptBinary: 0))
        XCTAssertEqual(r.a.end, .done)
        XCTAssertEqual(Array(r.a.sent.values), [.rejected(.invalidObject)])
        XCTAssertEqual(try b.store.heads(doc: d).first?.rev, prior)
        let retry = await Sessions.run(a, b)
        XCTAssertEqual(Array(retry.a.sent.values), [.committed])
        try assertConverged(a, b)
    }

    func testResumeUsesTheVerifiedPrefixAndAWrongPrefixRestartsFromZero() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "a1", image: Self.big)
        // Frames: manifest (1), note payload (1), root payload (1), then the 600000-byte image in three frames.
        func wants(_ r: Sessions.Result) -> [Int] {
            r.bMessages.compactMap { if case .want(let w) = $0 { return w.offset } else { return nil } }
        }
        // The images go in full 262144-byte frames; cut right after the first full one.
        final class Cut: @unchecked Sendable {
            var full = false
            func check(_ f: SyncFrame) -> Bool {
                guard f.kind == .binary else { return false }
                if full { return true }
                full = f.body.count == SyncFrameLimits.maxBinaryBody
                return false
            }
        }
        let cut = await Sessions.run(a, b, faultsA: .init(closeWhen: Cut().check))
        XCTAssertNotEqual(cut.a.end, .done)
        XCTAssertEqual(try b.store.pendingTransfers(peer: a.pin).filter { $0.received < $0.bytes }.map(\.received), [262_144])
        let resumed = await Sessions.run(a, b)
        XCTAssertEqual(resumed.b.end, .done)
        XCTAssertTrue(wants(resumed).contains(262_144))
        XCTAssertLessThan(resumed.b.bytesIn, 600_000)
        try assertConverged(a, b)
        XCTAssertEqual(try b.store.pendingTransfers(peer: a.pin), [])

        // Again, but the staged prefix is damaged before the retry.
        try a.adapter.setNote(a.doc("a1"), note: SyncIDs.label("note:a1"), text: "otra vez")
        try a.adapter.addImage(a.doc("a1"), image: SyncIDs.label("image:2"), bytes: Data(Self.big.reversed()))
        _ = await Sessions.run(a, b, faultsA: .init(closeWhen: Cut().check))
        guard let t = try b.store.pendingTransfers(peer: a.pin).first(where: { $0.received < $0.bytes && $0.received > 0 }) else {
            return XCTFail("no partial object")
        }
        let file = b.staging.appendingPathComponent(String(a.pin.string.prefix(16))).appendingPathComponent(SQLSyncStore.stagedName(t.hash))
        var bytes = try Data(contentsOf: file)
        bytes[10] ^= 0xFF
        try bytes.write(to: file)
        let restarted = await Sessions.run(a, b)
        XCTAssertEqual(restarted.b.end, .done)
        let offsets = restarted.bMessages.compactMap { m -> (SHA256Hex, Int)? in
            if case .want(let w) = m { return (w.hash, w.offset) } else { return nil }
        }.filter { $0.0 == t.hash }.map(\.1)
        XCTAssertEqual(offsets, [t.received, 0], "the damaged prefix restarts from 0")
        try assertConverged(a, b)
    }

    func testAMixedDocumentWithOneUnsupportedRecordWaitsForTheUpgrade() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "plain")
        try seed(a, "mixed", image: Data([1, 2, 3]))
        b.adapter.supportedTypes = ["fake.note.v1", "fake.root.v1"]
        let r = await Sessions.run(a, b)
        XCTAssertEqual(r.a.end, .done)
        XCTAssertEqual(r.a.sent.values.map { "\($0)" }.sorted(), ["committed", "rejected(MochilaSyncCore.SyncErrorCode.unsupportedType)"])
        XCTAssertNil(try b.adapter.snapshot(a.doc("mixed")))
        XCTAssertNil(try a.store.acknowledgedHead(peer: b.pin, doc: a.doc("mixed")))
        XCTAssertNotNil(try b.adapter.snapshot(a.doc("plain")))
        b.adapter.supportedTypes = SyncFakeAdapter.allTypes
        let upgraded = await Sessions.run(a, b)
        XCTAssertEqual(Array(upgraded.a.sent.values), [.committed])
        try assertConverged(a, b)
    }

    /// Divergence becomes a durable review on both sides in the same round (review-mode plans, STORED), heads stay;
    /// a later round replays the receipts and moves nothing until the user resolves.
    func testDivergentEditsOpenAReadyReviewOnBothSidesAndKeepBothHeads() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "a1")
        _ = await Sessions.run(a, b)
        let d = a.doc("a1")
        try a.adapter.setNote(d, note: SyncIDs.label("note:a1"), text: "desde A")
        try b.adapter.setNote(d, note: SyncIDs.label("note:a1"), text: "desde B")
        let r = await Sessions.run(a, b)
        XCTAssertEqual(r.a.end, .done)
        XCTAssertEqual(Array(r.a.sent.values), [.stored])
        XCTAssertEqual(Array(r.a.received.values), [.stored])
        XCTAssertTrue(r.all.contains { if case .plan(let p) = $0 { p.mode == .review } else { false } })
        XCTAssertNotEqual(try a.store.heads(doc: d).first?.rev, try b.store.heads(doc: d).first?.rev)
        XCTAssertEqual(try b.adapter.snapshot(d)?.last?.contains("desde B"), true)
        for (x, y) in [(a!, b!), (b!, a!)] {
            let reviews = try SyncReviewLedger(store: x.store, adapter: x.adapter).pending()
            XCTAssertEqual(reviews.map(\.state), [.ready], x.name)
            XCTAssertEqual(reviews.first?.remoteHead, try y.store.heads(doc: d).first?.rev)
        }
        XCTAssertTrue(a.hooks.events.contains { if case .reviewOpened(_, d) = $0 { true } else { false } })
        let again = await Sessions.run(a, b)
        XCTAssertEqual(again.a.end, .done)
        XCTAssertEqual([again.a.bytesIn, again.b.bytesIn], [0, 0], "a replayed review moves nothing")
        XCTAssertEqual(Array(again.a.sent.values), [.stored])
    }

    func testThreeDevicesConvergeWithoutEchoes() async throws {
        let c = try TestPeer("c", root: root)
        try Sessions.grantAll(a, b, epoch: SyncIDs.label("epoch:ab"), also: [c.library])
        try Sessions.grantAll(b, c, epoch: SyncIDs.label("epoch:bc"), also: [a.library])
        try Sessions.grantAll(c, a, epoch: SyncIDs.label("epoch:ca"), also: [b.library])
        try seed(a, "a1")
        _ = await Sessions.run(a, b)
        _ = await Sessions.run(b, c)
        let last = await Sessions.run(c, a)
        XCTAssertEqual(last.a.end, .done)
        XCTAssertEqual([last.a.bytesIn, last.a.bytesOut], [0, 0])
        XCTAssertTrue(last.a.sent.isEmpty && last.a.received.isEmpty)
        let d = a.doc("a1")
        let heads = try [a, b, c].map { try $0.store.heads(doc: d).first?.rev }
        XCTAssertEqual(Set(heads).count, 1)
        // A later edit on C flows back to A and B without creating new revisions on the way.
        try c.adapter.setNote(d, note: SyncIDs.label("note:a1"), text: "desde C")
        _ = await Sessions.run(c, a)
        _ = await Sessions.run(a, b)
        let again = await Sessions.run(b, c)
        XCTAssertTrue(again.a.sent.isEmpty && again.a.received.isEmpty)
        XCTAssertEqual(Set(try [a, b, c].map { try $0.store.heads(doc: d).first?.rev }).count, 1)
        try assertConverged(a, c)
    }

    /// A relay that received a document new still answers for its ancestry: A makes r1..r3, B gets r1, D gets r2, C
    /// gets the document new at r3. B and C then fast-forward instead of failing the round.
    func testMultiHopThroughARelayWithPartialHistoryConverges() async throws {
        let c = try TestPeer("c", root: root), d = try TestPeer("d", root: root)
        try Sessions.grantAll(a, b, epoch: SyncIDs.label("epoch:ab"), also: [c.library, d.library])
        try Sessions.grantAll(b, c, epoch: SyncIDs.label("epoch:bc"), also: [a.library, d.library])
        try Sessions.grantAll(c, a, epoch: SyncIDs.label("epoch:ca"), also: [b.library, d.library])
        try Sessions.grantAll(a, d, epoch: SyncIDs.label("epoch:ad"), also: [b.library, c.library])
        let doc = a.doc("x")
        try a.adapter.createDoc(doc, title: "X")
        try a.adapter.setNote(doc, note: SyncIDs.label("n"), text: "1")
        _ = await Sessions.run(a, b)
        try a.adapter.setNote(doc, note: SyncIDs.label("n"), text: "2")
        _ = await Sessions.run(a, d)
        try a.adapter.setNote(doc, note: SyncIDs.label("n"), text: "3")
        let ac = await Sessions.run(a, c)
        XCTAssertEqual(ac.b.end, .done)
        XCTAssertEqual(try c.store.ancestry(doc: doc, from: try c.store.heads(doc: doc).first!.rev, budget: 10).count, 3,
                       "the new document arrives with its ancestry")
        let bc = await Sessions.run(b, c)
        XCTAssertEqual(bc.a.end, .done)
        XCTAssertEqual(bc.b.end, .done)
        XCTAssertEqual(Array(bc.a.received.values), [.committed])
        XCTAssertEqual(try b.store.heads(doc: doc).first?.rev, try c.store.heads(doc: doc).first?.rev)
        try assertConverged(b, c)
    }

    /// A relay that lacks an ancestor answers ERROR(INVALID_OBJECT, rev); the asker classifies an unknown base and the
    /// round still finishes (the document is reported, not lost), and every other document keeps syncing.
    func testAnAncestorTheRelayDoesNotHoldIsAnUnknownBaseNotAProtocolError() async throws {
        let c = try TestPeer("c", root: root)
        try Sessions.grantAll(a, b, epoch: SyncIDs.label("epoch:ab"), also: [c.library])
        try Sessions.grantAll(b, c, epoch: SyncIDs.label("epoch:bc"), also: [a.library])
        try Sessions.grantAll(c, a, epoch: SyncIDs.label("epoch:ca"), also: [b.library])
        let doc = a.doc("x")
        try a.adapter.createDoc(doc, title: "X")
        try a.adapter.setNote(doc, note: SyncIDs.label("n"), text: "1")
        _ = await Sessions.run(a, b)
        try a.adapter.setNote(doc, note: SyncIDs.label("n"), text: "2")
        _ = await Sessions.run(a, c)
        try a.adapter.setNote(doc, note: SyncIDs.label("n"), text: "3")
        _ = await Sessions.run(a, c)
        // C lost part of its ancestry (as with a relay older than this fix).
        let head = try c.store.heads(doc: doc).first!
        try c.sql.execute("DELETE FROM mochila_sync_revisions WHERE doc = ? AND rev <> ?", [.text(doc.string), .text(head.rev.string)])
        try seed(c, "other")
        let bc = await Sessions.run(b, c)
        XCTAssertEqual(bc.a.end, .done)
        XCTAssertEqual(bc.b.end, .done)
        XCTAssertTrue(bc.bMessages.contains { if case .error(let e) = $0 { return e.code == .invalidObject && e.id != nil } else { return false } })
        XCTAssertNotNil(try b.adapter.snapshot(c.doc("other")), "an independent document still syncs")
        // The unverifiable base goes to review (a stored review input), never applied.
        XCTAssertTrue(bc.a.received.values.contains(.stored), "the unverifiable base is reviewed, not applied: \(bc.a.received)")
    }

    /// F-034: the ancestry walk of documents this device does not hold is bounded per round (historyBudget x 4 WANT_HISTORY
    /// requests) however many documents the peer advertises; the documents still arrive.
    func testTheAncestryWalkOfNewDocumentsIsBoundedPerRound() async throws {
        let c = try TestPeer("c", root: root)
        try Sessions.grantAll(a, b, epoch: SyncIDs.label("epoch:ab"), also: [c.library])
        try Sessions.grantAll(a, c, epoch: SyncIDs.label("epoch:ac"), also: [b.library])
        // Five documents, each with three revisions on A that B has never seen.
        let docs = (0..<5).map { a.doc("x\($0)") }
        for (i, d) in docs.enumerated() { try a.adapter.createDoc(d, title: "X\(i)") }
        for text in ["1", "2", "3"] {
            for d in docs { try a.adapter.setNote(d, note: SyncIDs.label("n"), text: text) }
            _ = await Sessions.run(a, c)
        }
        b.historyBudget = 2
        let r = await Sessions.run(a, b)
        XCTAssertEqual(r.b.end, .done)
        let asked = r.bMessages.filter { if case .wantHistory = $0 { true } else { false } }.count
        XCTAssertEqual(asked, 2 * SessionRunner.newAncestryFactor, "the walk stops at the per-round bound")
        for d in docs { XCTAssertEqual(try b.store.heads(doc: d).first?.rev, try a.store.heads(doc: d).first?.rev) }
    }

    /// F-032: a review-mode plan keeps the remote ancestry it fetched with WANT_HISTORY, as an apply does, so this
    /// device can later serve the stored remote revision's parents to a third device (relay duty).
    func testAReviewKeepsTheRemoteAncestryItFetched() async throws {
        let c = try TestPeer("c", root: root)
        try Sessions.grantAll(a, b, epoch: SyncIDs.label("epoch:ab"), also: [c.library])
        try Sessions.grantAll(a, c, epoch: SyncIDs.label("epoch:ac"), also: [b.library])
        let doc = a.doc("x")
        try a.adapter.createDoc(doc, title: "X")
        try a.adapter.setNote(doc, note: SyncIDs.label("n"), text: "1")
        _ = await Sessions.run(a, b)
        // Two more revisions on A that B never sees (each round with C captures one).
        try a.adapter.setNote(doc, note: SyncIDs.label("n"), text: "2")
        _ = await Sessions.run(a, c)
        try a.adapter.setNote(doc, note: SyncIDs.label("n"), text: "3")
        _ = await Sessions.run(a, c)
        try b.adapter.setNote(doc, note: SyncIDs.label("n"), text: "b")
        let r = await Sessions.run(a, b)
        XCTAssertEqual(r.b.end, .done)
        XCTAssertEqual(Array(r.a.sent.values), [.stored], "divergent: the remote input is stored for review")
        let remote = try XCTUnwrap(try a.store.heads(doc: doc).first?.rev)
        XCTAssertEqual(try b.store.ancestry(doc: doc, from: remote, budget: 10).count, 3,
                       "the stored remote revision keeps its fetched ancestry")
    }

    /// Rounds with two peers start together after one edit: the edit becomes one revision, never two siblings.
    func testConcurrentRoundsWithTwoPeersCaptureOneRevisionPerEdit() async throws {
        let c = try TestPeer("c", root: root)
        try Sessions.grantAll(a, b, epoch: SyncIDs.label("epoch:ab"), also: [c.library])
        try Sessions.grantAll(a, c, epoch: SyncIDs.label("epoch:ac"), also: [b.library])
        let d = a.doc("x")
        try a.adapter.createDoc(d, title: "X")
        for i in 0..<10 {
            try a.adapter.setNote(d, note: SyncIDs.label("n"), text: "v\(i)")
            async let r1 = Sessions.run(a, b)
            async let r2 = Sessions.run(a, c)
            _ = await (r1, r2)
            let ha = try a.store.heads(doc: d).first?.rev
            XCTAssertEqual(try b.store.heads(doc: d).first?.rev, ha, "edit \(i)")
            XCTAssertEqual(try c.store.heads(doc: d).first?.rev, ha, "edit \(i)")
        }
        let revs = try a.sql.query("SELECT COUNT(*) AS n FROM mochila_sync_revisions WHERE doc = ?", [.text(d.string)]).first?.int("n")
        XCTAssertEqual(revs, 10)
    }

    /// One document whose apply fails does not block the next one (RFC: a failed document never prevents progress).
    func testAnAdapterFailureRejectsOnlyThatPlan() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "a1")
        try seed(a, "a2")
        final class FailFirst: @unchecked Sendable { var done = false }
        let once = FailFirst(), adapter = b.adapter
        b.hooks.onEvent = { e in
            if case .transferred = e, !once.done { once.done = true; adapter.failApply = true }
            if case .outcome = e { adapter.failApply = false }
        }
        let r = await Sessions.run(a, b)
        XCTAssertEqual(r.b.end, .done)
        XCTAssertEqual(r.a.sent.values.filter { $0 == .committed }.count, 1)
        XCTAssertEqual(r.a.sent.values.filter { $0 == .rejected(.invalidObject) }.count, 1)
    }

    /// A peer cannot push a document outside the receiver's own grant, even if its stored grant for the same epoch
    /// lists it (hostile H7).
    func testAPeerCannotPushANewDocumentOutsideTheReceiversGrant() async throws {
        try a.trust(b)
        try b.trust(a)
        let x = a.doc("x"), y = a.doc("y")
        try seed(a, "x")
        try seed(a, "y", note: "privado")
        let e = SyncIDs.label("epoch:x"), at = Date(timeIntervalSince1970: 0)
        try a.store.saveGrant(SyncGrant(peer: b.pin, epoch: e, outgoing: [.init(id: x, recursive: false), .init(id: y, recursive: false)],
                                        incoming: [], state: .active, updatedAt: at))
        try b.store.saveGrant(SyncGrant(peer: a.pin, epoch: e, outgoing: [], incoming: [.init(id: x, recursive: false)],
                                        state: .active, updatedAt: at))
        let r = await Sessions.run(a, b)
        XCTAssertEqual(r.b.end, .error(.unauthorized))
        XCTAssertNil(try b.adapter.snapshot(y))
        XCTAssertEqual(try b.store.heads(doc: y), [])
    }

    /// A plan whose head or manifest hash differs from the advertised head is rejected, never fast-forwarded.
    func testAPlanForARevisionOtherThanTheAdvertisedHeadIsRejected() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "a1")
        _ = await Sessions.run(a, b)
        try a.adapter.setNote(a.doc("a1"), note: SyncIDs.label("note:a1"), text: "nuevo")
        let prior = try b.store.heads(doc: a.doc("a1")).first?.rev
        let r = await Sessions.run(a, b, faultsA: .init(rewrite: { m in
            if case .heads(var h) = m {
                h.entries = h.entries.map { var e = $0; e.digest = SHA256Hex.digest(of: Data("otro".utf8)); return e }
                return .heads(h)
            }
            return m
        }))
        XCTAssertEqual(r.b.end, .done)
        XCTAssertEqual(Array(r.a.sent.values), [.rejected(.invalidObject)])
        XCTAssertEqual(try b.store.heads(doc: a.doc("a1")).first?.rev, prior)
    }

    /// A local edit committed after the round's capture and before the plan commits is never overwritten: it becomes
    /// a local revision and the plan is stale (RFC «Incremental transfer»: recheck the generation under the lock).
    func testAnEditCommittedDuringTheTransferBecomesALocalRevisionAndThePlanIsStale() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "a1")
        _ = await Sessions.run(a, b)
        let d = a.doc("a1")
        let base = try b.store.heads(doc: d).first!.rev
        try a.adapter.setNote(d, note: SyncIDs.label("note:a1"), text: "desde A")
        final class Once: @unchecked Sendable { var done = false }
        let once = Once(), adapter = b.adapter
        b.hooks.onEvent = { e in
            if case .transferred = e, !once.done {
                once.done = true
                try? adapter.setNote(d, note: SyncIDs.label("note:b"), text: "trazo nuevo")
            }
        }
        let r = await Sessions.run(a, b)
        XCTAssertEqual(r.b.end, .done)
        XCTAssertEqual(Array(r.a.sent.values), [.rejected(.staleBase)])
        let head = try b.store.heads(doc: d).first!
        XCTAssertNotEqual(head.rev, base, "the local edit is a revision now")
        XCTAssertEqual(head.parents, [base])
        XCTAssertEqual(try b.adapter.snapshot(d)?.contains { $0.contains("trazo nuevo") }, true)
        b.hooks.onEvent = nil
        let next = await Sessions.run(a, b)
        XCTAssertEqual(Array(next.a.sent.values), [.stored], "divergence goes to review")
    }

    /// DATA announcing more than the remaining object bytes is a protocol error before anything is staged (H3).
    func testADataLengthBeyondTheObjectIsAProtocolError() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "a1")
        let r = await Sessions.run(a, b, faultsA: .init(rewrite: { m in
            if case .data(var h) = m { h.length += 1_000_000; return .data(h) }
            return m
        }))
        XCTAssertEqual(r.b.end, .error(.protocolViolation))
        XCTAssertNil(try b.adapter.snapshot(a.doc("a1")))
    }

    /// A CONFLICT that does not name the planned head is a protocol error.
    func testAConflictThatDoesNotNameThePlannedHeadIsAProtocolError() async throws {
        // A deletion held for concurrent work below it is answered with CONFLICT.
        try Sessions.grantAll(a, b)
        try seed(a, "a1")
        try seed(a, "child")
        _ = await Sessions.run(a, b)
        a.adapter.deleteAffects = [a.doc("a1"): [a.doc("child")]]
        try a.adapter.deleteDoc(a.doc("a1"))
        try b.adapter.setNote(a.doc("child"), note: SyncIDs.label("note:child"), text: "desde B")
        let r = await Sessions.run(a, b, faultsB: .init(rewrite: { m in
            if case .conflict(var c) = m { c.heads = [SyncIDs.label("x"), SyncIDs.label("y")]; return .conflict(c) }
            return m
        }))
        XCTAssertEqual(r.a.end, .error(.protocolViolation))
    }

    /// The sender never offers an object larger than the receiver's HELLO maxBytes.
    func testObjectsAboveThePeersMaxBytesAreNotOffered() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "small")
        try seed(a, "big", image: Self.big)
        b.maxObjectBytes = 100_000
        let r = await Sessions.run(a, b)
        XCTAssertEqual(r.a.end, .done)
        XCTAssertEqual(r.aMessages.filter { if case .plan = $0 { return true } else { return false } }.count, 1)
        XCTAssertEqual(r.a.sent.values.filter { $0 == .rejected(.invalidObject) }.count, 1)
        XCTAssertNotNil(try b.adapter.snapshot(a.doc("small")))
        XCTAssertLessThan(r.b.bytesIn, 100_000)
    }

    /// Pending rows of a plan the peer superseded are dropped with their staged files after the next full round, and
    /// staging lives in a per-peer directory.
    func testPendingRowsOfASupersededPlanAreDroppedAfterTheNextRound() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "a1", image: Self.big)
        final class Cut: @unchecked Sendable {
            var full = false
            func check(_ f: SyncFrame) -> Bool {
                guard f.kind == .binary else { return false }
                if full { return true }
                full = f.body.count == SyncFrameLimits.maxBinaryBody
                return false
            }
        }
        _ = await Sessions.run(a, b, faultsA: .init(closeWhen: Cut().check))
        let stale = try b.store.pendingTransfers(peer: a.pin).filter { $0.received < $0.bytes }
        guard !stale.isEmpty else { return XCTFail("no partial object") }
        let dir = b.staging.appendingPathComponent(String(a.pin.string.prefix(16)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent(SQLSyncStore.stagedName(stale[0].hash)).path))
        // A replaces the image before B resumes: the half-fetched object is no longer planned.
        try a.adapter.addImage(a.doc("a1"), image: SyncIDs.label("image:a1"), bytes: Data(Self.big.reversed()))
        let r = await Sessions.run(a, b)
        XCTAssertEqual(r.b.end, .done)
        XCTAssertEqual(try b.store.pendingTransfers(peer: a.pin), [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".part") }, [])
    }

    /// The sender revokes while an object is streaming: it stops mid-object with SCOPE(revoke) then CANCEL, and the
    /// receiver revokes its own grant and ends cancelled (hostile H5), committing nothing.
    func testASenderRevokeMidObjectStopsTheStreamAndTheReceiverRevokes() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "a1", image: Self.big)
        final class Revoker: @unchecked Sendable {
            let store: SQLSyncStore, peer: SHA256Hex
            var full = 0
            init(_ store: SQLSyncStore, _ peer: SHA256Hex) { self.store = store; self.peer = peer }
            func check(_ f: SyncFrame) -> Bool {
                if f.kind == .binary, f.body.count == SyncFrameLimits.maxBinaryBody {
                    full += 1
                    if full == 1, var g = try? store.grants(peer: peer).first(where: { $0.state == .active }) {
                        g.state = .revoked
                        try? store.saveGrant(g)
                    }
                }
                return false
            }
        }
        let r = await Sessions.run(a, b, faultsA: .init(closeWhen: Revoker(a.store, b.pin).check))
        XCTAssertEqual(r.a.end, .cancelled)
        XCTAssertEqual(r.b.end, .cancelled)
        let full = r.aSent.filter { $0.kind == .binary && $0.body.count == SyncFrameLimits.maxBinaryBody }.count
        XCTAssertEqual(full, 1, "the rest of the object is not streamed")
        let tail = r.aMessages.suffix(2)
        XCTAssertEqual(tail.first, .scope(SyncMessage.Scope(epoch: Sessions.epoch, state: .revoke)))
        if case .cancel? = tail.last {} else { XCTFail("CANCEL follows SCOPE(revoke): \(tail)") }
        XCTAssertNil(try b.activeGrant(a), "the receiver revoked too")
        XCTAssertNil(try b.adapter.snapshot(a.doc("a1")))
    }

    /// F-031: a revoke the sender sees at a WANT, before any DATA, still sends SCOPE(revoke) then CANCEL for the plan
    /// (the plan counts as in flight from the WANT on), and the receiver revokes too.
    func testASenderRevokeSeenAtAWantSendsScopeRevokeThenCancel() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "a1")
        final class Revoker: @unchecked Sendable {
            let store: SQLSyncStore, peer: SHA256Hex
            var done = false
            init(_ store: SQLSyncStore, _ peer: SHA256Hex) { self.store = store; self.peer = peer }
            func check(_ f: SyncFrame) -> Bool {
                if !done, f.kind == .json, case .want? = try? SyncMessageCodec.decode(f.body),
                   var g = try? store.grants(peer: peer).first(where: { $0.state == .active }) {
                    done = true
                    g.state = .revoked
                    try? store.saveGrant(g)
                }
                return false
            }
        }
        let r = await Sessions.run(a, b, faultsB: .init(closeWhen: Revoker(a.store, b.pin).check))
        XCTAssertEqual(r.a.end, .cancelled)
        XCTAssertEqual(r.b.end, .cancelled)
        XCTAssertFalse(r.aMessages.contains { if case .data = $0 { true } else { false } }, "no DATA after the revoke")
        let tail = r.aMessages.suffix(2)
        XCTAssertEqual(tail.first, .scope(SyncMessage.Scope(epoch: Sessions.epoch, state: .revoke)))
        if case .cancel? = tail.last {} else { XCTFail("CANCEL follows SCOPE(revoke): \(tail)") }
        XCTAssertNil(try b.activeGrant(a), "the receiver revoked too")
        XCTAssertNil(try b.adapter.snapshot(a.doc("a1")))
    }

    /// A received deletion leaves a trash marker whose 30-day retention counts from local receipt by the receiver's
    /// clock; the sender's clock (days apart) changes nothing in ordering, receipts or expiry (RFC regression list:
    /// clock skew).
    func testAReceivedDeletionRecordsATrashMarkerByTheReceiversClockDespiteSkew() async throws {
        try Sessions.grantAll(a, b)
        try seed(a, "a1")
        let clockA = SyncManualClock(start: Date(timeIntervalSince1970: 1_800_000_000 + 9 * 86_400))
        let clockB = SyncManualClock(start: Date(timeIntervalSince1970: 1_800_000_000))
        _ = await Sessions.run(a, b, clockA: clockA, clockB: clockB)
        try a.adapter.deleteDoc(a.doc("a1"))
        let r = await Sessions.run(a, b, clockA: clockA, clockB: clockB)
        XCTAssertEqual(Array(r.a.sent.values), [.committed])
        let ledger = SyncTrashLedger(store: b.store, adapter: b.adapter, now: clockB.now)
        let marker = try XCTUnwrap(try ledger.marker(doc: a.doc("a1")))
        XCTAssertEqual(marker.receivedAt, clockB.now())
        XCTAssertEqual(SyncTrashLedger.daysLeft(marker, now: clockB.now()), 30)
        XCTAssertEqual(try ledger.markerState(doc: a.doc("a1")), .restorable)
        XCTAssertEqual(try a.store.heads(doc: a.doc("a1")).map(\.rev), try b.store.heads(doc: a.doc("a1")).map(\.rev))
        // A replay keeps the original receipt time.
        _ = await Sessions.run(a, b, clockA: clockA, clockB: clockB)
        XCTAssertEqual(try ledger.marker(doc: a.doc("a1"))?.receivedAt, marker.receivedAt)
    }

    // MARK: Transition table

    static func samples(_ e: WireUUID, _ h: SHA256Hex) -> [SyncMessageType: SyncMessage] {
        [
            .hello: .hello(.init(v: 1, app: "fake", adapter: 1, features: [], types: [], maxBytes: 1)),
            .roots: .roots(.init(entries: [], last: true)),
            .subscribe: .subscribe(.init(epoch: e, roots: [], last: true)),
            .scope: .scope(.init(epoch: e, state: .approve)),
            .heads: .heads(.init(entries: [], last: true)),
            .history: .history(.init(doc: e, rev: e, parents: [], digest: h)),
            .wantHistory: .wantHistory(.init(doc: e, rev: e)),
            .plan: .plan(.init(id: e, doc: e, base: nil, head: e, epoch: e, manifestHash: h, bytes: 1, requiredTypes: [], mode: .apply)),
            .objects: .objects(.init(id: e, entries: [], last: true)),
            .planned: .planned(epoch: e),
            .capacity: .capacity(.init(epoch: e, downloadMB: 0, peakMB: 0, freeMB: 0, ready: true)),
            .want: .want(.init(hash: h, offset: 0)),
            .data: .data(.init(hash: h, offset: 0, length: 0)),
            .end: .end(hash: h),
            .committed: .committed(.init(id: e, doc: e, head: e, manifestHash: h)),
            .conflict: .conflict(.init(id: e, heads: [e, SyncIDs.label("other")])),
            .wantBranch: .wantBranch(.init(doc: e, rev: e)),
            .stored: .stored(.init(id: e, doc: e, head: e, manifestHash: h)),
            .error: .error(.init(code: .protocolViolation, id: nil)),
            .cancel: .cancel(id: e),
            .done: .done(epoch: e),
        ]
    }

    /// Builds the same pre-session state every time: synced once, then both edit and A proposes a new epoch.
    func prepared(_ base: URL) async throws -> (TestPeer, TestPeer) {
        let x = try TestPeer("a", root: base), y = try TestPeer("b", root: base)
        try Sessions.grantAll(x, y)
        try seed(x, "a1", image: Self.big)
        try seed(y, "b1")
        _ = await Sessions.run(x, y)
        try x.adapter.setNote(x.doc("a1"), note: SyncIDs.label("note:a1"), text: "otra")
        try y.adapter.setNote(y.doc("b1"), note: SyncIDs.label("note:b1"), text: "otra")
        try x.store.saveGrant(SyncGrant(peer: y.pin, epoch: SyncIDs.label("epoch:2"), outgoing: [.init(id: x.library, recursive: true)],
                                        incoming: [.init(id: y.library, recursive: true)], state: .proposed, updatedAt: Date()))
        return (x, y)
    }

    func testEveryIllegalMessageInEveryStateIsAProtocolErrorAndCloses() async throws {
        let base = try Sessions.tempRoot()
        defer { try? FileManager.default.removeItem(at: base) }
        let (x, y) = try await prepared(base)
        let recorded = await Sessions.run(x, y)
        XCTAssertEqual(recorded.a.end, .done)
        let trace = recorded.aSession.trace
        var first: [SyncSessionState: Int] = [:]
        for (i, s) in trace.enumerated() where first[s] == nil { first[s] = i }
        XCTAssertEqual(Set(first.keys), Set(SyncSessionState.allCases), "every state is reached")
        let samples = Self.samples(SyncIDs.label("x"), SHA256Hex.digest(of: Data()))
        var checked = 0
        for state in SyncSessionState.allCases {
            let k = first[state]!
            var injections: [SyncFrame] = try SyncMessageType.allCases.filter { !state.accepted.contains($0) }
                .map { try SyncMessageCodec.frame(samples[$0]!) }
            injections.append(try SyncFrame(kind: .binary, body: Data([0])))
            for frame in injections {
                let run = try Sessions.tempRoot()
                defer { try? FileManager.default.removeItem(at: run) }
                let (p, q) = try await prepared(run)
                let (tp, tq) = SyncMemoryTransport.pair(initiatorPin: p.pin, responderPin: q.pin)
                let log = SyncFaultTransport(tp)
                let session = p.session()
                async let summary = session.run(over: log)
                for f in recorded.bSent.prefix(k) { try await tq.send(f) }
                try await tq.send(frame)
                let end = await summary
                XCTAssertEqual(end.end, .error(.protocolViolation), "\(state) \(frame.kind)")
                XCTAssertEqual(session.trace.count, k + 1, "\(state)")
                let lastSent = log.log.last.flatMap { try? SyncMessageCodec.decode($0.body) }
                XCTAssertEqual(lastSent, .error(.init(code: .protocolViolation, id: nil)), "\(state)")
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 150)
    }
}

final class MailboxCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func add() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
}
