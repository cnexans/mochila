import Foundation
import LienzoCore
import LienzoSync
import MochilaSyncCore
import XCTest

/// One device for the review tests: a library, its adapter and the engine store on the same connection.
final class ReviewDevice {
    let name: String
    let home: URL
    var store: LienzoStore
    var adapter: LienzoSyncAdapter
    var sync: SQLSyncStore
    var pin: SHA256Hex { SHA256Hex.digest(of: Array("pin:\(name)".utf8)) }

    init(_ name: String, home: URL? = nil) throws {
        self.name = name
        self.home = home ?? FileManager.default.temporaryDirectory.appendingPathComponent("lienzo-review-\(name)-\(UUID().uuidString)")
        store = try LienzoStore(home: self.home)
        store.postsNotifications = false
        adapter = LienzoSyncAdapter(store: store)
        try adapter.enable()
        sync = SQLSyncStore(sql: LienzoSyncSQL(store: store))
        try sync.enable()
    }

    /// A process restart: everything reopened from disk.
    func restart() throws -> ReviewDevice { try ReviewDevice(name, home: home) }

    func cleanUp() { try? FileManager.default.removeItem(at: home) }

    var ledger: SyncReviewLedger { SyncReviewLedger(store: sync, adapter: adapter) }
    var everything: SyncVisibility {
        SyncVisibility(documents: Set((try? adapter.roots().map(\.id)) ?? []))
    }

    /// Exports the board as a new local revision on top of the current head and records it (what capture does).
    @discardableResult
    func commit(_ doc: WireUUID) throws -> SyncExportedRevision {
        let parents = try sync.heads(doc: doc).map(\.rev)
        let r = try adapter.export(doc: doc, rev: .random(), parents: parents, author: try sync.installation(), visibility: everything)
        try record(r)
        return r
    }

    func record(_ r: SyncExportedRevision) throws {
        let m = r.manifest
        try sync.transaction {
            try sync.saveManifest(r.manifestBytes, digest: r.digest)
            try sync.saveRevision(SyncStoredRevision(doc: m.doc, rev: m.rev, parents: m.parents, digest: r.digest, kind: m.kind, author: m.author))
            try sync.setHead(doc: m.doc, rev: m.rev)
        }
    }

    /// Everything an export needs staged on the receiver, manifest included.
    func staged(_ r: SyncExportedRevision, from source: ReviewDevice) throws -> SyncStagedRevision {
        let staging = LienzoMemoryStaging(directory: home.appendingPathComponent(".staging/\(UUID().uuidString)"))
        _ = staging.add(r.manifestBytes)
        for data in r.records.values { _ = staging.add(data) }
        for a in r.manifest.records.flatMap(\.assets) { _ = staging.add(try source.adapter.readObject(a.hash, offset: 0, length: a.bytes)) }
        return SyncStagedRevision(manifest: r.manifest, digest: r.digest, peer: source.pin, staging: staging)
    }

    /// A fast-forward receive (pull).
    func receive(_ r: SyncExportedRevision, from source: ReviewDevice) throws {
        let staged = try staged(r, from: source)
        try sync.transaction {
            XCTAssertEqual(try adapter.apply(staged, expectedHead: nil), .applied)
            try record(r)
        }
    }

    /// The review-mode plan for `r` (after CONFLICT and WANT_BRANCH): opens the review and stores the remote input.
    @discardableResult
    func storeReview(_ r: SyncExportedRevision, from source: ReviewDevice) throws -> SyncStoredReceipt {
        let doc = r.manifest.doc
        let local = try XCTUnwrap(sync.heads(doc: doc).first)
        try ledger.open(doc: doc, localHead: local.rev, remoteHead: r.manifest.rev, peer: source.pin)
        let plan = SyncMessage.Plan(id: SyncDerivedID.uuid("plan:\(r.manifest.rev.string)"), doc: doc, base: nil, head: r.manifest.rev,
                                    epoch: SyncDerivedID.uuid("epoch:1"), manifestHash: r.digest, bytes: r.manifestBytes.count,
                                    requiredTypes: r.manifest.requiredTypes, mode: .review)
        return try ledger.storeRemoteInput(plan: plan, revision: try staged(r, from: source))
    }

    func board(_ doc: WireUUID) throws -> Board? { try adapter.ids.local(.board, doc).flatMap { try store.board($0) } }
    func texts(_ doc: WireUUID) throws -> Set<String> {
        guard let b = try board(doc) else { return [] }
        return Set(try store.items(in: b.id).compactMap { $0.content.text ?? $0.content.title })
    }
}

