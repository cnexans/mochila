import XCTest
@_spi(Lecturas) @_spi(Sync) @testable import LibretaCore
import LibretaSync
import MochilaSyncCore

/// In-memory staging over files in the receiving library's sync-staging directory.
final class TestStaging: SyncStaging {
    var objects: [SHA256Hex: Data] = [:]
    let dir: URL

    init(dir: URL) throws {
        self.dir = dir
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    func contains(_ hash: SHA256Hex) -> Bool { objects[hash] != nil }

    func data(_ hash: SHA256Hex) throws -> Data {
        guard let d = objects[hash] else { throw LibretaError(.notFound, "staged") }
        return d
    }

    func fileURL(_ hash: SHA256Hex) throws -> URL {
        let url = dir.appendingPathComponent(hash.string)
        if !FileManager.default.fileExists(atPath: url.path) { try data(hash).write(to: url) }
        return url
    }
}

/// M12: validated apply (Kotlin twin LibretaSyncApplyTest).
final class LibretaSyncApplyTests: XCTestCase {
    var homeA: URL!
    var homeB: URL!
    var fx: LibretaSyncFixture!
    var source: LibretaSyncExporter!
    var target: LibretaStore!
    var applier: LibretaSyncApplier!

    override func setUpWithError() throws {
        let tmp = FileManager.default.temporaryDirectory
        homeA = tmp.appendingPathComponent("libreta-sync-a-\(UUID().uuidString)")
        homeB = tmp.appendingPathComponent("libreta-sync-b-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: homeA, withIntermediateDirectories: true)
        fx = try LibretaSyncFixture(home: homeA)
        source = LibretaSyncExporter(store: fx.store, ids: LibretaMemoryIDMap(), allocator: .sequence())
        target = try LibretaStore(home: homeB, clock: LibretaClock.stepping(from: 1_800_000_000_000))
        try target.enableSyncTracking()
        applier = LibretaSyncApplier(exporter: LibretaSyncExporter(store: target, ids: LibretaMemoryIDMap(), allocator: .random))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: homeA)
        try? FileManager.default.removeItem(at: homeB)
    }

    func staged(_ r: SyncExportedRevision, from store: LibretaStore? = nil, skipping: Set<String> = []) throws -> SyncStagedRevision {
        let staging = try TestStaging(dir: target.syncStagingURL.appendingPathComponent(UUID().uuidString))
        for (h, d) in r.records { staging.objects[h] = d }
        for a in r.manifest.records.flatMap(\.assets) where !skipping.contains(a.hash.string) {
            staging.objects[a.hash] = try (store ?? fx.store).assetData(a.hash.string)
        }
        return SyncStagedRevision(manifest: r.manifest, digest: r.digest, peer: SHA256Hex.digest(of: Data("peer".utf8)), staging: staging)
    }

    func applyAll() throws -> [(String, SyncExportedRevision)] {
        let exported = try fx.exportAll(source)
        for (_, r) in exported {
            let s = try staged(r)
            try applier.validate(s)
            XCTAssertEqual(try applier.apply(s), .applied)
        }
        return exported
    }

    /// Rows of every table plus asset files: "nothing changed" checks.
    func image(_ s: LibretaStore) throws -> [String] {
        var out: [String] = []
        for t in ["folders", "notebooks", "pages", "elements", "assets"] {
            out += try s.db.query("SELECT * FROM \(t) ORDER BY rowid").map { r in "\(t):" + r.columns.sorted { $0.value < $1.value }.map { "\($0.key)=\(String(describing: r.values[$0.value]))" }.joined(separator: ",") }
        }
        return out
    }

    /// The same revision with one record payload rewritten (hash, size and manifest recomputed).
    func mutate(_ r: SyncExportedRevision, type: String, nth: Int = 0, _ change: (inout [String: JSONValue]) -> Void) throws -> SyncExportedRevision {
        var m = r.manifest
        var records = r.records
        let idx = m.records.indices.filter { m.records[$0].type == type }[nth]
        var o = try JSONValue.parse(records[m.records[idx].hash]!).objectValue!
        change(&o)
        let payload = CanonicalJSON.data(.object(o))
        let h = SHA256Hex.digest(of: payload)
        records[h] = payload
        m.records[idx].hash = h
        m.records[idx].bytes = payload.count
        return SyncExportedRevision(manifest: m, manifestBytes: try SyncManifestCodec.encode(m), records: records)
    }

