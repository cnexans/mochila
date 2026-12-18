import XCTest
@_spi(Lecturas) @_spi(Sync) @testable import LibretaCore
import LibretaSync
import MochilaSyncCore

/// Review round 2 blockers: a notebook moved out of a recursively shared folder sends a scope exit (the peer detaches
/// its copy instead of keeping it in the shared folder), and three devices whose scopes differ never lock a pair into
/// UNAUTHORIZED.
final class LibretaSyncScopeExitTests: XCTestCase {
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("libreta-exit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func run(_ a: SyncLibrary, _ b: SyncLibrary) async -> (SyncSessionSummary, SyncSessionSummary) {
        let (ta, tb) = SyncMemoryTransport.pair(initiatorPin: a.pin, responderPin: b.pin)
        async let ra = a.service.round(over: ta, localPin: a.pin)
        async let rb = b.service.round(over: tb, localPin: b.pin)
        return await (ra, rb)
    }

    func testANotebookMovedOutOfASharedFolderIsDetachedOnThePeer() async throws {
        let a = try SyncLibrary("a", root: root), b = try SyncLibrary("b", root: root)
        try a.service.trust(b.peer)
        try b.service.trust(a.peer)
        let f = try a.store.createFolder(title: "Facultad")
        let n = try a.store.createNotebook(title: "Álgebra", folderId: f.id)
        try a.addStroke(n)
        try a.service.propose(peer: b.pin, roots: [try a.service.root(folder: f.id)])
        try b.service.approve(peer: a.pin)
        _ = await run(a, b)
        let nb = try XCTUnwrap(b.notebooks(titled: "Álgebra").first)
        XCTAssertNotNil(try b.store.notebook(nb.id)?.folderId)

        _ = try a.store.moveNotebook(n.id, to: nil)
        let r1 = await run(a, b)
        XCTAssertEqual(r1.0.end, .done)
        XCTAssertEqual(r1.1.end, .done)
        XCTAssertEqual(Array(r1.0.sent.values), [.committed], "A sends a scope exit")
        let detached = try XCTUnwrap(try b.store.notebook(nb.id))
        XCTAssertNil(detached.folderId, "B detaches its copy to the root")
        XCTAssertNil(detached.deletedAt, "a scope exit never deletes")
        XCTAssertEqual(try b.elementCount(nb), 1)

        // Later edits stay local on both sides, and rounds stay clean (no echo, no review).
        try b.addStroke(nb, x: 90)
        try a.addStroke(n, x: 120)
        for (x, y) in [(b, a), (a, b)] {
            let r = await run(x, y)
            XCTAssertEqual(r.0.end, .done)
            XCTAssertEqual(r.1.end, .done)
            XCTAssertTrue(r.0.sent.isEmpty && r.1.sent.isEmpty, "\(r.0.sent) \(r.1.sent)")
        }
        XCTAssertEqual(try a.elementCount(n), 2)
        XCTAssertEqual(try b.elementCount(nb), 2)
        XCTAssertTrue(try b.service.engine.reviews().isEmpty)
    }

