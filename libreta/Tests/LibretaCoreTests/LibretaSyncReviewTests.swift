import XCTest
@_spi(Lecturas) @_spi(Sync) @testable import LibretaCore
@testable import LibretaSync
import MochilaSyncCore

/// The `SyncAdapter` surface the review and trash ledgers need, delegating to LibretaSync (the app adapter does the same).
final class LibretaReviewAdapter: SyncAdapter {
    let exporter: LibretaSyncExporter
    let applier: LibretaSyncApplier
    let reviews: LibretaSyncReviews

    init(store: LibretaStore, ids: LibretaSyncIDMap) {
        exporter = LibretaSyncExporter(store: store, ids: ids)
        applier = LibretaSyncApplier(exporter: exporter)
        reviews = LibretaSyncReviews(applier: applier)
    }

    var app: String { LibretaSyncExporter.app }
    var adapterVersion: Int { 1 }
    var supportedTypes: [String] { [] }
    func roots() throws -> [SyncRoot] { try exporter.roots() }
    func documents(in roots: [SyncMessage.SubscribeRoot]) throws -> [WireUUID] { try exporter.documents(in: roots) }
    func title(doc: WireUUID) throws -> String? { nil }
    func generation() throws -> Int64 { 0 }
    func changes(since generation: Int64) throws -> SyncChangeFeed { try exporter.changes(since: generation) }
    func export(doc: WireUUID, rev: WireUUID, parents: [WireUUID], author: WireUUID, visibility: SyncVisibility) throws -> SyncExportedRevision {
        try exporter.export(doc: doc, rev: rev, parents: parents, author: author, visibility: nil)
    }
    func readObject(_ hash: SHA256Hex, offset: Int, length: Int) throws -> Data { try exporter.store.assetData(hash.string) }
    func holds(_ hash: SHA256Hex) throws -> Bool { false }
    func estimateApply(_ manifest: SyncManifest) throws -> SyncApplyCost { SyncApplyCost(scratchBytes: 0, finalCopyBytes: 0, journalBytes: 0) }
    func validate(_ revision: SyncStagedRevision) throws { try applier.validate(revision) }
    func apply(_ revision: SyncStagedRevision, expectedHead: WireUUID?) throws -> SyncApplyOutcome { try applier.apply(revision) }
    func storeReviewInput(_ revision: SyncStagedRevision, review: SyncReviewRecord) throws { try reviews.storeInput(revision, review: review) }
    func reviewPreview(_ review: SyncReviewRecord) throws -> SyncReviewPreview { try reviews.preview(review) }
    func resolve(_ review: SyncReviewRecord, choice: SyncReviewChoice, fork: WireUUID?) throws {
        try reviews.resolve(review, choice: choice, fork: fork)
    }
    func restore(doc: WireUUID) throws { try reviews.restore(doc: doc) }
    func purge(doc: WireUUID) throws { try reviews.purge(doc: doc) }
    func relink(doc: WireUUID, to remote: WireUUID) throws { try reviews.relink(doc: doc, to: remote) }
}

/// One device: a library, the engine store on its connection and the adapter.
final class LibretaReviewDevice {
    let name: String
    let home: URL
    let store: LibretaStore
    let sync: SQLSyncStore
    let adapter: LibretaReviewAdapter
    var pin: SHA256Hex { SHA256Hex.digest(of: Array("pin:\(name)".utf8)) }
    var ledger: SyncReviewLedger { SyncReviewLedger(store: sync, adapter: adapter) }
    var trash: SyncTrashLedger { SyncTrashLedger(store: sync, adapter: adapter) }
    let all = SyncVisibility(documents: [])

    init(_ name: String, home: URL, store: LibretaStore? = nil) throws {
        self.name = name
        self.home = home
        self.store = try store ?? LibretaStore(home: home)
        try self.store.enableSyncTracking()
        sync = SQLSyncStore(sql: LibretaSyncSQL(store: self.store))
        try sync.enable()
        adapter = LibretaReviewAdapter(store: self.store, ids: SyncStoreIDMap(store: sync))
        try adapter.reviews.enable()
    }

