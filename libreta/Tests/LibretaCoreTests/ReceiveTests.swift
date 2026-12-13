import XCTest
@_spi(Lecturas) @testable import LibretaCore

/// docs/SPEC.md «Receiving notes from Lecturas»: what the conformance scenario (`scenarios/receive.json`) cannot
/// show directly: row images of existing content, nothing written on skips and errors, concurrency, migration of an
/// older library, and the packages Lecturas' own writer produces.
final class ReceiveTests: LibretaTestCase {
    static let conformance = ConformanceTests.root
    static func archive(_ name: String) -> URL { conformance.appendingPathComponent("archives/\(name)") }

    /// Every row of the library's own tables (search included) as text, plus the asset files: a byte-level image.
    func libraryImage(_ s: LibretaStore? = nil) throws -> [String] {
        let st = s ?? store!
        var out: [String] = []
        for table in ["folders", "notebooks", "pages", "elements", "assets", "search_docs", "notebook_links", "received_items"] {
            for row in try st.db.query("SELECT * FROM \(table) ORDER BY rowid") {
                out.append(table + ":" + Self.describe(row))
            }
        }
        let assets = st.location.assetsURL
        let files = (FileManager.default.enumerator(atPath: assets.path)?.allObjects as? [String]) ?? []
        return out + files.sorted().map { "file:" + $0 }
    }

    func pageRows(_ notebookId: String) throws -> [String] {
        try store.db.query("""
            SELECT p.*, (SELECT group_concat(e.id || '|' || e.z_key || '|' || e.data_json || '|' || hex(IFNULL(e.stroke_blob, ''))
                                             || '|' || e.updated_at, ';')
                         FROM elements e WHERE e.page_id = p.id) AS els
            FROM pages p WHERE p.notebook_id = ? ORDER BY p.id
            """, [notebookId]).map(Self.describe)
    }

    static func describe(_ row: SQLRow) -> String {
        row.columns.sorted { $0.value < $1.value }.map { "\($0.key)=\(row.values[$0.value])" }.joined(separator: ",")
    }

    // LR1 + LR3: existing pages and elements never change; new pages go after every live page, the user's included.
    func test_appendKeepsExistingRowsAndGoesLast() throws {
        let first = try store.receiveArchive(fileURL: Self.archive("lecturas-a.libreta"))
        XCTAssertTrue(first.created)
        XCTAssertEqual(first.appendedPageIds.count, 2)
        XCTAssertEqual(first.notebook.title, "Notas — Física universitaria, vol. 2")
        XCTAssertEqual(first.notebook.cover.design, .classicBlue)
        let nb = first.notebook.id
        let mine = try store.addPage(notebookId: nb, at: .end)
        _ = try store.addElements([text("mía")], pageId: mine.id)
        // A page the user trashed with a higher sort key does not pull the new pages behind it.
        let trashed = try store.addPage(notebookId: nb, at: .end)
        try store.deletePages([trashed.id])
        let before = try pageRows(nb)
        clock.advance(ms: 5000)

        let second = try store.receiveArchive(fileURL: Self.archive("lecturas-b.libreta"))
        XCTAssertFalse(second.created)
        XCTAssertEqual(second.notebook.id, nb)
        XCTAssertEqual(second.skippedCount, 1)
        XCTAssertEqual(second.appendedPageIds.count, 2)
        XCTAssertEqual(second.message, "Se agregaron 2 páginas de Lecturas a «Notas — Física universitaria, vol. 2»")
        let after = try pageRows(nb)
        // Old rows are byte-identical; the only new ones are the appended pages.
        XCTAssertEqual(after.filter { row in !second.appendedPageIds.contains { row.hasPrefix("id=text(\"\($0)\")") } }, before)
        XCTAssertEqual(after.count, before.count + 2)
        let live = try store.pages(notebookId: nb).map(\.id)
        XCTAssertEqual(live, first.appendedPageIds + [mine.id] + second.appendedPageIds)
        // Restoring the trashed page puts it back between the user's page and the received ones (no shared key).
        try store.restorePages([trashed.id])
        XCTAssertEqual(try store.pages(notebookId: nb).map(\.id), first.appendedPageIds + [mine.id, trashed.id] + second.appendedPageIds)
        XCTAssertGreaterThan(try store.requireNotebook(nb).updatedAt, first.notebook.updatedAt)
        // Element z keys and timestamps travel unchanged.
        let received = try store.elements(pageId: second.appendedPageIds[1])
        XCTAssertEqual(received.map(\.zKey), ["a0", "a1"])
        XCTAssertEqual(received.map(\.createdAt), [1_797_000_000_030, 1_797_000_000_030])
        try assertIntegrity()
    }