final class ReviewTests: XCTestCase {
    var devices: [ReviewDevice] = []

    override func tearDown() {
        devices.forEach { $0.cleanUp() }
        devices = []
    }

    func device(_ name: String) throws -> ReviewDevice {
        let d = try ReviewDevice(name)
        devices.append(d)
        return d
    }

    /// A board under «Proyectos» with a column of two cards, a loose card and two connections, shared by A and B; then
    /// both edit offline. B's version is stored for review on A.
    func conflict() throws -> (a: ReviewDevice, b: ReviewDevice, doc: WireUUID, ra: SyncExportedRevision, rb: SyncExportedRevision) {
        let a = try device("a"), b = try device("b")
        var planId = ""
        try a.store.write(actor: Actor.user) { w in
            let parent = try w.createBoard(title: "Proyectos")
            let plan = try w.createBoard(title: "Plan", parentId: parent.board.id)
            planId = plan.board.id
            let column = try w.addItem(to: planId, .column("Hacer"))
            let one = try w.addItem(to: planId, NewItem(kind: .note, content: ItemContent(text: "uno"), columnId: column.id))
            _ = try w.addItem(to: planId, NewItem(kind: .note, content: ItemContent(text: "dos"), columnId: column.id))
            let loose = try w.addItem(to: planId, .note("suelta"))
            _ = try w.connect(from: one.id, to: loose.id)
            _ = try w.connect(from: column.id, to: loose.id)
        }
        let doc = try a.adapter.ids.logicalOrCreate(.board, planId)
        let r0 = try a.commit(doc)
        try b.receive(r0, from: a)

        let aBoard = try XCTUnwrap(a.board(doc)), bBoard = try XCTUnwrap(b.board(doc))
        try a.store.write(actor: Actor.user) { w in _ = try w.addItem(to: aBoard.id, .note("solo A")) }
        try b.store.write(actor: Actor.user) { w in _ = try w.addItem(to: bBoard.id, .note("solo B")) }
        let ra = try a.commit(doc), rb = try b.commit(doc)
        let receipt = try a.storeReview(rb, from: b)
        XCTAssertEqual(receipt.outcome, .stored)
        // STORED never moves the head.
        XCTAssertEqual(try a.sync.heads(doc: doc).first?.rev, ra.manifest.rev)
        XCTAssertTrue(try a.texts(doc).contains("solo A"))
        XCTAssertFalse(try a.texts(doc).contains("solo B"))
        return (a, b, doc, ra, rb)
    }

