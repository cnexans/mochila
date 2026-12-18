import Foundation
import LienzoCore
import LienzoSync
import MochilaSyncCore
import XCTest

/// Selected parent board plus subtree (PRD «First use»: the parent board and its subtree go together), in both
/// arrival orders, and the receiver's own pending agent work (RFC: exclude unapproved agent batches).
final class HierarchyTests: XCTestCase {
    var a: SyncDevice!
    var b: SyncDevice!

    override func setUpWithError() throws {
        a = try SyncDevice("a")
        b = try SyncDevice("b")
        // As the apps build it (SyncAppHost, SyncServices.kt): a bare adapter, not the service's. Its scope must
        // still come from the grants, or the ownership card and the child's parent are redacted (e2e first-sync).
        for d in [a!, b!] {
            let bare = LienzoSyncAdapter(store: d.store)
            try bare.enable()
            d.adapter = bare
        }
    }

    override func tearDown() { a = nil; b = nil }

    func run(_ x: SyncDevice, _ y: SyncDevice) async -> (SyncSessionSummary, SyncSessionSummary) {
        let (tx, ty) = SyncMemoryTransport.pair(initiatorPin: x.pin, responderPin: y.pin)
        x.hooks.reset(); y.hooks.reset()
        let sx = x.session(), sy = y.session()
        async let rx = sx.run(over: tx)
        async let ry = sy.run(over: ty)
        return await (rx, ry)
    }

    /// Tesis (with a note) owning Capítulo (with a note); logical IDs fixed so the child sorts first or last.
    @discardableResult
    func seedTesis(childFirst: Bool, childOnly: Bool = false) throws -> (tesis: WireUUID, capitulo: WireUUID) {
        let low = WireUUID("00000000-0000-4000-8000-000000000001")!, high = WireUUID("ffffffff-ffff-4fff-bfff-ffffffffffff")!
        let (tesis, capitulo) = childFirst ? (high, low) : (low, high)
        try a.store.write(actor: Actor.user) { w in
            let t = try w.createBoard(title: "E2E Tesis").board
            _ = try w.addNote(to: t.id, text: "Idea inicial")
            let c = try w.createBoard(title: "E2E Capítulo", parentId: t.id).board
            _ = try w.addNote(to: c.id, text: "Borrador")
            try self.a.service.adapter.ids.map(.board, local: t.id, logical: tesis)
            try self.a.service.adapter.ids.map(.board, local: c.id, logical: capitulo)
        }
        try a.trust(b); try b.trust(a)
        try a.service.propose(peer: b.pin, roots: [childOnly ? SyncMessage.SubscribeRoot(id: capitulo, recursive: false)
                                                             : SyncMessage.SubscribeRoot(id: tesis, recursive: true)])
        return (tesis, capitulo)
    }

    func checkHierarchy(_ ids: (tesis: WireUUID, capitulo: WireUUID), file: StaticString = #filePath, line: UInt = #line) throws {
        let t = try XCTUnwrap(b.local(ids.tesis), file: file, line: line)
        let c = try XCTUnwrap(b.local(ids.capitulo), file: file, line: line)
        XCTAssertEqual(try b.store.board(c)?.parentId, t, "child parent", file: file, line: line)
        XCTAssertEqual(try b.store.boards().filter { $0.parentId == t }.map(\.title), ["E2E Capítulo"], file: file, line: line)
        let cards = try b.store.items(in: t).filter { $0.kind == .board }
        XCTAssertEqual(cards.map(\.content.linkedBoardId), [c], file: file, line: line)
        XCTAssertEqual(try b.store.integrityCheck(), "ok", file: file, line: line)
    }

    func testSelectedParentArrivesWithItsSubtreeChildFirst() async throws {
        let ids = try seedTesis(childFirst: true)
        let (sa, sb) = await run(a, b)
        XCTAssertEqual(sa.end, .done); XCTAssertEqual(sb.end, .done)
        try checkHierarchy(ids)
        // A second round keeps it (no echo of a detachment).
        _ = await run(b, a)
        _ = await run(a, b)
        try checkHierarchy(ids)
    }

