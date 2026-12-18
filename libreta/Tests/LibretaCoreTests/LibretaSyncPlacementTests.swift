import XCTest
@_spi(Lecturas) @_spi(Sync) @testable import LibretaCore
import LibretaSync
import MochilaSyncCore

/// Folder placement across a sync (WIRE.md «Libreta documents»): recursive folder grants keep the hierarchy, a parent
/// that has not arrived is waited for instead of created as a placeholder, a move to the library root propagates in a
/// library grant, and a remote folder delete trashes only that folder.
final class LibretaSyncPlacementTests: XCTestCase {
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("libreta-sync-placement-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func pair(_ a: SyncLibrary, _ b: SyncLibrary) throws {
        try a.service.trust(b.peer)
        try b.service.trust(a.peer)
    }

    func run(_ a: SyncLibrary, _ b: SyncLibrary, file: StaticString = #filePath, line: UInt = #line) async -> (SyncSessionSummary, SyncSessionSummary) {
        let (ta, tb) = SyncMemoryTransport.pair(initiatorPin: a.pin, responderPin: b.pin)
        async let ra = a.service.round(over: ta, localPin: a.pin)
        async let rb = b.service.round(over: tb, localPin: b.pin)
        let (x, y) = await (ra, rb)
        XCTAssertEqual(x.end, .done, file: file, line: line)
        XCTAssertEqual(y.end, .done, file: file, line: line)
        for o in Array(x.sent.values) + Array(x.received.values) + Array(y.sent.values) + Array(y.received.values) {
            XCTAssertEqual(o, .committed, "no conflict or rejection", file: file, line: line)
        }
        return (x, y)
    }

    func share(_ roots: [SyncMessage.SubscribeRoot], from a: SyncLibrary, to b: SyncLibrary) async throws {
        try a.service.propose(peer: b.pin, roots: roots)
        try b.service.approve(peer: a.pin)
        _ = await run(a, b)
        XCTAssertEqual(try a.grant(b.peer)?.state, .active)
    }

    func folder(_ lib: SyncLibrary, _ title: String) throws -> Folder? {
        try lib.store.allFolders().first { $0.title == title && $0.deletedAt == nil }
    }

    /// PRD «Folder and its entire subtree»: a recursive folder grant keeps folder, subfolder and notebook placement on
    /// the receiver, also for a notebook captured before the folder was granted (it was shared alone with another peer
    /// first), and an edit on the receiver comes back without moving anything.
    func testRecursiveFolderGrantKeepsPlacement() async throws {
        let a = try SyncLibrary("a", root: root), b = try SyncLibrary("b", root: root), c = try SyncLibrary("c", root: root)
        try pair(a, b)
        try pair(a, c)
        let f = try a.store.createFolder(title: "Facultad")
        let g = try a.store.createFolder(title: "Física", parentId: f.id)
        let n1 = try a.store.createNotebook(title: "Álgebra", folderId: f.id)
        let n2 = try a.store.createNotebook(title: "Óptica", folderId: g.id)
        try a.addStroke(n2)
        _ = try a.store.createNotebook(title: "Privada")

        // N2 alone with C first: captured with its folder redacted.
        try await share([try a.service.root(notebook: n2.id)], from: a, to: c)
        XCTAssertNil(try c.notebooks(titled: "Óptica").first?.folderId)
        XCTAssertTrue(try c.store.allFolders().isEmpty, "no placeholder for a redacted folder")

        try await share([try a.service.root(folder: f.id)], from: a, to: b)
        let fb = try XCTUnwrap(folder(b, "Facultad"))
        let gb = try XCTUnwrap(folder(b, "Física"))
        XCTAssertNil(fb.parentId, "the granted folder's own parent is redacted: root")
        XCTAssertEqual(gb.parentId, fb.id)
        XCTAssertEqual(try b.notebooks(titled: "Álgebra").first?.folderId, fb.id)
        let n2b = try XCTUnwrap(b.notebooks(titled: "Óptica").first)
        XCTAssertEqual(n2b.folderId, gb.id)
        XCTAssertEqual(try b.elementCount(n2b), 1)
        XCTAssertTrue(try b.notebooks(titled: "Privada").isEmpty)
        XCTAssertEqual(try b.store.allFolders().count, 2, "no placeholder folders")

        // Edit on B; it comes back to A with placement intact, and nothing echoes.
        try b.addStroke(n2b, x: 90)
        _ = await run(b, a)
        XCTAssertEqual(try a.elementCount(n2), 2)
        XCTAssertEqual(try a.store.notebook(n2.id)?.folderId, g.id)
        XCTAssertEqual(try a.store.notebook(n1.id)?.folderId, f.id)
        XCTAssertEqual(try a.store.folder(g.id)?.parentId, f.id)
        let again = await run(a, b)
        XCTAssertEqual(again.0.bytesIn + again.0.bytesOut, 0)
        // C learns the folder-placed revision without getting a placeholder for the folder it cannot see.
        _ = await run(a, c)
        XCTAssertEqual(try c.notebooks(titled: "Óptica").first.map(c.elementCount), 2)
        XCTAssertTrue(try c.store.allFolders().isEmpty, "a parent outside C's grant is never created as a placeholder")
        XCTAssertNil(try c.notebooks(titled: "Óptica").first?.folderId)
    }