    func nbRevision() throws -> SyncExportedRevision {
        let exported = try fx.exportAll(source)
        for (label, r) in exported where label != "nb" { _ = try applier.apply(try staged(r)) }
        return exported.first { $0.0 == "nb" }!.1
    }

    // MARK: Round trip

    func testApplyReproducesTheSourceExactly() throws {
        let exported = try applyAll()
        let back = LibretaSyncExporter(store: target, ids: applier.exporter.ids, allocator: .random)
        for (label, r) in exported {
            let again = try back.export(doc: r.manifest.doc, rev: LibretaSyncFixture.rev(label), parents: [], author: LibretaSyncFixture.author,
                                        visibility: nil)
            XCTAssertEqual(again.digest, r.digest, label)
        }
        XCTAssertEqual(try target.integrityCheck(), "ok")
        XCTAssertEqual(try target.foreignKeyCheck(), [])
        // Searchable, PDF text reindexed, assets verified.
        XCTAssertFalse(try target.search("Teorema").isEmpty)
        // Re-applying the same revision changes nothing.
        let before = try image(target)
        for (_, r) in exported { _ = try applier.apply(try staged(r)) }
        XCTAssertEqual(try image(target), before)
    }

    func testRemotePageRemovalTrashesTheLocalPage() throws {
        let nb = try nbRevision()
        _ = try applier.apply(try staged(nb))
        let local = try applier.exporter.native(doc: nb.manifest.doc)!.1
        XCTAssertEqual(try target.pages(notebookId: local).count, 3)
        try fx.store.deletePages([try fx.store.pages(notebookId: try fx.run.ref(.string("@nb")))[1].id])
        let next = try source.export(doc: nb.manifest.doc, rev: LibretaSyncFixture.rev("nb2"), parents: [nb.manifest.rev],
                                     author: LibretaSyncFixture.author, visibility: nil)
        _ = try applier.apply(try staged(next))
        XCTAssertEqual(try target.pages(notebookId: local).count, 2)
        XCTAssertEqual(try target.pages(notebookId: local, includeDeleted: true).count, 3, "trashed, recoverable")
    }

    func testDeleteManifestTrashesTheNotebook() throws {
        let nb = try nbRevision()
        _ = try applier.apply(try staged(nb))
        let local = try applier.exporter.native(doc: nb.manifest.doc)!.1
        try fx.store.trashNotebook(try fx.run.ref(.string("@nb")))
        let del = try source.export(doc: nb.manifest.doc, rev: LibretaSyncFixture.rev("del"), parents: [nb.manifest.rev],
                                    author: LibretaSyncFixture.author, visibility: nil)
        XCTAssertEqual(del.manifest.kind, .delete)
        _ = try applier.apply(try staged(del))
        XCTAssertNotNil(try target.notebook(local)?.deletedAt)
    }

    // MARK: Validation: nothing written on failure

    func assertRejected(_ r: SyncExportedRevision, skipping: Set<String> = [], file: StaticString = #filePath, line: UInt = #line) throws {
        let before = try image(target)
        let s = try staged(r, skipping: skipping)
        XCTAssertThrowsError(try { try applier.validate(s); _ = try applier.apply(s) }(), file: file, line: line) { e in
            XCTAssertTrue(e is SyncAdapterError, "\(e)", file: file, line: line)
        }
        XCTAssertEqual(try image(target), before, "no partial write", file: file, line: line)
    }

    /// A page names the type its paper travels with; a template this build does not know asks for an update.
    func testPaperTemplateAndRecordTypeMustAgree() throws {
        let nb = try nbRevision()
        func setTemplate(_ t: String) throws -> SyncExportedRevision {
            try mutate(nb, type: "libreta.page.v1") { o in
                var p = o["paper"]!.objectValue!
                p["template"] = .string(t)
                o["paper"] = .object(p)
            }
        }
        for (t, code) in [("legal-pad", SyncErrorCode.invalidObject), ("papel-del-futuro", .unsupportedType)] {
            let r = try setTemplate(t)
            try assertRejected(r)
            XCTAssertThrowsError(try applier.validate(try staged(r))) { XCTAssertEqual(($0 as? SyncAdapterError)?.code, code, t) }
        }
    }