    func testSelectedParentArrivesWithItsSubtreeParentFirst() async throws {
        let ids = try seedTesis(childFirst: false)
        let (sa, sb) = await run(a, b)
        XCTAssertEqual(sa.end, .done); XCTAssertEqual(sb.end, .done)
        try checkHierarchy(ids)
        _ = await run(b, a)
        _ = await run(a, b)
        try checkHierarchy(ids)
    }

    /// A selected board with a ref card to a board outside the selection: on A that board is outside the selection
    /// with B as the device to extend it with; nothing of it reaches B (PRD «First use»). Extending clears it.
    func testReferencedBoardOutsideTheSelectionIsOutOfSelection() async throws {
        let ids = try seedTesis(childFirst: false)
        let archivo = try a.store.write(actor: Actor.user) { w -> String in
            let archivo = try w.createBoard(title: "E2E Archivo").board.id
            let tesis = try XCTUnwrap(self.a.local(ids.tesis))
            _ = try w.addRef(to: tesis, targetBoardId: archivo)
            return archivo
        }.value
        let (sa, _) = await run(a, b)
        XCTAssertEqual(sa.end, .done)
        let logical = try XCTUnwrap(a.service.adapter.ids.logical(.board, archivo))
        XCTAssertEqual(try SyncOutOfSelection.compute(store: a.service.engine, adapter: a.service.adapter), [logical: b.pin])
        XCTAssertNil(try b.local(logical).flatMap { try b.store.board($0) })
        XCTAssertEqual(try SyncOutOfSelection.compute(store: b.service.engine, adapter: b.service.adapter), [:])
        try a.service.propose(peer: b.pin, roots: [SyncMessage.SubscribeRoot(id: ids.tesis, recursive: true),
                                                   SyncMessage.SubscribeRoot(id: logical, recursive: false)])
        _ = await run(a, b)
        XCTAssertEqual(try SyncOutOfSelection.compute(store: a.service.engine, adapter: a.service.adapter), [:])
        try checkHierarchy(ids)
    }

    /// «Todo Lienzo»: the library root is A's logical ID; B never owns it. Two rounds each way keep both libraries
    /// whole (B's own boards travel back) and the library ID is never treated as a board.
    func testWholeLibrarySelectionSurvivesRoundsBothWays() async throws {
        let ids = try seedTesis(childFirst: true)
        _ = try b.store.write(actor: Actor.user) { try $0.createBoard(title: "E2E Solo B") }
        let library = try a.service.library()
        try a.service.propose(peer: b.pin, roots: [SyncMessage.SubscribeRoot(id: library, recursive: true)])
        for round in 0..<2 {
            let (sa, sb) = await run(a, b)
            XCTAssertEqual(sa.end, .done, "round \(round) A→B")
            XCTAssertEqual(sb.end, .done, "round \(round) A→B")
            try checkHierarchy(ids)
            _ = try b.store.write(actor: Actor.user) { w in try w.addNote(to: try XCTUnwrap(self.b.local(ids.tesis)), text: "B \(round)") }
            let (rb, ra) = await run(b, a)
            XCTAssertEqual(rb.end, .done, "round \(round) B→A")
            XCTAssertEqual(ra.end, .done, "round \(round) B→A")
            XCTAssertTrue(try a.store.items(in: try XCTUnwrap(a.local(ids.tesis))).contains { $0.content.text == "B \(round)" })
        }
        XCTAssertEqual(Set(try a.store.boards().map(\.title)), ["E2E Tesis", "E2E Capítulo", "E2E Solo B"])
        XCTAssertEqual(Set(try b.store.boards().map(\.title)), ["E2E Tesis", "E2E Capítulo", "E2E Solo B"])
        XCTAssertNil(try b.local(library).flatMap { try b.store.board($0) }, "the library ID is never a board")
        XCTAssertEqual(try b.digest(ids.tesis), try a.digest(ids.tesis))
    }