    /// A notebook whose folder has not arrived waits at its placement; when the folder's own revision arrives later, it
    /// is adopted under it, and the waiting is never captured as a local revision (no conflict with the owner).
    func testNotebookWaitsForItsFolderWithoutPlaceholder() async throws {
        let a = try SyncLibrary("a", root: root), b = try SyncLibrary("b", root: root), c = try SyncLibrary("c", root: root)
        try pair(a, b)
        try pair(a, c)
        let f = try a.store.createFolder(title: "Clases")
        let n = try a.store.createNotebook(title: "Apuntes", folderId: f.id)
        // F is visible to C, so N's revision names it; B gets only N.
        try await share([try a.service.root(folder: f.id)], from: a, to: c)
        try await share([try a.service.root(notebook: n.id)], from: a, to: b)
        let nb = try XCTUnwrap(b.notebooks(titled: "Apuntes").first)
        XCTAssertNil(nb.folderId)
        XCTAssertTrue(try b.store.allFolders().isEmpty, "no placeholder")
        // B edits while waiting, then A widens B's grant to the folder: N moves under it, no conflict.
        try b.addStroke(nb)
        _ = await run(b, a)
        XCTAssertEqual(try a.store.notebook(n.id)?.folderId, f.id, "B's waiting placement never moved A's notebook")
        try await share([try a.service.root(folder: f.id)], from: a, to: b)
        let fb = try XCTUnwrap(folder(b, "Clases"))
        XCTAssertEqual(try b.store.notebook(nb.id)?.folderId, fb.id)
        XCTAssertTrue(try b.service.engine.reviews().isEmpty)
        let again = await run(b, a)
        XCTAssertEqual(again.0.sent.count, 0, "adopting the folder is not a new edit")
        XCTAssertEqual(try a.store.notebook(n.id)?.folderId, f.id)
    }

    /// PRD «moves inside a selected tree propagate»: in a library grant, a move to the library root reaches the peer
    /// (the library ID is the same on every device and means the root), both ways.
    func testMoveToRootPropagatesInLibraryGrant() async throws {
        let a = try SyncLibrary("a", root: root), b = try SyncLibrary("b", root: root)
        try pair(a, b)
        let f = try a.store.createFolder(title: "Carpeta")
        let n = try a.store.createNotebook(title: "Movida", folderId: f.id)
        let m = try a.store.createNotebook(title: "Quieta", folderId: f.id)
        try await share([try a.service.libraryRoot()], from: a, to: b)
        let fb = try XCTUnwrap(folder(b, "Carpeta"))
        let nb = try XCTUnwrap(b.notebooks(titled: "Movida").first)
        XCTAssertEqual(nb.folderId, fb.id)

        try a.store.moveNotebook(n.id, to: nil)
        _ = await run(a, b)
        XCTAssertNil(try b.store.notebook(nb.id)?.folderId, "the move to the root propagated")
        XCTAssertEqual(try b.notebooks(titled: "Quieta").first?.folderId, fb.id)

        // B's library is in the same grant: B's move to the root comes back too.
        let mb = try XCTUnwrap(b.notebooks(titled: "Quieta").first)
        try b.store.moveNotebook(mb.id, to: nil)
        _ = await run(b, a)
        XCTAssertNil(try a.store.notebook(m.id)?.folderId)
        let again = await run(a, b)
        XCTAssertEqual(again.0.bytesIn + again.0.bytesOut, 0)
    }