    func testInvalidContentWritesNothing() throws {
        let nb = try nbRevision()
        try assertRejected(try mutate(nb, type: "libreta.page.v1") { $0["sortKey"] = .string("!!") })
        try assertRejected(try mutate(nb, type: "libreta.stroke.v1") { o in
            var d = o["data"]!.objectValue!
            d["grain"] = .string("zz")
            o["data"] = .object(d)
        })
        try assertRejected(try mutate(nb, type: "libreta.page.v1") { $0["extra"] = .bool(true) })
        // A missing PDF asset.
        try assertRejected(nb, skipping: [try fx.run.ref(.string("@pdf"))])
        // A hash mismatch: the staged bytes are not the announced object.
        var bad = try staged(nb)
        let h = nb.manifest.records[1].hash
        (bad.staging as! TestStaging).objects[h] = Data("{}".utf8)
        let before = try image(target)
        XCTAssertThrowsError(try applier.apply(bad))
        XCTAssertEqual(try image(target), before)
        bad = try staged(nb)
        XCTAssertEqual(try applier.apply(bad), .applied)
    }

    func testImageOverTheSideLimitIsRejected() throws {
        let nb = try nbRevision()
        let big = TestImages.declaredPNG(width: 5000, height: 10)
        let hash = SHA256Hex.digest(of: big)
        var m = nb.manifest
        var records = nb.records
        let idx = m.records.firstIndex { $0.type == "libreta.image.v1" }!
        var o = try JSONValue.parse(records[m.records[idx].hash]!).objectValue!
        var d = o["data"]!.objectValue!
        d["assetId"] = .string(hash.string)
        o["data"] = .object(d)
        let payload = CanonicalJSON.data(.object(o))
        records[SHA256Hex.digest(of: payload)] = payload
        m.records[idx] = SyncRecordDescriptor(id: m.records[idx].id, type: m.records[idx].type, hash: SHA256Hex.digest(of: payload),
                                              bytes: payload.count, refs: m.records[idx].refs,
                                              assets: [SyncAssetRef(hash: hash, bytes: big.count, mime: "image/png")])
        let r = SyncExportedRevision(manifest: m, manifestBytes: try SyncManifestCodec.encode(m), records: records)
        let s = try staged(r, skipping: [hash.string])
        (s.staging as! TestStaging).objects[hash] = big
        let before = try image(target)
        XCTAssertThrowsError(try applier.apply(s))
        XCTAssertEqual(try image(target), before)
    }

    /// A logical document keeps its kind (review fix 3): a notebook root for an ID this library maps as a folder, or a
    /// folder root for one it maps as a notebook, is refused instead of mapping the ID in both namespaces.
    func testARootWhoseKindDiffersFromTheLocalMappingIsRejected() throws {
        let exported = try fx.exportAll(source)
        let folderRev = try XCTUnwrap(exported.first { $0.1.manifest.records.first?.type == "libreta.folder.v1" }).1
        let nb = try XCTUnwrap(exported.first { $0.0 == "nb" }).1
        let ids = applier.exporter.ids
        let here = try target.createFolder(title: "Aquí es carpeta")
        try ids.map(kind: LibretaSyncKind.folder, local: here.id, logical: nb.manifest.doc)
        try assertRejected(nb)
        XCTAssertNil(try ids.localID(kind: LibretaSyncKind.notebook, logical: nb.manifest.doc))
        let nbHere = try target.createNotebook(title: "Aquí es libreta")
        try ids.map(kind: LibretaSyncKind.notebook, local: nbHere.id, logical: folderRev.manifest.doc)
        try assertRejected(folderRev)
        XCTAssertNil(try ids.localID(kind: LibretaSyncKind.folder, logical: folderRev.manifest.doc))
        XCTAssertEqual(try applier.exporter.roots().map(\.id).count, Set(try applier.exporter.roots().map(\.id)).count, "unique ROOTS ids")
    }

    func testZeroLivePagesIsRejectedWithThePriorStateIntact() throws {
        let nb = try nbRevision()
        XCTAssertEqual(try applier.apply(try staged(nb)), .applied)
        var m = nb.manifest
        m.records = m.records.filter { $0.type == "libreta.notebook.v1" }
        let r = SyncExportedRevision(manifest: m, manifestBytes: try SyncManifestCodec.encode(m), records: nb.records)
        try assertRejected(r)
        let local = try applier.exporter.native(doc: nb.manifest.doc)!.1
        XCTAssertEqual(try target.pages(notebookId: local).count, 3)
    }