    func testOfflineReviewSurvivesRestartAndKeepBothGivesValidSeparateBoards() throws {
        var (a, b, doc, ra, rb) = try conflict()
        a = try a.restart()
        devices.append(a)

        let pending = try a.ledger.pending()
        XCTAssertEqual(pending.count, 1)
        let review = try XCTUnwrap(pending.first)
        XCTAssertEqual(review.state, .ready)
        let preview = try a.adapter.reviewPreview(review)
        XCTAssertEqual(preview.title, "Plan")
        // Fix round 2: same counts, so each card names a text only its version has, and the local one its edit time.
        XCTAssertEqual(preview.localSummary, "5 tarjetas, 2 conexiones · «solo A»")
        XCTAssertEqual(preview.remoteSummary, "5 tarjetas, 2 conexiones · «solo B»")
        XCTAssertNotNil(preview.localEditedAt)
        XCTAssertNil(preview.remoteEditedAt, "updatedAt stays off the wire")
        XCTAssertFalse(try a.adapter.reviews.pinnedHashes().isEmpty)

        let boardsBefore = try a.store.boards().count
        let resolution = try a.ledger.resolve(id: review.id, choice: .keepBoth, visibility: a.everything)
        XCTAssertEqual(resolution.revision.parents, [ra.manifest.rev, rb.manifest.rev].sorted())
        let fork = try XCTUnwrap(resolution.fork)
        XCTAssertEqual(fork.parents, [])
        XCTAssertTrue(try a.adapter.reviews.pinnedHashes().isEmpty)

        // Original keeps this device's version; the fork holds the received one, beside it under «Proyectos».
        XCTAssertEqual(try a.texts(doc), ["Hacer", "uno", "dos", "suelta", "solo A"])
        XCTAssertEqual(try a.texts(fork.doc), ["Hacer", "uno", "dos", "suelta", "solo B"])
        let original = try XCTUnwrap(a.board(doc)), forked = try XCTUnwrap(a.board(fork.doc))
        XCTAssertNotEqual(original.id, forked.id)
        XCTAssertEqual(forked.parentId, original.parentId)
        let parentCards = try a.store.items(in: try XCTUnwrap(original.parentId)).filter { $0.kind == .board }
        XCTAssertEqual(Set(parentCards.compactMap(\.content.linkedBoardId)), [original.id, forked.id])
        XCTAssertEqual(try a.store.boards().count, boardsBefore + 1)

        // Separate, structurally valid boards: no shared card or connection IDs; the column keeps its two cards.
        let oItems = try a.store.items(in: original.id), fItems = try a.store.items(in: forked.id)
        XCTAssertTrue(Set(oItems.map(\.id)).isDisjoint(with: fItems.map(\.id)))
        let fColumn = try XCTUnwrap(fItems.first { $0.kind == .column })
        XCTAssertEqual(fItems.filter { $0.parentItemId == fColumn.id }.count, 2)
        let fConnections = try a.store.connections(in: forked.id)
        XCTAssertEqual(fConnections.count, 2)
        XCTAssertTrue(fConnections.allSatisfy { c in fItems.contains { $0.id == c.fromId } && fItems.contains { $0.id == c.toId } })
        XCTAssertTrue(Set(fConnections.map(\.id)).isDisjoint(with: try a.store.connections(in: original.id).map(\.id)))
        var oLogical = Set<WireUUID>(), fLogical = Set<WireUUID>()
        for i in oItems { oLogical.insert(try a.adapter.ids.logicalOrCreate(.item, i.id)) }
        for i in fItems { fLogical.insert(try a.adapter.ids.logicalOrCreate(.item, i.id)) }
        XCTAssertTrue(oLogical.isDisjoint(with: fLogical))

        // Both exports apply on a third device as two boards.
        let c = try device("c")
        let forkExport = try a.adapter.export(doc: fork.doc, rev: fork.rev, parents: [], author: try a.sync.installation(),
                                              visibility: a.everything)
        XCTAssertEqual(forkExport.digest, fork.digest)
        let docExport = try a.adapter.export(doc: doc, rev: resolution.revision.rev, parents: resolution.revision.parents,
                                             author: try a.sync.installation(), visibility: a.everything)
        XCTAssertEqual(docExport.digest, resolution.revision.digest)
        try c.receive(docExport, from: a)
        try c.receive(forkExport, from: a)
        XCTAssertEqual(try c.texts(doc), try a.texts(doc))
        XCTAssertEqual(try c.texts(fork.doc), try a.texts(fork.doc))

        // Retry: same resolution, no extra copy.
        XCTAssertEqual(try a.ledger.resolve(id: review.id, choice: .keepBoth, visibility: a.everything), resolution)
        XCTAssertEqual(try a.store.boards().count, boardsBefore + 1)
        _ = b
    }

    func testKeepRemoteAndKeepLocal() throws {
        let (a, b, doc, ra, rb) = try conflict()
        let review = try XCTUnwrap(a.ledger.pending().first)
        let resolution = try a.ledger.resolve(id: review.id, choice: .keepRemote, visibility: a.everything)
        XCTAssertNil(resolution.fork)
        XCTAssertEqual(try a.texts(doc), try b.texts(doc))
        XCTAssertEqual(resolution.revision.parents, [ra.manifest.rev, rb.manifest.rev].sorted())

        let (a2, _, doc2, _, _) = try conflict()
        let before = try a2.texts(doc2)
        let review2 = try XCTUnwrap(a2.ledger.pending().first)
        _ = try a2.ledger.resolve(id: review2.id, choice: .keepLocal, visibility: a2.everything)
        XCTAssertEqual(try a2.texts(doc2), before)
    }

    func testKeepBothRefusedForARemoteDeletion() throws {
        let a = try device("a"), b = try device("b")
        var id = ""
        try a.store.write(actor: Actor.user) { w in id = try w.createBoard(title: "Solo").board.id; _ = try w.addItem(to: id, .note("x")) }
        let doc = try a.adapter.ids.logicalOrCreate(.board, id)
        let r0 = try a.commit(doc)
        try b.receive(r0, from: a)
        try a.store.write(actor: Actor.user) { w in _ = try w.addItem(to: id, .note("y")) }
        try a.commit(doc)
        let bLocal = try XCTUnwrap(b.adapter.ids.local(.board, doc))
        try b.store.write(actor: Actor.user) { w in _ = try w.deleteBoard(bLocal) }
        let rb = try b.commit(doc)
        XCTAssertEqual(rb.manifest.kind, .delete)
        try a.storeReview(rb, from: b)
        let review = try XCTUnwrap(a.ledger.pending().first)
        XCTAssertEqual(try a.adapter.reviewPreview(review).remoteSummary, "Eliminado en el otro dispositivo")
        XCTAssertThrowsError(try a.ledger.resolve(id: review.id, choice: .keepBoth, visibility: a.everything))
        XCTAssertEqual(try a.ledger.pending().first?.state, .ready)
        _ = try a.ledger.resolve(id: review.id, choice: .keepRemote, visibility: a.everything)
        XCTAssertNil(try a.board(doc))
    }