    func restart() throws -> LibretaReviewDevice { try LibretaReviewDevice(name, home: home) }

    func doc(notebook local: String) throws -> WireUUID { try adapter.exporter.logical(document: .notebook, local) }

    @discardableResult
    func commit(_ doc: WireUUID) throws -> SyncExportedRevision {
        let parents = try sync.heads(doc: doc).map(\.rev)
        let r = try adapter.export(doc: doc, rev: .random(), parents: parents, author: try sync.installation(), visibility: all)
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

    func staged(_ r: SyncExportedRevision, from source: LibretaReviewDevice) throws -> SyncStagedRevision {
        let staging = try TestStaging(dir: store.syncStagingURL.appendingPathComponent(UUID().uuidString))
        staging.objects[r.digest] = r.manifestBytes
        for (h, d) in r.records { staging.objects[h] = d }
        for a in r.manifest.records.flatMap(\.assets) { staging.objects[a.hash] = try source.store.assetData(a.hash.string) }
        return SyncStagedRevision(manifest: r.manifest, digest: r.digest, peer: source.pin, staging: staging)
    }

    func receive(_ r: SyncExportedRevision, from source: LibretaReviewDevice) throws {
        let s = try staged(r, from: source)
        try sync.transaction {
            XCTAssertEqual(try adapter.apply(s, expectedHead: nil), .applied)
            try record(r)
        }
    }

    @discardableResult
    func storeReview(_ r: SyncExportedRevision, from source: LibretaReviewDevice) throws -> SyncStoredReceipt {
        let doc = r.manifest.doc
        let local = try XCTUnwrap(sync.heads(doc: doc).first)
        try ledger.open(doc: doc, localHead: local.rev, remoteHead: r.manifest.rev, peer: source.pin)
        let plan = SyncMessage.Plan(id: SyncDerivedID.uuid("plan:\(r.manifest.rev.string)"), doc: doc, base: nil, head: r.manifest.rev,
                                    epoch: SyncDerivedID.uuid("epoch:1"), manifestHash: r.digest, bytes: r.manifestBytes.count,
                                    requiredTypes: r.manifest.requiredTypes, mode: .review)
        return try ledger.storeRemoteInput(plan: plan, revision: try staged(r, from: source))
    }

    func notebook(_ doc: WireUUID) throws -> Notebook? {
        guard let (kind, local) = try adapter.exporter.native(doc: doc), kind == .notebook else { return nil }
        return try store.notebook(local)
    }

    func pageCount(_ doc: WireUUID) throws -> Int {
        guard let n = try notebook(doc), n.deletedAt == nil else { return -1 }
        return try store.pages(notebookId: n.id).count
    }
}

/// M25 (Libreta app side), M26 and M27: durable review, keep both, trash and existing libraries.
final class LibretaSyncReviewTests: XCTestCase {
    var homes: [URL] = []

    override func tearDown() {
        homes.forEach { try? FileManager.default.removeItem(at: $0) }
        homes = []
    }