    // MARK: Atomicity, undo, GC, deferral, manual import

    func testCrashBeforeCommitLeavesTheOldStateAndAfterCommitTheNew() throws {
        let nb = try nbRevision()
        struct Crash: Error {}
        let s = try staged(nb)
        let notebooks = try target.db.scalarInt("SELECT COUNT(*) FROM notebooks")
        XCTAssertEqual(try target.db.scalarInt("SELECT COUNT(*) FROM assets"), 0)
        XCTAssertThrowsError(try target.write { _ = try applier.apply(s); throw Crash() })
        let reopened = try LibretaStore(home: homeB)
        XCTAssertEqual(try reopened.db.scalarInt("SELECT COUNT(*) FROM notebooks"), notebooks)
        XCTAssertEqual(try reopened.db.scalarInt("SELECT COUNT(*) FROM assets"), 0, "no orphan asset rows")
        _ = try applier.apply(try staged(nb))
        let after = try LibretaStore(home: homeB)
        XCTAssertEqual(try after.db.scalarInt("SELECT COUNT(*) FROM notebooks"), notebooks + 1)
        XCTAssertEqual(try after.db.scalarInt("SELECT COUNT(*) FROM assets"), 2)
        XCTAssertEqual(try after.integrityCheck(), "ok")
    }

    /// The first apply on a fresh receiver creates the waiting-parents table inside its transaction; when that apply
    /// rolls back, the table goes with it, and later applies must not assume it exists (review fix 2, issue 1).
    func testARolledBackFirstApplyDoesNotBreakLaterApplies() throws {
        struct Crash: Error {}
        let exported = try fx.exportAll(source)
        let first = try XCTUnwrap(exported.first { $0.1.manifest.records.first?.type == "libreta.folder.v1" }).1
        XCTAssertThrowsError(try target.write { _ = try applier.apply(try staged(first)); throw Crash() })
        XCTAssertTrue(try target.db.query("SELECT name FROM sqlite_master WHERE name = 'libreta_sync_pending_parents'").isEmpty,
                      "the table rolled back with the apply")
        for (label, r) in exported { XCTAssertEqual(try applier.apply(try staged(r)), .applied, label) }
        XCTAssertEqual(try target.integrityCheck(), "ok")
    }

    func testUndoEntryBeforeARemoteApplyConflicts() throws {
        let nb = try nbRevision()
        _ = try applier.apply(try staged(nb))
        let local = try applier.exporter.native(doc: nb.manifest.doc)!.1
        let page = try target.pages(notebookId: local)[0]
        let log = try OperationLog(store: target, notebookId: local)
        try log.addElements([.text(TextData(frame: Rect(x: 1, y: 1, w: 50, h: 20), markdown: "local"))], pageId: page.id)
        let next = try source.export(doc: nb.manifest.doc, rev: LibretaSyncFixture.rev("nb2"), parents: [nb.manifest.rev],
                                     author: LibretaSyncFixture.author, visibility: nil)
        _ = try applier.apply(try staged(next))
        XCTAssertThrowsError(try log.undo()) { e in
            XCTAssertEqual((e as? LibretaError)?.message, "Otro cambio impide deshacer")
        }
        XCTAssertNil(try log.undoCandidate(), "the conflicting entry is discarded")
    }

    func testGarbageCollectionKeepsPinnedAssets() throws {
        let pinned = try target.storeAsset(data: TestImages.make(width: 4, height: 4), mime: "image/png", width: 4, height: 4)
        try target.syncPinAssets([pinned.id], reason: "review:1")
        XCTAssertEqual(try target.collectGarbage(), 0)
        XCTAssertNotNil(try target.asset(pinned.id))
        try target.syncUnpinAssets(reason: "review:1")
        XCTAssertEqual(try target.collectGarbage(), 1)
        // Orphan staged files are removed on start unless a pending transfer keeps them.
        try FileManager.default.createDirectory(at: target.syncStagingURL, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: target.syncStagingURL.appendingPathComponent("keep"))
        try Data("y".utf8).write(to: target.syncStagingURL.appendingPathComponent("orphan"))
        try target.syncCleanStaging(keeping: ["keep"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.syncStagingURL.path), ["keep"])
    }