    /// PRD «Existing libraries»: same-title boards are listed before linking, stay separate by default, and a confirmed
    /// link opens a review instead of merging. Unrelated boards are untouched.
    func testExistingLibrariesPreviewDuplicatesAndNeverMergeSilently() throws {
        let a = try device("a"), b = try device("b")
        var aIdeas = "", bIdeas = ""
        try a.store.write(actor: Actor.user) { w in
            aIdeas = try w.createBoard(title: "Ideas").board.id
            _ = try w.addItem(to: aIdeas, .note("idea A"))
            _ = try w.createBoard(title: "Compras")
        }
        try b.store.write(actor: Actor.user) { w in
            bIdeas = try w.createBoard(title: " ideas ").board.id
            _ = try w.addItem(to: bIdeas, .note("idea B"))
            _ = try w.createBoard(title: "Viajes")
        }
        let remoteRoots = try b.adapter.roots().map { SyncMessage.RootEntry(id: $0.id, kind: $0.kind, title: $0.title) }
        let candidates = SyncDuplicates.suspected(local: try a.adapter.roots(), remote: remoteRoots)
        let aDoc = try a.adapter.ids.logicalOrCreate(.board, aIdeas), bDoc = try b.adapter.ids.logicalOrCreate(.board, bIdeas)
        XCTAssertEqual(candidates.map { [$0.local, $0.remote] }, [[aDoc, bDoc]])

        // Default: independent lineages. B's boards arrive as new boards; nothing of A changes.
        for root in try b.adapter.roots() where root.kind != .library {
            try a.receive(try b.commit(root.id), from: b)
        }
        XCTAssertEqual(Set(try a.store.boards().map(\.title)), ["Ideas", "Compras", "ideas", "Viajes"])
        XCTAssertEqual(try a.texts(aDoc), ["idea A"])
        XCTAssertEqual(try a.texts(bDoc), ["idea B"])

        // Confirmed link on a fresh pair: A's board takes B's ID under a parentless revision → unknown base → review.
        let c = try device("c"), d = try device("d")
        var cIdeas = "", dIdeas = ""
        try c.store.write(actor: Actor.user) { w in cIdeas = try w.createBoard(title: "Ideas").board.id; _ = try w.addItem(to: cIdeas, .note("idea C")) }
        try d.store.write(actor: Actor.user) { w in dIdeas = try w.createBoard(title: "Ideas").board.id; _ = try w.addItem(to: dIdeas, .note("idea D")) }
        let cDoc = try c.adapter.ids.logicalOrCreate(.board, cIdeas), dDoc = try d.adapter.ids.logicalOrCreate(.board, dIdeas)
        try c.commit(cDoc)
        let rd = try d.commit(dDoc)
        let candidate = try XCTUnwrap(SyncDuplicates.suspected(
            local: try c.adapter.roots(),
            remote: try d.adapter.roots().map { SyncMessage.RootEntry(id: $0.id, kind: $0.kind, title: $0.title) }).first)
        let linked = try SyncDuplicates.link(candidate, store: c.sync, adapter: c.adapter)
        XCTAssertEqual(try c.adapter.ids.local(.board, dDoc), cIdeas)
        XCTAssertNil(try c.adapter.ids.local(.board, cDoc))
        let relation = SyncRevisionGraph.classify(local: linked.ref, remote: SyncRevisionRef(rev: rd.manifest.rev, digest: rd.digest),
                                                  records: [linked.record, SyncRevisionRecord(rev: rd.manifest.rev, parents: [], digest: rd.digest)])
        XCTAssertEqual(SyncReconciler.decide(relation: relation, localKind: .update, remoteKind: .update, marker: nil), .review(.unknownBase))
        try c.storeReview(rd, from: d)
        XCTAssertEqual(try c.texts(dDoc), ["idea C"])
        XCTAssertEqual(try c.ledger.pending().map(\.doc), [dDoc])
    }
}