    func home(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("libreta-review-\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        homes.append(url)
        return url
    }

    /// The fixture notebook (PDF and image backgrounds, strokes, text, image) shared by A and B; then A adds one page and B
    /// two, offline. B's version is stored for review on A.
    func conflict() throws -> (a: LibretaReviewDevice, b: LibretaReviewDevice, doc: WireUUID, ra: SyncExportedRevision, rb: SyncExportedRevision) {
        let homeA = try home("a")
        let fx = try LibretaSyncFixture(home: homeA)
        let a = try LibretaReviewDevice("a", home: homeA, store: fx.store)
        let b = try LibretaReviewDevice("b", home: try home("b"))
        let nb = try fx.run.ref(.string("@nb"))
        let doc = try a.doc(notebook: nb)
        try b.receive(try a.commit(doc), from: a)
        _ = try a.store.addPage(notebookId: nb)
        let bLocal = try XCTUnwrap(b.notebook(doc)).id
        _ = try b.store.addPage(notebookId: bLocal)
        _ = try b.store.addPage(notebookId: bLocal)
        let ra = try a.commit(doc), rb = try b.commit(doc)
        XCTAssertEqual(try a.storeReview(rb, from: b).outcome, .stored)
        XCTAssertEqual(try a.sync.heads(doc: doc).first?.rev, ra.manifest.rev)
        return (a, b, doc, ra, rb)
    }

    func testOfflineReviewAcrossRestartAndKeepBoth() throws {
        var (a, b, doc, ra, rb) = try conflict()
        let localPages = try a.pageCount(doc), remotePages = try b.pageCount(doc)
        XCTAssertEqual(remotePages, localPages + 1)
        a = try a.restart()

        let review = try XCTUnwrap(a.ledger.pending().first)
        XCTAssertEqual(review.state, .ready)
        let preview = try a.adapter.reviewPreview(review)
        XCTAssertEqual(preview.title, "Apuntes")
        // Review fix 3: counts plus an excerpt of the latest edited text, so equal page counts can be told apart.
        XCTAssertEqual(preview.localSummary, "\(localPages) páginas, 6 elementos · «Teorema 1: ida y vuelta»")
        XCTAssertEqual(preview.remoteSummary, "\(remotePages) páginas, 6 elementos · «Teorema 1: ida y vuelta»")
        XCTAssertEqual(LibretaSyncReviews.excerpt("# Título\n\n**negrita**   y `código`"), "Título negrita y código")
        XCTAssertEqual(LibretaSyncReviews.excerpt(String(repeating: "á", count: 41)), String(repeating: "á", count: 39) + "…")
        XCTAssertNil(LibretaSyncReviews.excerpt(" ** \n "))
        // Fix round 2: each card shows when its version was edited (the latest notebook or page updatedAt).
        func edited(_ d: LibretaReviewDevice) throws -> Date {
            let n = try XCTUnwrap(d.notebook(doc))
            let ms = try ([n.updatedAt] + d.store.pages(notebookId: n.id).map(\.updatedAt)).max()!
            return Date(timeIntervalSince1970: Double(ms) / 1000)
        }
        XCTAssertEqual(preview.localEditedAt, try edited(a))
        XCTAssertEqual(preview.remoteEditedAt, try edited(b))
        XCTAssertFalse(try a.store.syncPinnedAssetIds().isEmpty)

        let resolution = try a.ledger.resolve(id: review.id, choice: .keepBoth, visibility: a.all)
        XCTAssertEqual(resolution.revision.parents, [ra.manifest.rev, rb.manifest.rev].sorted())
        let fork = try XCTUnwrap(resolution.fork)
        XCTAssertTrue(try a.store.syncPinnedAssetIds().isEmpty)
        XCTAssertEqual(try a.pageCount(doc), localPages)
        XCTAssertEqual(try a.pageCount(fork.doc), remotePages)
        let original = try XCTUnwrap(a.notebook(doc)), forked = try XCTUnwrap(a.notebook(fork.doc))
        XCTAssertNotEqual(original.id, forked.id)
        XCTAssertEqual(forked.title, original.title)
        XCTAssertEqual(forked.folderId, original.folderId)
        let oPages = Set(try a.store.pages(notebookId: original.id).map(\.id)), fPages = try a.store.pages(notebookId: forked.id)
        XCTAssertTrue(oPages.isDisjoint(with: fPages.map(\.id)))
        // PDF backgrounds and elements came along.
        XCTAssertTrue(fPages.contains { if case .pdf = $0.background { return true } else { return false } })
        XCTAssertFalse(try fPages.flatMap { try a.store.elements(pageId: $0.id) }.isEmpty)

        // The fork exports and applies on a third device.
        let c = try LibretaReviewDevice("c", home: try home("c"))
        let forkExport = try a.adapter.export(doc: fork.doc, rev: fork.rev, parents: [], author: try a.sync.installation(), visibility: a.all)
        XCTAssertEqual(forkExport.digest, fork.digest)
        try c.receive(forkExport, from: a)
        XCTAssertEqual(try c.pageCount(fork.doc), remotePages)

        // Retry: same resolution, no extra copy.
        let notebooks = try a.store.syncLiveDocuments().1.count
        XCTAssertEqual(try a.ledger.resolve(id: review.id, choice: .keepBoth, visibility: a.all), resolution)
        XCTAssertEqual(try a.store.syncLiveDocuments().1.count, notebooks)
    }

    /// WIRE «Review storage» 2: «Conservar ambas» creates the copy in the same folder as the original here, not where
    /// the received record placed it (redacted, or another folder).
    func testKeepBothPlacesTheCopyBesideTheOriginal() throws {
        let (a, _, doc, _, _) = try conflict()
        let original = try XCTUnwrap(a.notebook(doc))
        let other = try a.store.createFolder(title: "Otra")
        _ = try a.store.moveNotebook(original.id, to: other.id)
        let review = try XCTUnwrap(a.ledger.pending().first)
        let fork = try XCTUnwrap(try a.ledger.resolve(id: review.id, choice: .keepBoth, visibility: a.all).fork)
        XCTAssertEqual(try a.notebook(fork.doc)?.folderId, other.id)
    }

    /// The engine fetches only objects the adapter does not hold, so a divergent revision usually arrives without the
    /// records both versions share. The real adapter stores the review input from staging plus what it holds (fix round 2).
    func testReviewInputWithoutRecordsThisDeviceHoldsIsStoredAndResolves() throws {
        let homeA = try home("a")
        let fx = try LibretaSyncFixture(home: homeA)
        let a = try LibretaReviewDevice("a", home: homeA, store: fx.store)
        let storeB = try LibretaStore(home: try home("b"))
        let syncB = SQLSyncStore(sql: LibretaSyncSQL(store: storeB))
        try syncB.enable()
        let b = LibretaSyncAdapter(store: storeB, sql: LibretaSyncSQL(store: storeB), ids: SyncStoreIDMap(store: syncB))
        try b.enable()
        func record(_ r: SyncExportedRevision) throws {
            let m = r.manifest
            try syncB.saveManifest(r.manifestBytes, digest: r.digest)
            try syncB.saveRevision(SyncStoredRevision(doc: m.doc, rev: m.rev, parents: m.parents, digest: r.digest, kind: m.kind, author: m.author))
            try syncB.setHead(doc: m.doc, rev: m.rev)
        }
        let nb = try fx.run.ref(.string("@nb"))
        let doc = try a.doc(notebook: nb)
        let r1 = try a.commit(doc)
        let full = try a.staged(r1, from: a)
        try syncB.transaction {
            XCTAssertEqual(try b.apply(full, expectedHead: nil), .applied)
            try record(r1)
        }
        // Both edit offline; B captures its own revision.
        _ = try a.store.addPage(notebookId: nb)
        let ra = try a.commit(doc)
        let bLocal = try XCTUnwrap(b.exporter.native(doc: doc)).1
        _ = try storeB.addPage(notebookId: bLocal)
        _ = try storeB.addPage(notebookId: bLocal)
        let rb = try b.export(doc: doc, rev: .random(), parents: [r1.manifest.rev], author: try syncB.installation(),
                              visibility: SyncVisibility(documents: []))
        try syncB.transaction { try record(rb) }

        // A's revision staged as the engine would: only what B does not hold.
        let staged = try a.staged(ra, from: a)
        let stagingA = try XCTUnwrap(staged.staging as? TestStaging)
        var skipped = 0
        for d in ra.manifest.records where try b.holds(d.hash) {
            stagingA.objects[d.hash] = nil
            skipped += 1
        }
        XCTAssertGreaterThan(skipped, 0, "the shared records are not fetched again")
        let ledger = SyncReviewLedger(store: syncB, adapter: b)
        let plan = SyncMessage.Plan(id: SyncDerivedID.uuid("plan:\(ra.manifest.rev.string)"), doc: doc, base: nil, head: ra.manifest.rev,
                                    epoch: SyncDerivedID.uuid("epoch:1"), manifestHash: ra.digest, bytes: ra.manifestBytes.count,
                                    requiredTypes: ra.manifest.requiredTypes, mode: .review)
        XCTAssertEqual(try ledger.storeRemoteInput(plan: plan, revision: staged).outcome, .stored)
        XCTAssertEqual(try storeB.pages(notebookId: bLocal).count, try fx.store.pages(notebookId: nb).count + 1, "nothing applied yet")

        let review = try XCTUnwrap(ledger.pending().first)
        _ = try ledger.resolve(id: review.id, choice: .keepRemote, visibility: SyncVisibility(documents: []))
        XCTAssertEqual(try storeB.pages(notebookId: bLocal).count, try fx.store.pages(notebookId: nb).count)
        XCTAssertEqual(try storeB.integrityCheck(), "ok")
    }

    func testKeepRemoteAndKeepLocal() throws {
        let (a, b, doc, _, _) = try conflict()
        let review = try XCTUnwrap(a.ledger.pending().first)
        XCTAssertNil(try a.ledger.resolve(id: review.id, choice: .keepRemote, visibility: a.all).fork)
        XCTAssertEqual(try a.pageCount(doc), try b.pageCount(doc))

        let (a2, _, doc2, _, _) = try conflict()
        let before = try a2.pageCount(doc2)
        _ = try a2.ledger.resolve(id: try XCTUnwrap(a2.ledger.pending().first).id, choice: .keepLocal, visibility: a2.all)
        XCTAssertEqual(try a2.pageCount(doc2), before)
    }

    func testRemoteDeletionReviewAndTrashRestorePurge() throws {
        let a = try LibretaReviewDevice("a", home: try home("a")), b = try LibretaReviewDevice("b", home: try home("b"))
        let nb = try a.store.createNotebook(title: "Diario")
        let doc = try a.doc(notebook: nb.id)
        try b.receive(try a.commit(doc), from: a)
        _ = try a.store.addPage(notebookId: nb.id)
        try a.commit(doc)
        try b.store.trashNotebook(try XCTUnwrap(b.notebook(doc)).id)
        let rb = try b.commit(doc)
        XCTAssertEqual(rb.manifest.kind, .delete)
        try a.storeReview(rb, from: b)
        let review = try XCTUnwrap(a.ledger.pending().first)
        XCTAssertEqual(try a.adapter.reviewPreview(review).remoteSummary, "Eliminado en el otro dispositivo")
        XCTAssertThrowsError(try a.ledger.resolve(id: review.id, choice: .keepBoth, visibility: a.all))
        _ = try a.ledger.resolve(id: review.id, choice: .keepRemote, visibility: a.all)
        XCTAssertEqual(try a.pageCount(doc), -1)
        XCTAssertNotNil(try a.notebook(doc)?.deletedAt)

        // Papelera: restore brings it back; purge after the retention deletes it for good; purge of a live one is a no-op.
        try a.adapter.restore(doc: doc)
        XCTAssertNil(try a.notebook(doc)?.deletedAt)
        try a.adapter.purge(doc: doc)
        XCTAssertNotNil(try a.notebook(doc))
        try a.store.trashNotebook(nb.id)
        try a.adapter.purge(doc: doc)
        XCTAssertNil(try a.notebook(doc))
        XCTAssertThrowsError(try a.adapter.restore(doc: doc))

        // Folder trash restores its subtree.
        let folder = try a.store.createFolder(title: "Archivo")
        let inside = try a.store.createNotebook(title: "Dentro", folderId: folder.id)
        let fdoc = try a.adapter.exporter.logical(document: .folder, folder.id)
        try a.store.trashFolder(folder.id)
        try a.adapter.restore(doc: fdoc)
        XCTAssertNil(try a.store.folder(folder.id)?.deletedAt)
        XCTAssertNil(try a.store.notebook(inside.id)?.deletedAt)
    }

    /// PRD «Existing libraries»: the preview lists same-title notebooks and folders, nothing merges without confirmation,
    /// unrelated items stay, and a confirmed link opens a review.
    func testExistingLibrariesPreviewDuplicatesAndNeverMergeSilently() throws {
        let a = try LibretaReviewDevice("a", home: try home("a")), b = try LibretaReviewDevice("b", home: try home("b"))
        let aFolder = try a.store.createFolder(title: "Facultad")
        let aCalc = try a.store.createNotebook(title: "Cálculo", folderId: aFolder.id)
        _ = try a.store.createNotebook(title: "Recetas")
        let bFolder = try b.store.createFolder(title: "facultad")
        let bCalc = try b.store.createNotebook(title: "Cálculo ", folderId: bFolder.id)
        _ = try b.store.addPage(notebookId: bCalc.id)
        _ = try b.store.createNotebook(title: "Viajes")
        let remote = try b.adapter.roots().map { SyncMessage.RootEntry(id: $0.id, kind: $0.kind, title: $0.title) }
        let found = SyncDuplicates.suspected(local: try a.adapter.roots(), remote: remote)
        XCTAssertEqual(Set(found.map(\.localTitle)), ["Facultad", "Cálculo"])
        XCTAssertEqual(found.count, 2)

        // Default: B's documents arrive as their own; A keeps everything.
        for root in try b.adapter.roots() where root.kind != .library { try a.receive(try b.commit(root.id), from: b) }
        let titles = try a.store.syncLiveDocuments().1.map(\.title).sorted()
        XCTAssertEqual(titles, ["Cálculo", "Cálculo", "Recetas", "Viajes"])
        XCTAssertEqual(try a.store.pages(notebookId: aCalc.id).count, 1)

        // Confirmed link on a fresh pair: A's notebook takes B's ID with no common history → review, not a merge.
        let c = try LibretaReviewDevice("c", home: try home("c")), d = try LibretaReviewDevice("d", home: try home("d"))
        let cCalc = try c.store.createNotebook(title: "Cálculo")
        let dCalc = try d.store.createNotebook(title: "Cálculo")
        _ = try d.store.addPage(notebookId: dCalc.id)
        let cDoc = try c.doc(notebook: cCalc.id), dDoc = try d.doc(notebook: dCalc.id)
        try c.commit(cDoc)
        let rd = try d.commit(dDoc)
        let candidate = try XCTUnwrap(SyncDuplicates.suspected(
            local: try c.adapter.roots(),
            remote: try d.adapter.roots().map { SyncMessage.RootEntry(id: $0.id, kind: $0.kind, title: $0.title) }).first)
        let linked = try SyncDuplicates.link(candidate, store: c.sync, adapter: c.adapter)
        XCTAssertEqual(try c.notebook(dDoc)?.id, cCalc.id)
        XCTAssertNil(try c.adapter.exporter.native(doc: cDoc))
        let relation = SyncRevisionGraph.classify(local: linked.ref, remote: SyncRevisionRef(rev: rd.manifest.rev, digest: rd.digest),
                                                  records: [linked.record, SyncRevisionRecord(rev: rd.manifest.rev, parents: [], digest: rd.digest)])
        XCTAssertEqual(SyncReconciler.decide(relation: relation, localKind: .update, remoteKind: .update, marker: nil), .review(.unknownBase))
        try c.storeReview(rd, from: d)
        XCTAssertEqual(try c.pageCount(dDoc), 1)
        XCTAssertEqual(try c.ledger.pending().map(\.doc), [dDoc])
    }
}