    /// Child-only grant (REVIEW finding: a redacted parent is no detachment): A grants Capítulo without Tesis, so B
    /// holds it as a local root and sends `parentId` null back. A keeps Capítulo under Tesis (Tesis still has its
    /// ownership card), and a clean repeat round changes nothing on either side.
    func testChildOnlyGrantKeepsTheOwnersHierarchy() async throws {
        let ids = try seedTesis(childFirst: true, childOnly: true)
        let (sa, sb) = await run(a, b)
        XCTAssertEqual(sa.end, .done); XCTAssertEqual(sb.end, .done)
        let cb = try XCTUnwrap(b.local(ids.capitulo))
        XCTAssertNil(try b.store.board(cb)?.parentId, "B holds the child as a local root")
        XCTAssertNil(try b.local(ids.tesis).flatMap { try b.store.board($0) }, "the parent never reaches B")
        _ = try b.store.write(actor: Actor.user) { try $0.addNote(to: cb, text: "Editado en B") }
        let (rb, ra) = await run(b, a)
        XCTAssertEqual(rb.end, .done); XCTAssertEqual(ra.end, .done)
        func checkOwner(_ label: String) throws {
            let t = try XCTUnwrap(a.local(ids.tesis)), c = try XCTUnwrap(a.local(ids.capitulo))
            XCTAssertTrue(try a.store.items(in: c).contains { $0.content.text == "Editado en B" }, "\(label): the edit returned")
            XCTAssertEqual(try a.store.board(c)?.parentId, t, "\(label): Capítulo still under Tesis on A")
            XCTAssertEqual(try a.store.items(in: t).filter { $0.kind == .board }.map(\.content.linkedBoardId), [c], label)
            XCTAssertEqual(try a.store.integrityCheck(), "ok", label)
        }
        try checkOwner("first return")
        for round in 0..<2 {
            let (x, y) = await run(a, b)
            XCTAssertEqual(x.end, .done, "repeat \(round)"); XCTAssertEqual(y.end, .done, "repeat \(round)")
            let (z, w) = await run(b, a)
            XCTAssertEqual(z.end, .done, "repeat \(round)"); XCTAssertEqual(w.end, .done, "repeat \(round)")
            try checkOwner("repeat \(round)")
            XCTAssertNil(try b.store.board(cb)?.parentId, "repeat \(round): B keeps a local root")
        }
        XCTAssertEqual(try b.digest(ids.capitulo), try a.digest(ids.capitulo))
    }