    /// Review fix 3 (RFC «Preserve detached local content and require review of divergent edits on relink»): B edits
    /// its detached copy; A moves the notebook back into the shared folder and edits it. B's edits are never overwritten
    /// by a fast-forward (they were recorded as a local revision, not as another exit): B keeps its copy apart until it
    /// puts it back in the selection too, and then the two versions are a review.
    func testRelinkingADetachedNotebookKeepsThePeersDetachedEdits() async throws {
        let a = try SyncLibrary("a", root: root), b = try SyncLibrary("b", root: root)
        try a.service.trust(b.peer)
        try b.service.trust(a.peer)
        let f = try a.store.createFolder(title: "Facultad")
        let n = try a.store.createNotebook(title: "Álgebra", folderId: f.id)
        try a.addStroke(n)
        try a.service.propose(peer: b.pin, roots: [try a.service.root(folder: f.id)])
        try b.service.approve(peer: a.pin)
        _ = await run(a, b)
        let nb = try XCTUnwrap(b.notebooks(titled: "Álgebra").first)
        _ = try a.store.moveNotebook(n.id, to: nil)
        _ = await run(a, b)
        XCTAssertNil(try b.store.notebook(nb.id)?.folderId, "detached on B")

        try b.addStroke(nb, x: 90)
        for (x, y) in [(b, a), (a, b)] {
            let r = await run(x, y)
            XCTAssertTrue(r.0.sent.isEmpty && r.1.sent.isEmpty, "detached edits stay local")
        }
        _ = try a.store.moveNotebook(n.id, to: f.id)
        try a.addStroke(n, x: 150)
        func xs(_ l: SyncLibrary, _ notebook: Notebook) throws -> [Int] {
            try l.store.pages(notebookId: notebook.id).flatMap { try l.store.elements(pageId: $0.id) }
                .map { Int($0.bounds.minX.rounded()) }.sorted()
        }
        for (x, y) in [(a, b), (b, a), (a, b)] {
            let r = await run(x, y)
            XCTAssertEqual(r.0.end, .done)
            XCTAssertEqual(r.1.end, .done)
        }
        let kept = try xs(b, nb)
        XCTAssertTrue(kept.contains { abs($0 - 90) < 5 }, "B's detached edit is never overwritten: \(kept)")
        XCTAssertFalse(kept.contains { abs($0 - 150) < 5 }, "nor merged silently: \(kept)")

        // B puts its copy back in the shared folder: the divergent versions become a review, nothing is lost.
        let fb = try XCTUnwrap(b.store.allFolders().first { $0.title == "Facultad" })
        _ = try b.store.moveNotebook(nb.id, to: fb.id)
        for (x, y) in [(b, a), (a, b), (b, a)] { _ = await run(x, y) }
        let reviews = try a.service.engine.reviews().count + b.service.engine.reviews().count
        XCTAssertGreaterThan(reviews, 0, "the relink of divergent edits is a review")
        let still = try xs(b, nb)
        XCTAssertTrue(still.contains { abs($0 - 90) < 5 }, "\(still)")
    }

    /// A↔C and C↔B share the whole library; A↔B share folder F only. N is created at A's root and reaches B through
    /// C; B moves N into F. Every later A↔B round ends cleanly in both directions (A refuses that one plan).
    func testThreeDevicesWithDifferentScopesNeverLockThePair() async throws {
        let a = try SyncLibrary("a", root: root), b = try SyncLibrary("b", root: root), c = try SyncLibrary("c", root: root)
        for (x, y) in [(a, b), (a, c), (b, c)] { try x.service.trust(y.peer); try y.service.trust(x.peer) }
        let f = try a.store.createFolder(title: "Facultad")
        let inside = try a.store.createNotebook(title: "Dentro", folderId: f.id)
        let n = try a.store.createNotebook(title: "Suelta")
        try a.addStroke(n)
        func share(_ roots: [SyncMessage.SubscribeRoot], from x: SyncLibrary, to y: SyncLibrary) async throws {
            try x.service.propose(peer: y.pin, roots: roots)
            try y.service.approve(peer: x.pin)
            let r = await run(x, y)
            XCTAssertEqual(r.0.end, .done)
        }
        try await share([try a.service.libraryRoot()], from: a, to: c)
        try await share([try c.service.libraryRoot()], from: c, to: b)
        try await share([try a.service.root(folder: f.id)], from: a, to: b)
        let nb = try XCTUnwrap(b.notebooks(titled: "Suelta").first)
        let fb = try XCTUnwrap(b.store.allFolders().first { $0.title == "Facultad" })
        _ = try b.store.moveNotebook(nb.id, to: fb.id)
        try a.addStroke(inside, x: 60)
        for (x, y) in [(a, b), (b, a)] {
            let r = await run(x, y)
            XCTAssertEqual(r.0.end, .done, "never UNAUTHORIZED")
            XCTAssertEqual(r.1.end, .done)
        }
        let insideB = try XCTUnwrap(b.notebooks(titled: "Dentro").first)
        XCTAssertEqual(try b.elementCount(insideB), 1, "the rest of the shared folder still syncs")
    }
}