    final class Probe: LibretaDirtyEditorProbe {
        var dirty = true
        func hasUnsavedEdits(notebookId: String) -> Bool { dirty }
    }

    func testApplyDefersWhileTheEditorIsDirtyAndNotifiesAfterApply() throws {
        let nb = try nbRevision()
        _ = try applier.apply(try staged(nb))
        let probe = Probe()
        applier.probe = probe
        let before = try image(target)
        XCTAssertEqual(try applier.apply(try staged(nb)), .deferred)
        XCTAssertEqual(try image(target), before)
        probe.dirty = false
        let expectation = expectation(forNotification: LibretaSyncApplier.didApply, object: target)
        XCTAssertEqual(try applier.apply(try staged(nb)), .applied)
        wait(for: [expectation], timeout: 1)
    }

    func testManualOpenArchiveStaysAnUnlinkedCopy() throws {
        let nb = try nbRevision()
        _ = try applier.apply(try staged(nb))
        let local = try applier.exporter.native(doc: nb.manifest.doc)!.1
        let opened = try target.openArchive(try target.exportNotebook(local))
        XCTAssertNotEqual(opened.notebook.id, local)
        XCTAssertNil(try applier.exporter.ids.logicalID(kind: LibretaSyncKind.notebook, local: opened.notebook.id))
    }

    func testFolderCycleIsRejected() throws {
        _ = try applyAll()
        let fac = try applier.exporter.native(doc: try source.logical(document: .folder, try fx.run.ref(.string("@fac"))))!.1
        let alg = try applier.exporter.native(doc: try source.logical(document: .folder, try fx.run.ref(.string("@alg"))))!.1
        XCTAssertThrowsError(try target.syncApplyFolder(id: fac, title: "Facultad", parentId: alg))
        XCTAssertNil(try target.folder(fac)?.parentId)
    }

    /// A received notebook can only write its own pages and elements: a page or element ID that maps to a row of
    /// another notebook here (a peer replaying record IDs from an earlier, revoked share) is refused with nothing
    /// written, and the other notebook keeps its page and strokes.
    func testPagesAndElementsOfAnotherNotebookAreRefused() throws {
        let exported = try applyAll()
        let nb = exported.first { $0.0 == "nb" }!.1
        let ids = applier.exporter.ids
        let priv = try target.createNotebook(title: "Privada")
        let page = try target.pages(notebookId: priv.id)[0]
        let stroke = try target.addElement(try .stroke(StrokeStyle(tool: .ballpoint, color: "#1C1C1EFF", width: 1.4),
                                                       points: (0..<4).map { StrokePoint(x: Double($0), y: 1, pressure: 0.5, tilt: 0, azimuth: 0, time: Double($0)) }),
                                           pageId: page.id)
        let pageRecord = try XCTUnwrap(nb.manifest.records.first { $0.type == SyncStructure.page.syncTypeID })
        let elementRecord = try XCTUnwrap(nb.manifest.records.first { ElementKind.fromSyncTypeID($0.type) != nil })
        let ownPage = try XCTUnwrap(ids.localID(kind: LibretaSyncKind.page, logical: pageRecord.id))
        let ownElement = try XCTUnwrap(ids.localID(kind: LibretaSyncKind.element, logical: elementRecord.id))

        try ids.map(kind: LibretaSyncKind.page, local: page.id, logical: pageRecord.id)
        try assertRejected(nb)
        try ids.map(kind: LibretaSyncKind.page, local: ownPage, logical: pageRecord.id)
        try ids.map(kind: LibretaSyncKind.element, local: stroke.id, logical: elementRecord.id)
        try assertRejected(nb)
        try ids.map(kind: LibretaSyncKind.element, local: ownElement, logical: elementRecord.id)
        XCTAssertEqual(try target.page(page.id)?.notebookId, priv.id)
        XCTAssertEqual(try target.elements(pageId: page.id).map(\.id), [stroke.id])
        XCTAssertEqual(try applier.apply(try staged(nb)), .applied, "the right mapping applies again")
    }

