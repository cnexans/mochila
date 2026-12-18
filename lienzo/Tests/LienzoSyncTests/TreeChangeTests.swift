import Foundation
import LienzoCore
import LienzoSync
import MochilaSyncCore
import XCTest

/// Structural changes after a first sync (RFC «Deletion and restore», «Lienzo moves across grants»): deleting a board
/// inside a shared scope reaches the peer and the pair stays clean; moving a board between visible parents never
/// leaves it in conflict.
final class TreeChangeTests: XCTestCase {
    var a: SyncDevice!
    var b: SyncDevice!

    override func setUpWithError() throws {
        a = try SyncDevice("a")
        b = try SyncDevice("b")
        for d in [a!, b!] {
            let bare = LienzoSyncAdapter(store: d.store)
            try bare.enable()
            d.adapter = bare
        }
        try a.trust(b); try b.trust(a)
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

    /// Boards by title on `d`, created by `make` on A.
    func logical(_ d: SyncDevice, _ title: String, includeDeleted: Bool = false) throws -> WireUUID {
        let board = try XCTUnwrap(try d.store.boards(includeDeleted: includeDeleted).first { $0.title == title }, title)
        return try d.service.adapter.ids.logicalOrCreate(.board, board.id)
    }

    func live(_ d: SyncDevice) throws -> Set<String> { Set(try d.store.boards().map(\.title)) }

    /// A clean round: both ends done, nothing moves, no plan errors.
    func assertClean(_ label: String, file: StaticString = #filePath, line: UInt = #line) async {
        for (x, y) in [(a!, b!), (b!, a!)] {
            let (sx, sy) = await run(x, y)
            XCTAssertEqual(sx.end, .done, "\(label) \(x.name)→\(y.name)", file: file, line: line)
            XCTAssertEqual(sy.end, .done, "\(label) \(x.name)→\(y.name)", file: file, line: line)
            XCTAssertEqual([sx.bytesIn, sx.bytesOut, sy.bytesIn, sy.bytesOut], [0, 0, 0, 0], "\(label) repeat", file: file, line: line)
            XCTAssertEqual(x.hooks.planErrors + y.hooks.planErrors, [], "\(label)", file: file, line: line)
        }
    }

    /// P owns C; R is a root board; each has a note.
    func seed() throws {
        try a.store.write(actor: Actor.user) { w in
            let p = try w.createBoard(title: "P").board
            _ = try w.addNote(to: p.id, text: "en P")
            let c = try w.createBoard(title: "C", parentId: p.id).board
            _ = try w.addNote(to: c.id, text: "en C")
            let r = try w.createBoard(title: "R").board
            _ = try w.addNote(to: r.id, text: "en R")
        }
    }

    func deleteOnA(_ title: String) throws {
        let id = try XCTUnwrap(try a.store.boards().first { $0.title == title }?.id)
        try a.store.write(actor: Actor.user) { _ = try $0.deleteBoard(id) }
    }

    func checkDeletes(firstRoundDone: Bool = true) async throws {
        // A child board, then a root board.
        try deleteOnA("C")
        let (s1, r1) = await run(a, b)
        XCTAssertEqual(s1.end, .done); XCTAssertEqual(r1.end, .done)
        XCTAssertEqual(try live(b), ["P", "R"])
        XCTAssertEqual(try b.store.items(in: try XCTUnwrap(b.local(logical(a, "P")))).filter { $0.kind == .board }.count, 0)
        await assertClean("after child delete")
        try deleteOnA("R")
        let (s2, r2) = await run(a, b)
        XCTAssertEqual(s2.end, .done); XCTAssertEqual(r2.end, .done)
        XCTAssertEqual(try live(b), ["P"])
        await assertClean("after root delete")
        // Later edits still travel.
        _ = try a.store.write(actor: Actor.user) { try $0.addNote(to: try XCTUnwrap(self.a.local(self.logical(self.a, "P"))), text: "después") }
        _ = await run(a, b)
        XCTAssertTrue(try b.store.items(in: try XCTUnwrap(b.local(logical(a, "P")))).contains { $0.content.text == "después" })
    }

    func testDeletesUnderALibraryGrantReachThePeerAndStayClean() async throws {
        try seed()
        try a.service.propose(peer: b.pin, roots: [SyncMessage.SubscribeRoot(id: LienzoSyncAdapter.libraryID, recursive: true)])
        _ = await run(a, b)
        XCTAssertEqual(try live(b), ["P", "C", "R"])
        try await checkDeletes()
    }

    func testDeleteUnderARecursiveBoardGrantReachesThePeerAndStaysClean() async throws {
        try seed()
        try a.service.propose(peer: b.pin, roots: [SyncMessage.SubscribeRoot(id: try logical(a, "P"), recursive: true)])
        _ = await run(a, b)
        XCTAssertEqual(try live(b), ["P", "C"])
        try deleteOnA("C")
        let (s, r) = await run(a, b)
        XCTAssertEqual(s.end, .done); XCTAssertEqual(r.end, .done)
        XCTAssertEqual(try live(b), ["P"])
        await assertClean("after child delete")
        // The selected root itself.
        try deleteOnA("P")
        let (s2, r2) = await run(a, b)
        XCTAssertEqual(s2.end, .done); XCTAssertEqual(r2.end, .done)
        XCTAssertEqual(try live(b), [])
        await assertClean("after root delete")
    }

    /// RFC «Lienzo moves across grants», row «Both»: P/C and Q are shared; one side moves C under Q. Every board commits
    /// in the next round, the pair stays clean and later edits of C still travel (no permanent conflict).
    func checkMoveBetweenVisibleParents(mover x: SyncDevice, other y: SyncDevice) async throws {
        try a.store.write(actor: Actor.user) { w in _ = try w.createBoard(title: "Q") }
        try a.service.propose(peer: b.pin, roots: [SyncMessage.SubscribeRoot(id: LienzoSyncAdapter.libraryID, recursive: true)])
        _ = await run(a, b)
        XCTAssertEqual(try live(b), ["P", "C", "R", "Q"])
        await assertClean("first sync")
        let c = try XCTUnwrap(x.local(logical(x, "C"))), q = try XCTUnwrap(x.local(logical(x, "Q")))
        try x.store.write(actor: Actor.user) { _ = try $0.moveBoard(c, toParent: q) }
        let (sx, sy) = await run(x, y)
        XCTAssertEqual(sx.end, .done); XCTAssertEqual(sy.end, .done)
        XCTAssertEqual(x.hooks.planErrors + y.hooks.planErrors, [])
        XCTAssertFalse(sx.sent.values.contains { $0 != .committed }, "\(sx.sent)")
        for d in [x, y] {
            let cy = try XCTUnwrap(d.local(logical(x, "C"))), qy = try XCTUnwrap(d.local(logical(x, "Q")))
            let py = try XCTUnwrap(d.local(logical(x, "P")))
            XCTAssertEqual(try d.store.board(cy)?.parentId, qy, d.name)
            XCTAssertEqual(try d.store.items(in: qy).filter { $0.kind == .board }.map(\.content.linkedBoardId), [cy], d.name)
            XCTAssertEqual(try d.store.items(in: py).filter { $0.kind == .board }.count, 0, d.name)
            XCTAssertEqual(try d.store.integrityCheck(), "ok")
        }
        await assertClean("after move")
        for d in [x, y] { XCTAssertEqual(try d.digest(logical(x, "C")), try x.digest(logical(x, "C"))) }
        // C keeps syncing both ways.
        for (from, to) in [(y, x), (x, y)] {
            let cl = try XCTUnwrap(from.local(logical(x, "C")))
            _ = try from.store.write(actor: Actor.user) { try $0.addNote(to: cl, text: "de \(from.name)") }
            let (s1, s2) = await run(from, to)
            XCTAssertEqual(s1.sent.values.filter { $0 == .committed }.count, 1, "\(s1.sent)")
            XCTAssertEqual(s2.end, .done)
            XCTAssertTrue(try to.store.items(in: try XCTUnwrap(to.local(logical(x, "C")))).contains { $0.content.text == "de \(from.name)" })
        }
        await assertClean("after edits")
    }

    func testMoveBetweenVisibleParentsOnTheSenderCommits() async throws {
        try seed()
        try await checkMoveBetweenVisibleParents(mover: a, other: b)
    }

    func testMoveBetweenVisibleParentsOnTheReceiverCommits() async throws {
        try seed()
        try await checkMoveBetweenVisibleParents(mover: b, other: a)
    }

    /// Row «Both» for a deletion of a whole subtree: P (owning C) goes to the trash on one side; both arrive deleted.
    func testDeletedSubtreeArrivesDeletedAndStaysClean() async throws {
        try seed()
        try a.service.propose(peer: b.pin, roots: [SyncMessage.SubscribeRoot(id: LienzoSyncAdapter.libraryID, recursive: true)])
        _ = await run(a, b)
        try deleteOnA("P")
        let (s, r) = await run(a, b)
        XCTAssertEqual(s.end, .done); XCTAssertEqual(r.end, .done)
        XCTAssertEqual(a.hooks.planErrors + b.hooks.planErrors, [])
        XCTAssertEqual(try live(b), ["R"])
        await assertClean("after subtree delete")
    }

    /// RFC «Deletion and restore»: a remote delete of P deletes P only. B edited C (inside P) concurrently: C's own
    /// delete does not fast-forward over B's edit, and P's delete does not take C with it, so B's work stays live
    /// (detached to the root) instead of going to the trash with P.
    func testRemoteParentDeleteSparesAChildWithConcurrentWork() async throws {
        try seed()
        try a.service.propose(peer: b.pin, roots: [SyncMessage.SubscribeRoot(id: LienzoSyncAdapter.libraryID, recursive: true)])
        _ = await run(a, b)
        XCTAssertEqual(try live(b), ["P", "C", "R"])
        let cb = try XCTUnwrap(b.local(logical(a, "C")))
        _ = try b.store.write(actor: Actor.user) { try $0.addNote(to: cb, text: "de b") }
        try deleteOnA("P")
        _ = await run(a, b)
        XCTAssertEqual(try live(b), ["C", "R"])
        XCTAssertNil(try b.store.board(cb)?.parentId)
        XCTAssertTrue(try b.store.items(in: cb).contains { $0.content.text == "de b" })
        XCTAssertEqual(try b.store.integrityCheck(), "ok")
    }

    /// Row «Source only»: P is shared (recursive), H is not; A moves C from P to H. B keeps C, detached to its root (never
    /// deleted, no hidden parent), P loses its card, and C's later edits stay on A.
    func testMoveOutOfTheSharedSubtreeDetachesTheChildOnThePeer() async throws {
        // Regression: B still held C in its recursive scope and planned it back (base nil); A, holding C outside its
        // scope, answered UNAUTHORIZED and closed the round. The engine no longer offers a document the peer
        // acknowledged but stopped advertising.
        try seed()
        try a.store.write(actor: Actor.user) { w in _ = try w.createBoard(title: "H") }
        try a.service.propose(peer: b.pin, roots: [SyncMessage.SubscribeRoot(id: try logical(a, "P"), recursive: true)])
        _ = await run(a, b)
        XCTAssertEqual(try live(b), ["P", "C"])
        let c = try XCTUnwrap(a.local(logical(a, "C"))), h = try XCTUnwrap(a.local(logical(a, "H")))
        try a.store.write(actor: Actor.user) { _ = try $0.moveBoard(c, toParent: h) }
        let (s, r) = await run(a, b)
        XCTAssertEqual(s.end, .done); XCTAssertEqual(r.end, .done)
        XCTAssertEqual(a.hooks.planErrors + b.hooks.planErrors, [])
        XCTAssertEqual(try live(b), ["P", "C"])
        let cb = try XCTUnwrap(b.local(logical(a, "C")))
        XCTAssertNil(try b.store.board(cb)?.parentId)
        XCTAssertEqual(try b.store.items(in: try XCTUnwrap(b.local(logical(a, "P")))).filter { $0.kind == .board }.count, 0)
        XCTAssertFalse(try b.store.boards().contains { $0.title == "H" })
        // Regression: the move travelled only as updates, so B stored no scope exit and showed no detached notice.
        // A sends an `exit` without destination metadata; B's head for C is that exit (the controller's notice).
        let cl = try logical(a, "C")
        let exitA = try XCTUnwrap(try a.service.engine.heads(doc: cl).first)
        XCTAssertEqual(exitA.kind, .exit)
        XCTAssertEqual(try b.service.engine.heads(doc: cl).first?.rev, exitA.rev)
        let exitManifest = try SyncManifestCodec.decode(try XCTUnwrap(try b.service.engine.manifest(digest: exitA.digest)), expecting: nil)
        XCTAssertNil(exitManifest.root); XCTAssertEqual(exitManifest.records, []); XCTAssertEqual(exitManifest.affected, [cl])
        XCTAssertFalse(String(decoding: try XCTUnwrap(try b.service.engine.manifest(digest: exitA.digest)), as: UTF8.self)
            .contains(try logical(a, "H").string), "no destination")
        await assertClean("after move out")
        _ = try a.store.write(actor: Actor.user) { try $0.addNote(to: c, text: "ya no compartido") }
        _ = await run(a, b)
        XCTAssertFalse(try b.store.items(in: cb).contains { $0.content.text == "ya no compartido" })
        // B's own edits to its detached copy stay local, and every round stays clean.
        _ = try b.store.write(actor: Actor.user) { try $0.addNote(to: cb, text: "copia de b") }
        await assertClean("after edits on both detached copies")
        XCTAssertFalse(try a.store.items(in: c).contains { $0.content.text == "copia de b" })
        XCTAssertEqual(try b.store.integrityCheck(), "ok")
    }

    /// Review round 3: after the scope exit, B deletes its detached copy of C. The deletion stays on B (source only):
    /// A's board C, now under A's private board H, stays live there and every round stays clean.
    func testDeletingTheDetachedCopyLeavesTheSourceBoardAlone() async throws {
        try seed()
        try a.store.write(actor: Actor.user) { w in _ = try w.createBoard(title: "H") }
        try a.service.propose(peer: b.pin, roots: [SyncMessage.SubscribeRoot(id: try logical(a, "P"), recursive: true)])
        _ = await run(a, b)
        XCTAssertEqual(try live(b), ["P", "C"])
        let c = try XCTUnwrap(a.local(logical(a, "C"))), h = try XCTUnwrap(a.local(logical(a, "H")))
        try a.store.write(actor: Actor.user) { _ = try $0.moveBoard(c, toParent: h) }
        _ = await run(a, b)
        let cb = try XCTUnwrap(b.local(logical(a, "C")))
        XCTAssertNil(try b.store.board(cb)?.parentId)
        try b.store.write(actor: Actor.user) { _ = try $0.deleteBoard(cb) }
        await assertClean("after B deletes its detached copy")
        XCTAssertTrue(try live(a).contains("C"), "A's board C is not trashed by B's local deletion")
        XCTAssertEqual(try a.store.board(c)?.parentId, h, "A's board C stays under its private parent")
        XCTAssertFalse(try live(b).contains("C"))
    }

    /// Back in scope after an exit: A moves C from H back under P; B places C under P again and receives the edits A
    /// made while C was outside the selection.
    func testMoveBackIntoTheSharedSubtreeAfterAScopeExit() async throws {
        try seed()
        try a.store.write(actor: Actor.user) { w in _ = try w.createBoard(title: "H") }
        try a.service.propose(peer: b.pin, roots: [SyncMessage.SubscribeRoot(id: try logical(a, "P"), recursive: true)])
        _ = await run(a, b)
        let c = try XCTUnwrap(a.local(logical(a, "C"))), h = try XCTUnwrap(a.local(logical(a, "H")))
        let p = try XCTUnwrap(a.local(logical(a, "P")))
        try a.store.write(actor: Actor.user) { _ = try $0.moveBoard(c, toParent: h) }
        _ = await run(a, b)
        XCTAssertEqual(try b.service.engine.heads(doc: try logical(a, "C")).first?.kind, .exit)
        _ = try a.store.write(actor: Actor.user) { try $0.addNote(to: c, text: "afuera") }
        try a.store.write(actor: Actor.user) { _ = try $0.moveBoard(c, toParent: p) }
        let (s, r) = await run(a, b)
        XCTAssertEqual(s.end, .done); XCTAssertEqual(r.end, .done)
        XCTAssertEqual(a.hooks.planErrors + b.hooks.planErrors, [])
        let cb = try XCTUnwrap(b.local(logical(a, "C"))), pb = try XCTUnwrap(b.local(logical(a, "P")))
        XCTAssertEqual(try b.store.board(cb)?.parentId, pb)
        XCTAssertTrue(try b.store.items(in: cb).contains { $0.content.text == "afuera" })
        XCTAssertEqual(try b.service.engine.heads(doc: try logical(a, "C")).first?.kind, .update)
        await assertClean("after move back")
    }

    /// Row «Destination only»: Q is shared (recursive), H is not; A moves C (with its note) from H into Q. B receives C
    /// under Q with Q's ownership card and nothing of H.
    func testMoveIntoTheSharedSubtreeInstallsTheChildOnThePeer() async throws {
        try a.store.write(actor: Actor.user) { w in
            let h = try w.createBoard(title: "H").board
            let c = try w.createBoard(title: "C", parentId: h.id).board
            _ = try w.addNote(to: c.id, text: "en C")
            _ = try w.createBoard(title: "Q")
        }
        try a.service.propose(peer: b.pin, roots: [SyncMessage.SubscribeRoot(id: try logical(a, "Q"), recursive: true)])
        _ = await run(a, b)
        XCTAssertEqual(try live(b), ["Q"])
        let c = try XCTUnwrap(a.local(logical(a, "C"))), q = try XCTUnwrap(a.local(logical(a, "Q")))
        try a.store.write(actor: Actor.user) { _ = try $0.moveBoard(c, toParent: q) }
        let (s, r) = await run(a, b)
        XCTAssertEqual(s.end, .done); XCTAssertEqual(r.end, .done)
        XCTAssertEqual(a.hooks.planErrors + b.hooks.planErrors, [])
        XCTAssertEqual(try live(b), ["Q", "C"])
        let cb = try XCTUnwrap(b.local(logical(a, "C"))), qb = try XCTUnwrap(b.local(logical(a, "Q")))
        XCTAssertEqual(try b.store.board(cb)?.parentId, qb)
        XCTAssertEqual(try b.store.items(in: qb).filter { $0.kind == .board }.map(\.content.linkedBoardId), [cb])
        XCTAssertTrue(try b.store.items(in: cb).contains { $0.content.text == "en C" })
        await assertClean("after move in")
    }

    /// The harness's Lienzo scenario (sync/e2e orchestrator `lienzo_scenarios`): T owns C, H is unselected; edits travel
    /// both ways (notes and connections), then A moves C under H. B keeps C detached and every later round is clean.
    func testHarnessScenarioMoveOutAfterEditsStaysClean() async throws {
        try a.store.write(actor: Actor.user) { w in
            let t = try w.createBoard(title: "T").board
            _ = try w.addNote(to: t.id, text: "Idea inicial")
            _ = try w.addNote(to: t.id, text: "Segunda idea")
            let c = try w.createBoard(title: "C", parentId: t.id).board
            _ = try w.addNote(to: c.id, text: "Borrador")
            let h = try w.createBoard(title: "H").board
            _ = try w.addNote(to: h.id, text: "Nota privada")
        }
        try b.store.write(actor: Actor.user) { w in
            let s = try w.createBoard(title: "S").board
            _ = try w.addNote(to: s.id, text: "Nota local de B")
        }
        try a.service.propose(peer: b.pin, roots: [SyncMessage.SubscribeRoot(id: try logical(a, "T"), recursive: true)])
        _ = await polled(a, b)
        XCTAssertEqual(try live(b), ["S", "T", "C"])
        func edit(_ d: SyncDevice, _ n: Int) throws {
            let t = try XCTUnwrap(d.local(logical(a, "T")))
            try d.store.write(actor: Actor.user) { w in
                let items = try d.store.items(in: t)
                let first = try XCTUnwrap(items.first { $0.content.text?.hasPrefix("Idea inicial") == true })
                let second = try XCTUnwrap(items.first { $0.content.text == "Segunda idea" })
                var patch = ItemPatch()
                patch.text = "Idea inicial\nEdición \(n) desde \(d.name)"
                _ = try w.editItem(first.id, patch)
                let note = try w.addNote(to: t, text: "Nota \(n) desde \(d.name)")
                _ = try w.connect(from: second.id, to: note.id, label: "flecha \(n)")
            }
        }
        try edit(a, 1)
        _ = await polled(a, b)
        try edit(b, 2)
        _ = await polled(b, a)
        await assertClean("after edits")
        let c = try XCTUnwrap(a.local(logical(a, "C"))), h = try XCTUnwrap(a.local(logical(a, "H")))
        try a.store.write(actor: Actor.user) { _ = try $0.moveBoard(c, toParent: h) }
        // The app's status screen reads the change feed between rounds («Cambios pendientes»): a read, never a capture.
        for d in [a!, b!] { _ = try d.adapter.changes(since: try d.service.engine.generationCursor()) }
        let (s, r) = await polled(a, b)
        XCTAssertEqual(s.end, .done); XCTAssertEqual(r.end, .done)
        XCTAssertEqual(a.hooks.planErrors + b.hooks.planErrors, [])
        for d in [a!, b!] { _ = try d.adapter.changes(since: try d.service.engine.generationCursor()) }
        let cb = try XCTUnwrap(b.local(logical(a, "C")))
        XCTAssertNil(try b.store.board(cb)?.parentId)
        XCTAssertFalse(try b.store.boards().contains { $0.title == "H" })
        await assertClean("after move out")
    }

    /// Exports made before a grant activates hide every other board (a proposed grant discloses nothing), so a child's
    /// `parentId` is null then. The round that activates the grant must export again with the new visibility even when
    /// this adapter never saw the old scope: the app restarted since (a fresh adapter), or its status screen read the
    /// change feed between the activation and the capture. Otherwise the child arrives detached (parent=null).
    func testChildKeepsItsParentWhenTheGrantActivatesAfterARestart() async throws {
        try seed()
        _ = await run(a, b) // paired, nothing shared: this capture exports every board with nothing else visible
        a.adapter = LienzoSyncAdapter(store: a.store) // the app restarts
        try a.service.propose(peer: b.pin, roots: [SyncMessage.SubscribeRoot(id: try logical(a, "P"), recursive: true)])
        _ = await run(a, b)
        XCTAssertEqual(try live(b), ["P", "C"])
        let cb = try XCTUnwrap(b.local(logical(a, "C"))), pb = try XCTUnwrap(b.local(logical(a, "P")))
        XCTAssertEqual(try b.store.board(cb)?.parentId, pb, "the child keeps its parent")
        await assertClean("after first sync")
    }

    func testChildKeepsItsParentWhenTheStatusScreenReadsTheFeedBeforeTheCapture() async throws {
        try seed()
        _ = await run(a, b)
        try a.service.propose(peer: b.pin, roots: [SyncMessage.SubscribeRoot(id: try logical(a, "P"), recursive: true)])
        // The status screen reads the feed right after the grant activates, before the round's second capture.
        let hooked = ReadingHooks(base: a.hooks, read: { [a] in _ = try? a!.adapter.changes(since: (try? a!.service.engine.generationCursor()) ?? 0) })
        let (tx, ty) = SyncMemoryTransport.pair(initiatorPin: a.pin, responderPin: b.pin)
        var ctx = a.session().context
        ctx.hooks = hooked
        async let rx = SyncSession(context: ctx).run(over: tx)
        async let ry = b.session().run(over: ty)
        let (sx, sy) = await (rx, ry)
        XCTAssertEqual(sx.end, .done); XCTAssertEqual(sy.end, .done)
        XCTAssertEqual(try live(b), ["P", "C"], "\(sx) \(sy)")
        let cb = try XCTUnwrap(b.local(logical(a, "C"))), pb = try XCTUnwrap(b.local(logical(a, "P")))
        XCTAssertEqual(try b.store.board(cb)?.parentId, pb, "the child keeps its parent")
    }

    /// A round between status-screen refreshes: the controller reads the change feed before and after every round.
    func polled(_ x: SyncDevice, _ y: SyncDevice) async -> (SyncSessionSummary, SyncSessionSummary) {
        for d in [a!, b!] { _ = try? d.adapter.changes(since: (try? d.service.engine.generationCursor()) ?? 0) }
        let r = await run(x, y)
        for d in [a!, b!] { _ = try? d.adapter.changes(since: (try? d.service.engine.generationCursor()) ?? 0) }
        return r
    }
}

/// Session hooks that run `read` when the round activates a grant (the controller refreshes its status screen then).
final class ReadingHooks: SyncSessionHooks, @unchecked Sendable {
    let base: SyncSessionHooks
    let read: () -> Void
    init(base: SyncSessionHooks, read: @escaping () -> Void) { self.base = base; self.read = read }
    func decide(_ proposal: SyncScopeProposal) async -> Bool { await base.decide(proposal) }
    func event(_ event: SyncSessionEvent) {
        if case .scopeChanged(_, .active) = event { read() }
        base.event(event)
    }
}