    // A re-send whose already-received item now carries another image: the skipped page's asset, stored before the
    // transaction, is collected at once (Lecturas core review round 1).
    func test_skippedItemsLeaveNoOrphanAssets() throws {
        let senderHome = home.deletingLastPathComponent().appendingPathComponent("libreta-sender-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: senderHome) }
        let sender = try LibretaStore(home: senderHome, clock: clock.clock)
        let n = try sender.createNotebook(title: "Origen", folderId: nil, paper: .default)
        let p1 = try sender.pages(notebookId: n.id)[0]
        let a1 = try sender.importImage(data: TestImages.make(width: 40, height: 30))
        let e = try sender.addElements([.image(ImageData(frame: Rect(x: 10, y: 10, w: 40, h: 30), assetId: a1.id))], pageId: p1.id)
        func append(_ items: [(String, String)]) -> ArchiveAppend {
            ArchiveAppend(notebookKey: "prueba:libro", title: "Notas — Libro", source: "Prueba", items: items.map { .init(pageId: $0.0, key: $0.1) })
        }
        _ = try store.receiveArchive(try sender.exportPages(notebookId: n.id, pageIds: [p1.id], append: append([(p1.id, "k1")])))
        let a2 = try sender.importImage(data: TestImages.make(width: 60, height: 20))
        _ = try sender.replaceElements(e.map(\.id), with: [.image(ImageData(frame: Rect(x: 10, y: 10, w: 60, h: 20), assetId: a2.id))], pageId: p1.id)
        let p2 = try sender.addPage(notebookId: n.id, at: .end)
        _ = try sender.addElements([text("nueva")], pageId: p2.id)
        let r = try store.receiveArchive(try sender.exportPages(notebookId: n.id, pageIds: [p1.id, p2.id],
                                                                append: append([(p1.id, "k1"), (p2.id, "k2")])))
        XCTAssertEqual(r.skippedCount, 1)
        XCTAssertEqual(r.appendedPageIds.count, 1)
        let rows = Set(try store.db.query("SELECT id FROM assets").compactMap { $0.string("id") })
        XCTAssertEqual(rows, try store.referencedAssetIds())
        XCTAssertEqual(rows.count, 1)
        try assertIntegrity()
    }

    // LR2: a package whose items all arrived writes nothing (not even asset files).
    func test_resendWritesNothing() throws {
        let first = try store.receiveArchive(fileURL: Self.archive("lecturas-a.libreta"))
        try store.purgeOrphanAssetsForTest()
        let image = try libraryImage()
        let version = try store.dataVersion()
        let again = try store.receiveArchive(fileURL: Self.archive("lecturas-a.libreta"))
        XCTAssertEqual(again.appendedPageIds, [])
        XCTAssertEqual(again.skippedCount, 2)
        XCTAssertFalse(again.created)
        XCTAssertEqual(again.notebook.id, first.notebook.id)
        XCTAssertEqual(again.message, "Ya estaban en «Notas — Física universitaria, vol. 2»: 2 páginas de Lecturas")
        XCTAssertEqual(try libraryImage(), image)
        XCTAssertEqual(try store.dataVersion(), version)
        // openArchive reports the same receive.
        XCTAssertEqual(try store.openArchive(fileURL: Self.archive("lecturas-a.libreta")).receive?.skippedCount, 2)
    }

    // LR6: malformed append → invalid, nothing written (database and asset files).
    func test_malformedAppendWritesNothing() throws {
        _ = try store.receiveArchive(fileURL: Self.archive("lecturas-a.libreta"))
        let image = try libraryImage()
        var root = try JSONValue.parse(Data(contentsOf: Self.archive("lecturas-page.libreta"))).objectValue!
        var append = root["append"]!.objectValue!
        append["notebookKey"] = .string("clave con espacios")
        root["append"] = .object(append)
        XCTAssertThrowsError(try store.receiveArchive(CanonicalJSON.data(.object(root)))) { e in
            XCTAssertEqual((e as? LibretaError)?.message, "El archivo .libreta no es válido: append.notebookKey no es válido")
        }
        XCTAssertThrowsError(try store.openArchive(CanonicalJSON.data(.object(root))))
        XCTAssertEqual(try libraryImage(), image, "the PDF asset of the refused file was not stored")
    }

    // Files without append: openArchive imports; receiveArchive refuses; importNotebook ignores append (LR5).
    func test_dispatch() throws {
        let plain = try store.openArchive(fileURL: Self.archive("basic.libreta"))
        guard case .imported(let r) = plain else { return XCTFail("basic.libreta must import") }
        XCTAssertEqual(r.pageCount, 3)
        XCTAssertNil(plain.receive)
        XCTAssertThrowsError(try store.receiveArchive(fileURL: Self.archive("basic.libreta")))
        let asNew = try store.importNotebook(fileURL: Self.archive("lecturas-a.libreta"))
        XCTAssertEqual(asNew.notebook.title, "Notas — Física universitaria, vol. 2")
        XCTAssertEqual(try store.notebookLinks(), [])
        let received = try store.openArchive(fileURL: Self.archive("lecturas-a.libreta"))
        XCTAssertEqual(received.receive?.created, true)
        XCTAssertNotEqual(received.notebook.id, asNew.notebook.id)
        // A received notebook exports as a plain .libreta.
        let exported = try JSONValue.parse(try store.exportNotebook(received.notebook.id))
        XCTAssertNil(exported["append"])
    }

    // Two receives of the same new key at once (two connections): one creates, the other appends nothing.
    func test_concurrentReceivesOfOneKey() throws {
        let other = try LibretaStore(home: home)
        let url = Self.archive("lecturas-a.libreta")
        var results: [Result<ArchiveReceiveResult, Error>] = Array(repeating: .failure(LibretaError(.io, "")), count: 2)
        DispatchQueue.concurrentPerform(iterations: 2) { i in
            results[i] = Result { try (i == 0 ? store! : other).receiveArchive(fileURL: url) }
        }
        let ok = try results.map { try $0.get() }
        XCTAssertEqual(ok.filter(\.created).count, 1)
        XCTAssertEqual(Set(ok.map(\.notebook.id)).count, 1)
        XCTAssertEqual(ok.map(\.appendedPageIds.count).sorted(), [0, 2])
        XCTAssertEqual(try store.notebooks(.all).count, 1)
        XCTAssertEqual(try store.receivedItems().count, 2)
        try assertIntegrity()
    }

    // LR4: trashed → a new notebook; forever → the link and records go with it (foreign keys).
    func test_trashAndDeleteForever() throws {
        let a = try store.receiveArchive(fileURL: Self.archive("lecturas-a.libreta"))
        try store.trashNotebook(a.notebook.id)
        let trashedRows = try pageRows(a.notebook.id)
        let b = try store.receiveArchive(fileURL: Self.archive("lecturas-a.libreta"))
        XCTAssertTrue(b.created)
        XCTAssertNotEqual(b.notebook.id, a.notebook.id)
        XCTAssertEqual(try pageRows(a.notebook.id), trashedRows)
        XCTAssertEqual(try store.notebookLinks().map(\.notebookId), [b.notebook.id])
        try store.trashNotebook(b.notebook.id)
        try store.deleteNotebookForever(b.notebook.id)
        XCTAssertEqual(try store.notebookLinks(), [])
        XCTAssertEqual(try store.receivedItems(notebookId: b.notebook.id), [])
        XCTAssertEqual(try store.receivedItems(notebookId: a.notebook.id).count, 2)
        // A received page deleted for good keeps its record (page id cleared): not re-added.
        try store.restoreNotebook(a.notebook.id)
        let c = try store.receiveArchive(fileURL: Self.archive("lecturas-b.libreta"))
        try store.deletePages([c.appendedPageIds[0]])
        try store.deletePagesForever([c.appendedPageIds[0]])
        XCTAssertTrue(try store.receivedItems(notebookId: c.notebook.id).contains { $0.pageId == nil })
        XCTAssertEqual(try store.receiveArchive(fileURL: Self.archive("lecturas-b.libreta")).appendedPageIds, [])
        try assertIntegrity()
    }

    // LR5: a library written before the migration (committed v1 database) opens, migrates and receives.
    func test_migratesV1Library() throws {
        let old = FileManager.default.temporaryDirectory.appendingPathComponent("libreta-v1-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: old) }
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Self.archive("library-v1.sqlite"), to: old.appendingPathComponent("libreta.sqlite"))
        let v1 = try SQLiteDatabase(path: old.appendingPathComponent("libreta.sqlite").path)
        XCTAssertEqual(v1.userVersion, 1)
        let migrated = try LibretaStore(home: old)
        XCTAssertEqual(migrated.schemaVersion, LibretaVersion.schema)
        XCTAssertEqual(try migrated.notebooks(.all).map(\.notebook.title), ["Cuaderno viejo"])
        XCTAssertEqual(try migrated.search("migración").count, 1)
        XCTAssertEqual(try migrated.notebookLinks(), [])
        let r = try migrated.receiveArchive(fileURL: Self.archive("lecturas-a.libreta"))
        XCTAssertTrue(r.created)
        try assertIntegrity(migrated)
    }

    func test_messages() throws {
        let n = try makeNotebook("Notas — X")
        func r(_ created: Bool, _ appended: Int, _ skipped: Int, _ source: String = "Lecturas") -> String {
            ArchiveReceiveResult(notebook: n, created: created, appendedPageIds: Array(repeating: "p", count: appended),
                                 skippedCount: skipped, source: source).message
        }
        XCTAssertEqual(r(true, 1, 0), "Se creó «Notas — X» con 1 página de Lecturas")
        XCTAssertEqual(r(true, 3, 0), "Se creó «Notas — X» con 3 páginas de Lecturas")
        XCTAssertEqual(r(false, 1, 2), "Se agregó 1 página de Lecturas a «Notas — X»")
        XCTAssertEqual(r(false, 0, 1), "Ya estaban en «Notas — X»: 1 página de Lecturas")
        XCTAssertEqual(r(false, 0, 4, " \n "), "Ya estaban en «Notas — X»: 4 páginas de otra app")
    }

    /// The packages Lecturas' own writer produced (`../lecturas/conformance/notes/libreta`), when that checkout is
    /// there: a first «Enviar notas» creates the notebook, a forced re-send of one sheet (`…:<send id>`) appends it.
    func test_lecturasWriterPackages() throws {
        let dir = Self.conformance.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("lecturas/conformance/notes/libreta")
        let sheets = dir.appendingPathComponent("sheets.libreta"), copy = dir.appendingPathComponent("copy.libreta")
        guard FileManager.default.fileExists(atPath: sheets.path), FileManager.default.fileExists(atPath: copy.path) else {
            throw XCTSkip("Lecturas' package fixtures are not in this checkout")
        }
        let first = try store.openArchive(fileURL: sheets).receive
        XCTAssertEqual(first?.created, true)
        XCTAssertEqual(first?.source, "Lecturas")
        XCTAssertTrue(first?.notebook.title.hasPrefix("Notas — ") == true)
        let count = first?.appendedPageIds.count ?? 0
        XCTAssertGreaterThan(count, 0)
        XCTAssertEqual(try store.openArchive(fileURL: sheets).receive?.skippedCount, count)
        let forced = try store.openArchive(fileURL: copy).receive
        XCTAssertEqual(forced?.notebook.id, first?.notebook.id)
        XCTAssertEqual(forced?.appendedPageIds.count, 1)
        XCTAssertEqual(try store.pages(notebookId: first!.notebook.id).count, count + 1)
        try assertIntegrity()
    }
}

extension LibretaStore {
    /// Collects unreferenced asset files so a library image is stable.
    func purgeOrphanAssetsForTest() throws { _ = try collectGarbage() }
}