    /// A refusal after the incoming assets were stored (here: a page owned by another notebook) rolls back without
    /// consuming the staged files, so a retry in the same session still finds them (it used to fail with «no coincide
    /// con su sha256» because the file had been moved out of staging).
    func testRefusedApplyLeavesStagedAssetsForARetry() throws {
        let nb = try nbRevision()
        let s = try staged(nb)
        let staging = try XCTUnwrap(s.staging as? TestStaging)
        let incoming = Set(nb.manifest.records.flatMap(\.assets).map(\.hash)).filter { !target.syncHasAsset($0.string) }
        XCTAssertFalse(incoming.isEmpty)
        let priv = try target.createNotebook(title: "Privada")
        let pageRecord = try XCTUnwrap(nb.manifest.records.first { $0.type == SyncStructure.page.syncTypeID })
        try applier.exporter.ids.map(kind: LibretaSyncKind.page, local: try target.pages(notebookId: priv.id)[0].id, logical: pageRecord.id)
        XCTAssertThrowsError(try applier.apply(s))
        for h in incoming {
            XCTAssertTrue(FileManager.default.fileExists(atPath: staging.dir.appendingPathComponent(h.string).path), "still staged")
            XCTAssertFalse(target.syncHasAsset(h.string))
        }
        try applier.exporter.ids.map(kind: LibretaSyncKind.page, local: IDGenerator.make(), logical: pageRecord.id)
        XCTAssertEqual(try applier.apply(s), .applied, "the retry finds its staged assets")
        for h in incoming { XCTAssertTrue(target.syncHasAsset(h.string)) }
        XCTAssertEqual(try target.integrityCheck(), "ok")
    }

    /// A received placement names only folders shared with its sender: a folder outside that pair's scope is ignored
    /// like a redacted parent (the local placement stays), so a peer cannot move a shared notebook into a private one.
    func testReceivedParentOutsideThePairScopeKeepsThePlacement() throws {
        let exported = try applyAll()
        let doc = { (label: String) in exported.first { $0.0 == label }!.1.manifest.doc }
        let native = { (label: String) throws -> String in try self.applier.exporter.native(doc: doc(label))!.1 }
        let fac = try native("fac"), alg = try native("alg"), nb = try native("nb")
        XCTAssertEqual(try target.notebook(nb)?.folderId, alg)
        _ = try target.moveNotebook(nb, to: fac)
        applier.scope = { _ in [doc("fac"), doc("nb")] }
        XCTAssertEqual(try applier.apply(try staged(exported.first { $0.0 == "nb" }!.1)), .applied)
        XCTAssertEqual(try target.notebook(nb)?.folderId, fac, "alg is not shared with the sender")
        applier.scope = { _ in [doc("fac"), doc("alg"), doc("nb")] }
        XCTAssertEqual(try applier.apply(try staged(exported.first { $0.0 == "nb" }!.1)), .applied)
        XCTAssertEqual(try target.notebook(nb)?.folderId, alg)
    }

    /// A received scope exit keeps the document (RFC «Preserve detached local content»), never trashes it: a notebook
    /// inside a shared folder is detached to the root, a folder with its contents.
    func testScopeExitDetachesAndNeverTrashes() throws {
        let exported = try applyAll()
        let doc = { (label: String) in exported.first { $0.0 == label }!.1.manifest.doc }
        let native = { (label: String) throws -> String in try self.applier.exporter.native(doc: doc(label))!.1 }
        let alg = try native("alg"), nb = try native("nb")
        func exit(_ label: String) throws -> SyncStagedRevision {
            let m = SyncManifest(app: "libreta", doc: doc(label), rev: LibretaSyncFixture.rev("exit-" + label),
                                 author: LibretaSyncFixture.author, parents: [LibretaSyncFixture.rev(label)], kind: .exit,
                                 root: nil, records: [], affected: [doc(label)], group: nil)
            return try staged(SyncExportedRevision(manifest: m, manifestBytes: try SyncManifestCodec.encode(m), records: [:]))
        }
        XCTAssertEqual(try applier.apply(try exit("nb")), .applied)
        XCTAssertNil(try target.notebook(nb)?.deletedAt, "an exit is not a deletion")
        XCTAssertNil(try target.notebook(nb)?.folderId, "detached to the root")
        _ = try target.moveNotebook(nb, to: alg)
        XCTAssertEqual(try applier.apply(try exit("alg")), .applied)
        XCTAssertNil(try target.folder(alg)?.deletedAt)
        XCTAssertNil(try target.folder(alg)?.parentId)
        XCTAssertEqual(try target.notebook(nb)?.folderId, alg, "its contents stay in it")
        XCTAssertNil(try target.notebook(nb)?.deletedAt)
    }

