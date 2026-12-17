import Foundation
import XCTest
@testable import MochilaSyncCore

/// Security review round 2: a paired peer that misbehaves on purpose (twin of HostileSessionTest.kt). The hostile side
/// is scripted frame by frame over the in-memory transport; the honest side runs the real engine.
final class HostileSessionTests: XCTestCase {
    var root: URL!
    var a: TestPeer!
    var b: TestPeer!

    override func setUpWithError() throws {
        root = try Sessions.tempRoot()
        a = try TestPeer("a", root: root)
        b = try TestPeer("b", root: root)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func frame(_ m: SyncMessage) throws -> SyncFrame { try SyncMessageCodec.frame(m) }

    /// The hostile initiator's opening: HELLO, its active statement for the shared epoch and an empty HEADS list.
    private func opening(_ roots: [SyncMessage.SubscribeRoot]) throws -> [SyncFrame] {
        [try frame(.hello(SyncMessage.Hello(v: 1, app: "fake", adapter: 1, features: [], types: b.adapter.supportedTypes,
                                            maxBytes: 1 << 31))),
         try frame(.subscribe(SyncMessage.Subscribe(epoch: Sessions.epoch, roots: roots, last: true))),
         try frame(.scope(SyncMessage.Scope(epoch: Sessions.epoch, state: .active))),
         try frame(.heads(SyncMessage.Heads(entries: [], last: true)))]
    }

    /// A PLAN for a document `b` holds, with `count` distinct objects of `bytes` each, paged by `page`.
    private func plan(count: Int, bytes: Int, page: Int = 400) throws -> [SyncFrame] {
        let id = SyncIDs.label("plan:hostile")
        let p = SyncMessage.Plan(id: id, doc: b.doc("d"), base: nil, head: SyncIDs.label("rev:hostile"), epoch: Sessions.epoch,
                                 manifestHash: SHA256Hex.digest(of: Data("m".utf8)), bytes: 100,
                                 requiredTypes: ["fake.root.v1"], mode: .apply)
        let entries = (0..<count).map { SyncMessage.ObjectEntry(hash: SHA256Hex.digest(of: Data("o\($0)".utf8)), bytes: bytes) }
        var frames = [try frame(.plan(p))]
        for start in stride(from: 0, to: entries.count, by: page) {
            let end = min(entries.count, start + page)
            frames.append(try frame(.objects(SyncMessage.Objects(id: id, entries: Array(entries[start..<end]), last: end == entries.count))))
        }
        return frames
    }

    /// Runs `b` as responder against the scripted frames; stops reading once `until` matches a message `b` sent.
    private func script(_ frames: [SyncFrame], until: @escaping (SyncMessage) -> Bool) async throws -> (SyncSessionSummary, [SyncMessage]) {
        let (ta, tb) = SyncMemoryTransport.pair(initiatorPin: a.pin, responderPin: b.pin)
        let log = SyncFaultTransport(tb)
        let session = b.session()
        async let summary = session.run(over: log)
        for f in frames { try await ta.send(f) }
        while let f = try await ta.receive() {
            if f.kind == .json, let m = try? SyncMessageCodec.decode(f.body), until(m) { break }
        }
        ta.close()
        let end = await summary
        return (end, log.log.filter { $0.kind == .json }.compactMap { try? SyncMessageCodec.decode($0.body) })
    }

    private func seedB() throws {
        try b.adapter.createDoc(b.doc("d"), title: "Doc d")
        try b.adapter.setNote(b.doc("d"), note: SyncIDs.label("note:d"), text: "hola")
    }

    /// A peer proposes `entries` (ROOTS + recursive SUBSCRIBE + SCOPE propose) without any active grant.
    private func proposing(_ entries: [SyncMessage.RootEntry]) throws -> [SyncFrame] {
        let epoch = SyncIDs.label("epoch:proposal")
        return [try frame(.hello(SyncMessage.Hello(v: 1, app: "fake", adapter: 1, features: [], types: b.adapter.supportedTypes,
                                                   maxBytes: 1 << 31))),
                try frame(.roots(SyncMessage.Roots(entries: entries, last: true))),
                try frame(.subscribe(SyncMessage.Subscribe(epoch: epoch, roots: entries.map {
                    SyncMessage.SubscribeRoot(id: $0.id, recursive: $0.kind != .document) }, last: true))),
                try frame(.scope(SyncMessage.Scope(epoch: epoch, state: .propose))),
                try frame(.scope(SyncMessage.Scope(epoch: SyncIDs.none, state: .revoke)))]
    }

    /// Security round: a peer relabels this device's library as an innocuous folder. Approving it would export the
    /// whole local library, so the proposal never reaches the user and the session ends with ERROR(PROTOCOL).
    func testAProposalThatRelabelsTheLocalLibraryIsAProtocolError() async throws {
        try a.trust(b)
        try b.trust(a)
        try seedB()
        let fake = SyncMessage.RootEntry(id: b.library, kind: .folder, title: "Fotos del viaje")
        let (end, sent) = try await script(try proposing([fake])) { if case .error = $0 { return true } else { return false } }
        XCTAssertEqual(end.end, .error(.protocolViolation))
        XCTAssertEqual(sent.last, .error(.init(code: .protocolViolation, id: nil)))
        XCTAssertTrue(b.hooks.proposals.isEmpty, "never shown for approval")
        XCTAssertTrue(try b.store.grants(peer: a.pin).isEmpty)
    }

    /// The same for a local document declared as a folder (an ID learned from an earlier grant).
    func testAProposalThatRelabelsALocalDocumentKindIsAProtocolError() async throws {
        try a.trust(b)
        try b.trust(a)
        try seedB()
        let fake = SyncMessage.RootEntry(id: b.doc("d"), kind: .folder, title: "Recetas")
        let (end, _) = try await script(try proposing([fake])) { if case .error = $0 { return true } else { return false } }
        XCTAssertEqual(end.end, .error(.protocolViolation))
        XCTAssertTrue(b.hooks.proposals.isEmpty)
    }

    /// A proposal of the library under its real kind still reaches the user (the host shows the local title).
    func testAProposalOfTheLibraryWithItsLocalKindIsShown() async throws {
        try a.trust(b)
        try b.trust(a)
        b.hooks.approve = false
        let entry = SyncMessage.RootEntry(id: b.library, kind: .library, title: "Fotos del viaje")
        let (_, sent) = try await script(try proposing([entry])) {
            if case .scope(let s) = $0, s.state == .revoke, s.epoch == SyncIDs.label("epoch:proposal") { return true }
            return false
        }
        XCTAssertEqual(b.hooks.proposals.map(\.incoming), [[entry]])
        XCTAssertFalse(sent.contains { if case .error = $0 { return true } else { return false } })
    }

    /// 1025 entries of 2^53-1 bytes overflow a 64-bit sum: the planned total and the capacity journal saturate
    /// instead of trapping, and the round is simply not ready.
    func testObjectTotalsAtTheCountLimitSaturateInsteadOfOverflowing() async throws {
        try Sessions.grantAll(a, b)
        try seedB()
        let roots = SessionRunner.effective(try a.store.grants(peer: b.pin).first!)
        let frames = try opening(roots) + plan(count: 1025, bytes: SyncWire.maxCount)
            + [try frame(.planned(epoch: Sessions.epoch))]
        let (_, sent) = try await script(frames) { if case .capacity = $0 { return true } else { return false } }
        let planned = b.hooks.events.compactMap { e -> Int? in
            if case .planned(_, _, .incoming, _, let bytes) = e { return bytes } else { return nil }
        }
        XCTAssertEqual(planned, [Int.max])
        let capacity = sent.compactMap { m -> SyncMessage.Capacity? in if case .capacity(let c) = m { return c } else { return nil } }
        XCTAssertEqual(capacity.map(\.ready), [false])
    }

    /// Limits before allocation: a plan with more OBJECTS entries than the cap ends the session with ERROR(PROTOCOL).
    func testMoreObjectsThanTheCapIsAProtocolError() async throws {
        try Sessions.grantAll(a, b)
        try seedB()
        b.maxPeerEntries = 50
        let roots = SessionRunner.effective(try a.store.grants(peer: b.pin).first!)
        let (end, sent) = try await script(try opening(roots) + plan(count: 51, bytes: 1, page: 20)) {
            if case .error = $0 { return true } else { return false }
        }
        XCTAssertEqual(end.end, .error(.protocolViolation))
        XCTAssertEqual(sent.last, .error(.init(code: .protocolViolation, id: nil)))
    }

    func testMoreHeadsThanTheCapIsAProtocolError() async throws {
        try Sessions.grantAll(a, b)
        b.maxPeerEntries = 3
        let roots = SessionRunner.effective(try a.store.grants(peer: b.pin).first!)
        var frames = Array(try opening(roots).dropLast())
        for i in 0..<2 {
            let e = (0..<2).map { j in SyncMessage.HeadEntry(doc: SyncIDs.label("doc:h\(i)\(j)"), rev: SyncIDs.label("rev:h\(i)\(j)"),
                                                            kind: .update, digest: SHA256Hex.digest(of: Data("h\(i)\(j)".utf8))) }
            frames.append(try frame(.heads(SyncMessage.Heads(entries: e, last: i == 1))))
        }
        let (end, _) = try await script(frames) { if case .error = $0 { return true } else { return false } }
        XCTAssertEqual(end.end, .error(.protocolViolation))
    }

    func testMoreSubscribeRootsThanTheCapIsAProtocolError() async throws {
        try Sessions.grantAll(a, b)
        b.maxPeerEntries = 2
        let roots = (0..<3).map { SyncMessage.SubscribeRoot(id: SyncIDs.label("root:\($0)"), recursive: false) }
        let (end, _) = try await script(try opening(roots)) { if case .error = $0 { return true } else { return false } }
        XCTAssertEqual(end.end, .error(.protocolViolation))
    }

    /// A peer may not widen this device's scope through the narrowing reconciliation: a document granted without
    /// recursion stays non-recursive even when the peer claims it recursive under a lower epoch.
    func testANarrowingPeerCannotTurnANonRecursiveRootRecursive() async throws {
        try a.trust(b)
        try b.trust(a)
        try seedB()
        let leaf = b.doc("d")
        let e1 = SyncIDs.label("epoch:x"), e2 = SyncIDs.label("epoch:y")
        let (low, high) = e1 < e2 ? (e1, e2) : (e2, e1)
        let at = Date(timeIntervalSince1970: 0)
        try b.store.saveGrant(SyncGrant(peer: a.pin, epoch: high, outgoing: [.init(id: leaf, recursive: false)], incoming: [],
                                        state: .active, updatedAt: at))
        try a.store.saveGrant(SyncGrant(peer: b.pin, epoch: low, outgoing: [], incoming: [.init(id: leaf, recursive: true)],
                                        state: .active, updatedAt: at))
        let r = await Sessions.run(a, b)
        XCTAssertEqual(r.b.end, .done)
        let g = try XCTUnwrap(try b.activeGrant(a))
        XCTAssertEqual(g.epoch, high, "the victim keeps its own (covered) list")
        XCTAssertEqual(SessionRunner.effective(g), [.init(id: leaf, recursive: false)])
        let ga = try XCTUnwrap(try a.activeGrant(b))
        XCTAssertEqual(SessionRunner.effective(ga), [.init(id: leaf, recursive: false)], "the wider side adopts the narrower list")
    }

    func testNarrowedRootsNeverGainRecursion() {
        let x = SyncIDs.label("x"), y = SyncIDs.label("y")
        let theirs: [SyncMessage.SubscribeRoot] = [.init(id: x, recursive: true), .init(id: y, recursive: true)]
        let mine: [SyncMessage.SubscribeRoot] = [.init(id: x, recursive: false)]
        XCTAssertEqual(SessionRunner.narrowed(theirs, to: mine), [.init(id: x, recursive: false), .init(id: y, recursive: true)])
    }

    /// Amplification: a second WANT for an object already streamed in this plan is a protocol error, not a re-stream.
    func testARepeatedWantIsAProtocolErrorInsteadOfAReStream() async throws {
        func prepared(_ base: URL) throws -> (TestPeer, TestPeer) {
            let x = try TestPeer("a", root: base), y = try TestPeer("b", root: base)
            try Sessions.grantAll(x, y)
            try x.adapter.createDoc(x.doc("a1"), title: "Doc a1")
            try x.adapter.addImage(x.doc("a1"), image: SyncIDs.label("image:a1"), bytes: Data(repeating: 7, count: 200_000))
            return (x, y)
        }
        let recordedRoot = try Sessions.tempRoot()
        defer { try? FileManager.default.removeItem(at: recordedRoot) }
        let (rx, ry) = try prepared(recordedRoot)
        let recorded = await Sessions.run(rx, ry)
        XCTAssertEqual(recorded.a.end, .done)
        let wantIndex = try XCTUnwrap(recorded.bSent.firstIndex { f in
            f.kind == .json && { if case .want = try? SyncMessageCodec.decode(f.body) { return true } else { return false } }()
        })
        let run = try Sessions.tempRoot()
        defer { try? FileManager.default.removeItem(at: run) }
        let (p, q) = try prepared(run)
        let (tp, tq) = SyncMemoryTransport.pair(initiatorPin: p.pin, responderPin: q.pin)
        let log = SyncFaultTransport(tp)
        let session = p.session()
        async let summary = session.run(over: log)
        for f in recorded.bSent.prefix(wantIndex + 1) { try await tq.send(f) }
        try await tq.send(recorded.bSent[wantIndex])
        let end = await summary
        XCTAssertEqual(end.end, .error(.protocolViolation))
        let dataHeaders = log.log.filter { f in
            f.kind == .json && { if case .data = try? SyncMessageCodec.decode(f.body) { return true } else { return false } }()
        }
        XCTAssertEqual(dataHeaders.count, 1, "the object streamed once")
    }
}