    /// The apps build `LibretaSyncAdapter` directly (SyncAppHost.makeAdapter, Android SyncServices.openAdapter) and never
    /// set `scope`: export must still widen visibility with the active grants read from the library, so a notebook in a
    /// granted folder keeps its `folderId` and a subfolder its `parentId` (regression: both exported null in the apps).
    func testAdapterBuiltLikeTheAppsWidensWithActiveGrants() async throws {
        let a = try SyncLibrary("a", root: root), b = try SyncLibrary("b", root: root)
        try pair(a, b)
        let f = try a.store.createFolder(title: "Facultad")
        let g = try a.store.createFolder(title: "Física", parentId: f.id)
        let n = try a.store.createNotebook(title: "Óptica", folderId: g.id)
        try await share([try a.service.root(folder: f.id)], from: a, to: b)

        let sql = LibretaSyncSQL(store: a.store)
        let app = LibretaSyncAdapter(store: a.store, sql: sql, ids: SyncStoreIDMap(store: SQLSyncStore(sql: sql)))
        XCTAssertNil(app.scope, "the apps never set it")
        try app.enable()
        func rootField(_ doc: WireUUID, _ key: String) throws -> String? {
            let r = try app.export(doc: doc, rev: .random(), parents: [], author: .random(), visibility: SyncVisibility(documents: [doc]))
            let payload = try XCTUnwrap(r.records[try XCTUnwrap(r.manifest.records.first { $0.id == doc }).hash])
            return try XCTUnwrap(JSONValue.parse(payload)[key]).stringValue
        }
        let fl = try a.service.adapter.exporter.logical(document: .folder, f.id)
        let gl = try a.service.adapter.exporter.logical(document: .folder, g.id)
        let nl = try a.service.adapter.exporter.logical(document: .notebook, n.id)
        XCTAssertEqual(try rootField(nl, "folderId"), gl.string)
        XCTAssertEqual(try rootField(gl, "parentId"), fl.string)
        XCTAssertNil(try rootField(fl, "parentId"), "the granted folder's own parent (the library) stays redacted")
        XCTAssertEqual(try app.grantScope(), try a.service.scopeDocuments())

        // And end to end: a move between granted folders reaches the peer.
        try a.store.moveNotebook(n.id, to: f.id)
        _ = await run(a, b)
        XCTAssertEqual(try b.notebooks(titled: "Óptica").first?.folderId, try folder(b, "Facultad")?.id)
    }

    /// RFC «Send a scope exit … when coverage ends»: a notebook or subfolder moved out of a recursively shared folder
    /// is sent as an `exit`; the peer keeps it, detached to its root (never trashed, and no longer shown inside the
    /// folder), and later edits on either side stay local. Both directions.
    func testMovingOutOfASharedFolderSendsAScopeExit() async throws {
        let a = try SyncLibrary("a", root: root), b = try SyncLibrary("b", root: root)
        try pair(a, b)
        let f = try a.store.createFolder(title: "Compartida")
        let g = try a.store.createFolder(title: "Sub", parentId: f.id)
        let n = try a.store.createNotebook(title: "Sale", folderId: f.id)
        let m = try a.store.createNotebook(title: "Dentro de Sub", folderId: g.id)
        _ = try a.store.createNotebook(title: "Vuelve", folderId: f.id)
        try a.addStroke(n)
        try await share([try a.service.root(folder: f.id)], from: a, to: b)
        let fb = try XCTUnwrap(folder(b, "Compartida"))
        let gb = try XCTUnwrap(folder(b, "Sub"))
        let nb = try XCTUnwrap(b.notebooks(titled: "Sale").first)
        XCTAssertEqual(nb.folderId, fb.id)

        try a.store.moveNotebook(n.id, to: nil)
        _ = await run(a, b)
        let doc = try a.service.adapter.exporter.logical(document: .notebook, n.id)
        XCTAssertEqual(try a.service.engine.heads(doc: doc).first?.kind, .exit)
        XCTAssertEqual(try b.service.engine.heads(doc: doc).first?.kind, .exit)
        XCTAssertNil(try b.store.notebook(nb.id)?.deletedAt, "an exit never trashes")
        XCTAssertNil(try b.store.notebook(nb.id)?.folderId, "no longer shown inside the shared folder")
        XCTAssertEqual(try b.elementCount(nb), 1)

        try a.addStroke(n, x: 60)
        try b.addStroke(nb, x: 90)
        for _ in 0..<2 {
            let r = await run(a, b)
            XCTAssertTrue(r.0.sent.isEmpty && r.1.sent.isEmpty, "edits after the exit stay local")
        }
        XCTAssertEqual(try a.elementCount(n), 2)
        XCTAssertEqual(try b.elementCount(nb), 2)
        XCTAssertNil(try a.store.notebook(n.id)?.folderId)

        // A subfolder that leaves keeps its contents on the peer.
        try a.store.moveFolder(g.id, to: nil)
        _ = await run(a, b)
        XCTAssertNil(try b.store.folder(gb.id)?.deletedAt)
        XCTAssertNil(try b.store.folder(gb.id)?.parentId)
        XCTAssertEqual(try b.notebooks(titled: "Dentro de Sub").first?.folderId, gb.id)
        XCTAssertEqual(try a.store.notebook(m.id)?.folderId, g.id)

        // The other direction: B moves a notebook out of the folder; A keeps it at its root.
        let vb = try XCTUnwrap(b.notebooks(titled: "Vuelve").first)
        try b.store.moveNotebook(vb.id, to: nil)
        _ = await run(b, a)
        let va = try XCTUnwrap(a.notebooks(titled: "Vuelve").first)
        XCTAssertNil(va.deletedAt)
        XCTAssertNil(va.folderId)
        XCTAssertTrue(try b.service.engine.reviews().isEmpty && a.service.engine.reviews().isEmpty)
        XCTAssertEqual(try a.store.integrityCheck(), "ok")
        XCTAssertEqual(try b.store.integrityCheck(), "ok")
    }