    /// A received revision never leaves a live document inside a folder that is in the local trash (the trash purge
    /// would hard-delete it with the folder): it goes to the root, waits for that folder, and is adopted when a
    /// revision revives the folder. The store refuses a trashed parent outright.
    func testReceivedDocumentsNeverLandInATrashedFolder() throws {
        let exported = try applyAll()
        let native = { (label: String) throws -> String in
            try self.applier.exporter.native(doc: exported.first { $0.0 == label }!.1.manifest.doc)!.1
        }
        let fac = try native("fac"), alg = try native("alg"), empty = try native("empty"), nb = try native("nb")
        try target.trashFolder(alg)
        XCTAssertNotNil(try target.notebook(nb)?.deletedAt)

        // «Usar la versión recibida» of the notebook and of the subfolder: both revive at the root, not in `alg`.
        for label in ["nb", "empty"] { XCTAssertEqual(try applier.apply(try staged(exported.first { $0.0 == label }!.1)), .applied) }
        XCTAssertNil(try target.notebook(nb)?.deletedAt)
        XCTAssertNil(try target.notebook(nb)?.folderId)
        XCTAssertNil(try target.folder(empty)?.deletedAt)
        XCTAssertNil(try target.folder(empty)?.parentId)
        XCTAssertThrowsError(try target.syncApplyFolder(id: empty, title: "Vacía", parentId: alg))

        // The trashed folder's own revision revives it: the waiting children are adopted back under it.
        XCTAssertEqual(try applier.apply(try staged(exported.first { $0.0 == "alg" }!.1)), .applied)
        XCTAssertNil(try target.folder(alg)?.deletedAt)
        XCTAssertEqual(try target.folder(alg)?.parentId, fac)
        XCTAssertEqual(try target.notebook(nb)?.folderId, alg)
        XCTAssertEqual(try target.folder(empty)?.parentId, alg)
        XCTAssertEqual(try target.integrityCheck(), "ok")
    }
}

/// The engine's SyncSQL bridge joins the library's write transaction.
final class LibretaSyncSQLTests: LibretaTestCase {
    func testEngineRowsCommitAndRollBackWithLibraryRows() throws {
        let sql = LibretaSyncSQL(store: store)
        try sql.execute("CREATE TABLE IF NOT EXISTS mochila_sync_probe (k TEXT PRIMARY KEY, v BLOB, n INTEGER, r REAL)")
        struct Boom: Error {}
        XCTAssertThrowsError(try store.write {
            _ = try store.createNotebook(title: "Junto")
            try sql.transaction { try sql.execute("INSERT INTO mochila_sync_probe VALUES ('a', x'00ff', 7, 1.5)", []) }
            throw Boom()
        }) { XCTAssertTrue($0 is LibretaError || $0 is Boom) }
        XCTAssertEqual(try sql.query("SELECT COUNT(*) AS c FROM mochila_sync_probe")[0].int("c"), 0)
        XCTAssertEqual(try store.notebooks().count, 0)
        // An error thrown by the engine body keeps its type and rolls back only that body.
        try store.write {
            _ = try store.createNotebook(title: "Junto")
            XCTAssertThrowsError(try sql.transaction { try sql.execute("INSERT INTO mochila_sync_probe VALUES ('b', NULL, 1, NULL)", []); throw Boom() }) {
                XCTAssertTrue($0 is Boom)
            }
            try sql.transaction { try sql.execute("INSERT INTO mochila_sync_probe VALUES (?, ?, ?, ?)", [.text("c"), .blob(Data([1, 2])), .int(3), .real(0.5)]) }
        }
        let rows = try sql.query("SELECT k, v, n, r FROM mochila_sync_probe", [])
        XCTAssertEqual(rows.map { $0.text("k") }, ["c"])
        XCTAssertEqual(rows[0].blob("v"), Data([1, 2]))
        XCTAssertEqual(rows[0]["r"], .real(0.5))
        XCTAssertEqual(try store.notebooks().count, 1)
    }
}