    /// WIRE pre-release «interrupted move»: A moves Capítulo from Tesis to Destino (all shared); the session drops
    /// right after B committed Tesis (its card for Capítulo gone, so B detaches Capítulo until Destino's card comes).
    /// That transient detachment came from A's revisions, so B must not take it for a local scope exit: B sends no
    /// `exit` for Capítulo and no re-export of Tesis (which would redact A's deep link to Capítulo), the reconnection
    /// applies the rest without a review, and both sides end equal. Kotlin twin: `SyncInteropTest.interruptedMove…`.
    func testInterruptedMoveConvergesWithoutEchoingTheTransientDetachment() async throws {
        let tesis = WireUUID("00000000-0000-4000-8000-000000000001")!, destino = WireUUID("80000000-0000-4000-8000-000000000002")!
        let capitulo = WireUUID("ffffffff-ffff-4fff-bfff-ffffffffffff")!
        let (t, c, d) = try a.store.write(actor: Actor.user) { w -> (String, String, String) in
            let t = try w.createBoard(title: "E2E Tesis").board
            let c = try w.createBoard(title: "E2E Capítulo", parentId: t.id).board
            _ = try w.addNote(to: c.id, text: "Borrador")
            let d = try w.createBoard(title: "E2E Destino", parentId: t.id).board
            _ = try w.addNote(to: t.id, text: "Ver lienzo://b/\(c.id)")
            try self.a.service.adapter.ids.map(.board, local: t.id, logical: tesis)
            try self.a.service.adapter.ids.map(.board, local: c.id, logical: capitulo)
            try self.a.service.adapter.ids.map(.board, local: d.id, logical: destino)
            return (t.id, c.id, d.id)
        }.value
        try a.trust(b); try b.trust(a)
        try a.service.propose(peer: b.pin, roots: [SyncMessage.SubscribeRoot(id: tesis, recursive: true)])
        let (s0, r0) = await run(a, b)
        XCTAssertEqual(s0.end, .done); XCTAssertEqual(r0.end, .done)
        let link = "Ver lienzo://b/\(c)"
        XCTAssertTrue(try a.store.items(in: t).contains { $0.content.text == link })

        try a.store.write(actor: Actor.user) { _ = try $0.moveBoard(c, toParent: d) }
        let (tx, ty) = SyncMemoryTransport.pair(initiatorPin: a.pin, responderPin: b.pin)
        a.hooks.reset(); b.hooks.reset()
        async let rx = a.session().run(over: tx)
        async let ry = b.session().run(over: CuttingTransport(ty, afterCommits: 1))
        let (cutA, cutB) = await (rx, ry)
        XCTAssertNotEqual(cutA.end, .done); XCTAssertNotEqual(cutB.end, .done)
        XCTAssertEqual(try b.store.board(try XCTUnwrap(b.local(capitulo)))?.parentId, nil, "B holds the transient detachment")

        let (s1, r1) = await run(a, b)
        XCTAssertEqual(s1.end, .done); XCTAssertEqual(r1.end, .done)
        XCTAssertEqual(try b.service.engine.reviews().filter { $0.state != .resolved }.count, 0, "no review")
        XCTAssertEqual(try b.service.engine.heads(doc: capitulo).map(\.kind), [.update], "no exit from B")
        XCTAssertTrue(try a.store.items(in: t).contains { $0.content.text == link }, "A keeps its deep link")
        let bt = try XCTUnwrap(b.local(tesis)), bc = try XCTUnwrap(b.local(capitulo)), bd = try XCTUnwrap(b.local(destino))
        XCTAssertEqual(try b.store.board(bc)?.parentId, bd)
        XCTAssertEqual(try b.store.items(in: bt).filter { $0.kind == .board }.map(\.content.linkedBoardId), [bd])
        XCTAssertEqual(try b.store.items(in: bd).filter { $0.kind == .board }.map(\.content.linkedBoardId), [bc])
        let visible = SyncVisibility(documents: [tesis, capitulo, destino])
        for doc in [tesis, capitulo, destino] {
            func digest(_ x: SyncDevice) throws -> SHA256Hex {
                try x.service.adapter.export(doc: doc, rev: SessionTests.rev, parents: [], author: SessionTests.author, visibility: visible).digest
            }
            XCTAssertEqual(try digest(b), try digest(a), "\(doc)")
        }
        // B's engine only takes Capítulo's own revision once it is back in B's scope (Destino's card adopted it in
        // the reconnection), so it may come one round later; its content already matches. Then rounds are clean.
        let (s2, r2) = await run(a, b)
        XCTAssertEqual(s2.end, .done); XCTAssertEqual(r2.end, .done)
        XCTAssertEqual(try b.service.engine.heads(doc: capitulo).map(\.rev), try a.service.engine.heads(doc: capitulo).map(\.rev))
        for (x, y) in [(b!, a!), (a!, b!)] {
            let (s3, r3) = await run(x, y)
            XCTAssertEqual(s3.end, .done); XCTAssertEqual(r3.end, .done)
            XCTAssertEqual([s3.bytesIn, s3.bytesOut], [0, 0], "a clean repeat round")
        }
        XCTAssertTrue(try a.store.items(in: t).contains { $0.content.text == link }, "A keeps its deep link")
    }
}

/// Closes the connection right after this side sent `afterCommits` COMMITTED receipts (a connection dropped mid-session).
final class CuttingTransport: SyncTransport, @unchecked Sendable {
    let inner: SyncTransport
    let limit: Int
    private var commits = 0
    init(_ inner: SyncTransport, afterCommits: Int) { self.inner = inner; limit = afterCommits }
    var role: SyncRole { inner.role }
    var peerPin: SHA256Hex { inner.peerPin }
    func send(_ frame: SyncFrame) async throws {
        try await inner.send(frame)
        if frame.kind == .json, case .committed? = try? SyncMessageCodec.decode(frame.body) {
            commits += 1
            if commits >= limit { inner.close() }
        }
    }
    func receive() async throws -> SyncFrame? { try await inner.receive() }
    func close() { inner.close() }
}