    /// F-095: concurrent folder moves that would form a cycle (A moves X under Y, B moves Y under X, offline) are not
    /// refused in every round: each side keeps the placement it has and re-exports it, so both converge on the
    /// placements before the two moves, with every plan committed and no cycle on either side.
    func testConcurrentCycleFormingFolderMovesConverge() async throws {
        let a = try SyncLibrary("a", root: root), b = try SyncLibrary("b", root: root)
        try pair(a, b)
        let p = try a.store.createFolder(title: "Padre")
        let x = try a.store.createFolder(title: "X", parentId: p.id)
        let y = try a.store.createFolder(title: "Y", parentId: p.id)
        try await share([try a.service.root(folder: p.id)], from: a, to: b)
        let xb = try XCTUnwrap(folder(b, "X")), yb = try XCTUnwrap(folder(b, "Y")), pb = try XCTUnwrap(folder(b, "Padre"))

        try a.store.moveFolder(x.id, to: y.id)
        try b.store.moveFolder(yb.id, to: xb.id)
        for _ in 0..<2 { _ = await run(a, b) }
        let last = await run(a, b)
        XCTAssertTrue(last.0.sent.isEmpty && last.1.sent.isEmpty, "converged")
        XCTAssertEqual(try a.store.folder(x.id)?.parentId, p.id)
        XCTAssertEqual(try a.store.folder(y.id)?.parentId, p.id)
        XCTAssertEqual(try b.store.folder(xb.id)?.parentId, pb.id)
        XCTAssertEqual(try b.store.folder(yb.id)?.parentId, pb.id)
        XCTAssertTrue(try a.service.engine.reviews().isEmpty && b.service.engine.reviews().isEmpty)
        XCTAssertEqual(try a.store.integrityCheck(), "ok")
        XCTAssertEqual(try b.store.integrityCheck(), "ok")
    }

    /// RFC «Deletion and restore»: a remote folder delete trashes that folder only. Notebooks the sender also deleted
    /// arrive as their own deletes; one with concurrent local edits is held (not trashed), and one the sender never
    /// had stays live, moved to the folder's parent.
    func testRemoteFolderDeleteSparesConcurrentWork() async throws {
        let a = try SyncLibrary("a", root: root), b = try SyncLibrary("b", root: root)
        try pair(a, b)
        let f = try a.store.createFolder(title: "Compartida")
        let edited = try a.store.createNotebook(title: "Editada", folderId: f.id)
        let plain = try a.store.createNotebook(title: "Intacta", folderId: f.id)
        try await share([try a.service.root(folder: f.id)], from: a, to: b)
        let fb = try XCTUnwrap(folder(b, "Compartida"))
        // B's own notebook in the shared folder, never sent yet, and a concurrent edit.
        let local = try b.store.createNotebook(title: "Solo B", folderId: fb.id)
        let editedB = try XCTUnwrap(b.notebooks(titled: "Editada").first)
        try b.addStroke(editedB)
        // B's edit is captured at the start of the next session, the one that brings A's delete.
        try a.store.trashFolder(f.id)
        XCTAssertNotNil(try a.store.notebook(edited.id)?.deletedAt)
        XCTAssertNotNil(try a.store.notebook(plain.id)?.deletedAt)

        let (ta, tb) = SyncMemoryTransport.pair(initiatorPin: a.pin, responderPin: b.pin)
        async let ra = a.service.round(over: ta, localPin: a.pin)
        async let rb = b.service.round(over: tb, localPin: b.pin)
        let (x, y) = await (ra, rb)
        XCTAssertEqual(x.end, .done)
        XCTAssertEqual(y.end, .done)

        XCTAssertNotNil(try b.store.folder(fb.id)?.deletedAt, "the folder itself is trashed")
        XCTAssertNotNil(try b.store.notebook(try XCTUnwrap(b.store.allNotebooksForTest(titled: "Intacta")).id)?.deletedAt,
                        "a notebook the sender deleted, unchanged here, follows its own delete")
        XCTAssertNil(try b.store.notebook(editedB.id)?.deletedAt, "concurrent work is not trashed")
        XCTAssertEqual(try b.elementCount(editedB), 1)
        XCTAssertNil(try b.store.notebook(local.id)?.deletedAt, "never shared with the sender: kept")
        XCTAssertNil(try b.store.notebook(local.id)?.folderId, "moved out of the trashed folder")
        XCTAssertEqual(try b.store.integrityCheck(), "ok")
    }

    /// A peer's restore of a notebook whose folder is in the local trash (the folder is redacted on that peer, so the
    /// restore names no folder) revives the notebook at the root, never inside the trashed folder: the trash purge of
    /// that folder 30 days later must not hard-delete the live notebook (nor send that delete back).
    func testRestoreFromPeerOutOfATrashedFolderSurvivesThePurge() async throws {
        let skew = ClockSkew()
        let a = try SyncLibrary("a", root: root, clock: skew.clock), b = try SyncLibrary("b", root: root)
        try pair(a, b)
        let f = try a.store.createFolder(title: "Archivo")
        let n = try a.store.createNotebook(title: "Recuperada", folderId: f.id)
        try a.addStroke(n)
        try await share([try a.service.root(notebook: n.id)], from: a, to: b)
        let nb = try XCTUnwrap(b.notebooks(titled: "Recuperada").first)

        try a.store.trashFolder(f.id)
        _ = await run(a, b)
        XCTAssertNotNil(try b.store.notebook(nb.id)?.deletedAt, "the folder's trash reached B as the notebook's delete")
        try b.store.restoreNotebook(nb.id)
        _ = await run(b, a)

        let back = try XCTUnwrap(a.store.notebook(n.id))
        XCTAssertNil(back.deletedAt, "the peer's restore revives the notebook")
        XCTAssertNil(back.folderId, "never live inside a trashed folder: at the root, like a local restore")
        XCTAssertNotNil(try a.store.folder(f.id)?.deletedAt, "the folder stays in the trash")
        XCTAssertTrue(try a.store.syncLiveDocuments().notebooks.contains { $0.id == n.id })

        skew.advance(days: LibretaStore.trashRetentionDays + 1)
        let report = try a.store.runMaintenance()
        XCTAssertEqual(report.purgedFolders, 1)
        XCTAssertNil(try a.store.folder(f.id))
        XCTAssertNil(try XCTUnwrap(a.store.notebook(n.id), "the purge keeps the live notebook").deletedAt)
        XCTAssertEqual(try a.elementCount(back), 1)
        _ = await run(a, b)
        XCTAssertNil(try b.store.notebook(nb.id)?.deletedAt, "no delete is sent back")
        XCTAssertEqual(try a.store.integrityCheck(), "ok")
    }
}

/// A store clock that can jump ahead (trash retention).
final class ClockSkew: @unchecked Sendable {
    private let lock = NSLock()
    private var skew: Int64 = 0

    func advance(days: Int64) {
        lock.lock(); defer { lock.unlock() }
        skew += days * 86_400_000
    }

    var clock: LibretaClock {
        LibretaClock { [self] in
            lock.lock(); defer { lock.unlock() }
            return LibretaClock.system.now() + skew
        }
    }
}

extension LibretaStore {
    /// A notebook by title, trashed ones included.
    func allNotebooksForTest(titled title: String) throws -> Notebook? {
        try db.query("SELECT id FROM notebooks WHERE title = ?", [title]).compactMap { $0.string("id") }.compactMap { try notebook($0) }.first
    }
}
