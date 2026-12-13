import XCTest
@_spi(Lecturas) import LibretaCore
@testable import LecturasCore

final class LibraryTests: XCTestCase {
    func testLinkedPDFRetainsAliasAndSurvivesRemovalOfSource() throws {
        let t = try TempLibrary()
        let data = Fixtures.pdf(pages: [["El faro"]], title: "El faro", author: "Ana")
        let source = try t.write("original.pdf", data)
        let alias = source.deletingLastPathComponent().appendingPathComponent("enlace.pdf")
        let fm = FileManager.default
        try fm.createSymbolicLink(atPath: alias.path, withDestinationPath: source.lastPathComponent)
        let result = try t.add([alias, source])
        XCTAssertEqual(result.map(\.status), [.added, .skipped])
        let book = try XCTUnwrap(result.first?.book)
        XCTAssertEqual(book.originalName, alias.lastPathComponent)
        try fm.removeItem(at: alias)
        try fm.removeItem(at: source)
        XCTAssertEqual(try Data(contentsOf: t.library.location.bookURL(fileName: book.fileName)), data)
    }

    func testMetadataFieldAfterSixteenWords() throws {
        let t = try TempLibrary()
        let title = String(repeating: "capítulo ", count: 18) + "astronomía"
        let pdf = try t.write("texto.pdf", Fixtures.pdf(pages: [["Otro texto"]], title: title, author: "Ana"))
        let book = try XCTUnwrap(try t.add([pdf]).first?.book)
        let hits = try Search.run(t.library, query: "astronomía").metadata
        XCTAssertEqual(hits.map(\.book.id), [book.id])
        XCTAssertEqual(hits.first?.fields, ["title"])
    }

    func testImportPDFMetadataCoverAndIndex() throws {
        let t = try TempLibrary()
        let a = try t.write("Ana López - Historia del agua (1999).pdf", Fixtures.pdf(pages: Fixtures.textPages(3, extra: [2: "ISBN 978-84-376-0494-7"])))
        let b = try t.write("b.pdf", Fixtures.pdf(pages: Fixtures.textPages(120), title: "Tratado de la montaña", author: "Administrator"))
        let c = try t.write("cover.pdf", Fixtures.pdf(pages: [["Portada"]] + Fixtures.textPages(2), title: "Con tapa", author: "Bea Paz", imageCover: true))
        let junk = try t.write("nota.txt", Data("hola".utf8))
        let r = try t.add([a, b, c, junk, a])
        XCTAssertEqual(r.map(\.status), [.added, .added, .added, .rejected, .skipped])
        XCTAssertEqual(r[3].label, "Rechazado · no es PDF ni EPUB")
        XCTAssertTrue(r[4].label.hasPrefix("Omitido · ya está: Historia del agua"))
        let ba = try XCTUnwrap(try t.library.book(id: r[0].book!.id))
        XCTAssertEqual(ba.author, "Ana López"); XCTAssertEqual(ba.year, 1999); XCTAssertEqual(ba.isbn, "9788437604947")
        XCTAssertEqual(ba.fileName, "Ana López - Historia del agua (1999).pdf")
        XCTAssertEqual(ba.textState, .done)
        XCTAssertEqual(ba.cover.mode, .generated)
        let bb = try XCTUnwrap(try t.library.book(id: r[1].book!.id))
        XCTAssertEqual(bb.author, ""); XCTAssertEqual(bb.title, "Tratado de la montaña"); XCTAssertEqual(bb.length, .medio)
        let bc = try XCTUnwrap(try t.library.book(id: r[2].book!.id))
        XCTAssertEqual(bc.cover.source, .pdfPage)
        XCTAssertTrue(FileManager.default.fileExists(atPath: t.library.location.coverURL(bookId: bc.id).path))
        // Search: metadata + text, short query, ñ filter.
        let s = try Search.run(t.library, query: "montaña")
        XCTAssertEqual(s.metadata.map(\.book.id), [bb.id])
        XCTAssertGreaterThan(s.text.count, 0)
        XCTAssertTrue(s.text.allSatisfy { h in h.matches.allSatisfy { m in
            let u = Array(h.text.utf16); return String(decoding: u[m[0]..<m[1]], as: UTF16.self).lowercased().hasPrefix("montaña") } })
        XCTAssertTrue(try Search.run(t.library, query: "de").shortQuery)
        let one = try Search.run(t.library, query: "historia", bookId: ba.id)
        XCTAssertTrue(one.text.allSatisfy { $0.bookId == ba.id })
        XCTAssertEqual(try Search.run(t.library, query: "9788437604947").metadata.map(\.book.id), [ba.id])
        XCTAssertEqual(try Search.run(t.library, query: "843760494X").metadata.map(\.book.id), [ba.id])
        XCTAssertTrue(try t.library.check().isEmpty)
    }

    func testEPUBImportAndDRM() throws {
        let t = try TempLibrary()
        let e = t.inputs.appendingPathComponent("novela.epub")
        try Fixtures.epub(at: e, title: "Novela del otoño", author: "Clara Ruiz", chapters: ["uno dos tres otoño", "cuatro cinco", "seis"],
                          identifier: "urn:isbn:9788437604947")
        let d = t.inputs.appendingPathComponent("drm.epub")
        try Fixtures.epub(at: d, title: "X", author: "Y", chapters: ["a"], drm: true)
        let r = try t.add([e, d])
        XCTAssertEqual(r.map(\.status), [.added, .rejected])
        XCTAssertEqual(r[1].label, "Rechazado · EPUB protegido (DRM)")
        let b = try t.library.requireBook(r[0].book!.id)
        XCTAssertEqual(b.format, .epub); XCTAssertEqual(b.chapterCount, 3); XCTAssertEqual(b.tocCount, 3)
        XCTAssertEqual(b.year, 1905); XCTAssertEqual(b.language, "es"); XCTAssertEqual(b.isbn, "9788437604947")
        XCTAssertEqual(b.cover.source, .epub)
        XCTAssertEqual(b.fileName, "Clara Ruiz - Novela del otoño (1905).epub")
        let s = try Search.run(t.library, query: "otoño")
        XCTAssertEqual(s.text.first?.unit, 0)
        XCTAssertFalse(s.text.contains { $0.text.contains("alert") })
    }

    func testEditRenameTagsCategories() throws {
        let t = try TempLibrary()
        let a = try t.write("a.pdf", Fixtures.pdf(pages: Fixtures.textPages(2), title: "Uno", author: "Ana Paz"))
        let b = try t.write("b.pdf", Fixtures.pdf(pages: Fixtures.textPages(3), title: "Dos", author: "Ana Paz"))
        let r = try t.add([a, b], index: false)
        let id = r[0].book!.id
        var e = BookEdit(); e.title = "Dos"; e.year = .some(2001); e.addTags = ["Física", "fisica", "Mecánica"]
        let res = try t.library.edit(id, e)
        XCTAssertEqual(res.book.fileName, "Ana Paz - Dos (2001).pdf")
        XCTAssertEqual(res.book.tags, ["Física", "Mecánica"])
        var e2 = BookEdit(); e2.year = .some(nil)
        XCTAssertEqual(try t.library.edit(id, e2).book.fileName, "Ana Paz - Dos (1).pdf")
        var bad = BookEdit(); bad.isbn = "12x4"
        XCTAssertThrowsError(try t.library.edit(id, bad))
        XCTAssertThrowsError(try t.library.renameCategory("Libros", to: "Otra"))
        let c = try t.library.createCategory("Física teórica")
        XCTAssertThrowsError(try t.library.createCategory("fisica  TEORICA"))
        try t.library.apply(bookIds: [id], category: c.id)
        XCTAssertEqual(try t.library.deleteCategory(c.id).moved, 1)
        XCTAssertThrowsError(try t.library.renameTag("Física", to: "mecanica", merge: false))
        _ = try t.library.renameTag("Física", to: "mecanica", merge: true)
        XCTAssertEqual(try t.library.requireBook(id).tags, ["Mecánica"])
        XCTAssertEqual(try BookRef.resolve(t.library, String(id.prefix(5))).id, id)
        XCTAssertThrowsError(try BookRef.resolve(t.library, "ana paz"))
        XCTAssertThrowsError(try BookRef.resolve(t.library, "dos"))
        XCTAssertEqual(try BookRef.resolve(t.library, id).id, id)
        XCTAssertThrowsError(try BookRef.resolve(t.library, "zzz")) { XCTAssertEqual(($0 as? LibretaError)?.code, .notFound) }
        let removed = try t.library.remove(id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: t.library.location.bookURL(fileName: removed.fileName).path))
    }

    func testIndexerClaims() throws {
        let t = try TempLibrary()
        let a = try t.write("a.pdf", Fixtures.pdf(pages: Fixtures.textPages(60)))
        let r = try t.add([a], index: false)
        let id = r[0].book!.id
        let one = Indexer(library: t.library, owner: "one"), two = Indexer(library: t.library, owner: "two")
        XCTAssertTrue(try one.claim(id))
        XCTAssertFalse(try two.claim(id))
        XCTAssertNil(try two.claimNext())
        // A cancelled run keeps its progress and releases the claim.
        var batches = 0
        try one.index(id, progress: { _, _ in batches += 1 }, isCancelled: { batches >= 1 })
        let mid = try t.library.requireBook(id)
        XCTAssertEqual(mid.textState, .pending); XCTAssertEqual(mid.textUnitsDone, 25)
        XCTAssertEqual(try two.runAll(), [id])
        XCTAssertEqual(try t.library.requireBook(id).textState, .done)
        XCTAssertEqual(try t.library.db.scalarInt("SELECT COUNT(*) FROM page_text WHERE book_id = ?", [id]), 60)
    }

    func testArchiveRoundTripIsDeterministic() throws {
        let t = try TempLibrary()
        let a = try t.write("a.pdf", Fixtures.pdf(pages: Fixtures.textPages(3), title: "Uno", author: "Ana Paz"))
        let r = try t.add([a])
        let id = r[0].book!.id
        try t.library.db.run("INSERT INTO bookmarks (id, book_id, locator_json, position, name, created_at, updated_at) VALUES ('bmbmbmbmbmbmbmbm', ?, '{\"kind\":\"pdf\",\"page\":2,\"y\":0}', 2, 'aquí', 5, 5)", [id])
        _ = try t.library.edit(id, { var e = BookEdit(); e.addTags = ["Agua"]; return e }())
        let x1 = t.root.appendingPathComponent("1.lecturas"), x2 = t.root.appendingPathComponent("2.lecturas"), x3 = t.root.appendingPathComponent("3.lecturas")
        try LecturasArchive.export(t.library, bookId: id, to: x1)
        try LecturasArchive.export(t.library, bookId: id, to: x2)
        XCTAssertEqual(try Data(contentsOf: x1), try Data(contentsOf: x2))
        XCTAssertThrowsError(try LecturasArchive.importArchive(t.library, from: x1)) { XCTAssertEqual(($0 as? LibretaError)?.code, .conflict) }
        XCTAssertEqual(try LecturasArchive.importArchive(t.library, from: x1, merge: true).outcome, .merged)
        let t2 = try TempLibrary()
        let imported = try LecturasArchive.importArchive(t2.library, from: x1)
        XCTAssertEqual(imported.book.id, id)
        XCTAssertEqual(imported.book.tags, ["Agua"])
        XCTAssertEqual(try t2.library.bookmarks(bookId: id).map(\.name), ["aquí"])
        try LecturasArchive.export(t2.library, bookId: id, to: x3)
        XCTAssertEqual(try Data(contentsOf: x1), try Data(contentsOf: x3))
    }

    func testCoverOverrides() throws {
        let t = try TempLibrary()
        let a = try t.write("a.pdf", Fixtures.pdf(pages: Fixtures.textPages(3), title: "Uno", author: "Ana Paz"))
        let id = try t.add([a], index: false)[0].book!.id
        XCTAssertThrowsError(try t.library.setCover(id, CoverChange(generated: false)))
        var b = try t.library.setCover(id, CoverChange(color: "granate", showAuthor: false))
        XCTAssertEqual(b.coverColor, "#8E2C3E"); XCTAssertFalse(b.cover.showAuthor)
        XCTAssertNil(try t.library.coverLayout(id).author)
        b = try t.library.setCover(id, fromPage: 2)
        XCTAssertEqual(b.cover.mode, .book); XCTAssertEqual(b.cover.page, 2)
        b = try t.library.setCover(id, CoverChange(generated: true))
        XCTAssertEqual(b.coverColor, "#8E2C3E")
        b = try t.library.setCover(id, CoverChange(generated: false))
        XCTAssertEqual(b.cover.source, .pdfPage)
        XCTAssertThrowsError(try t.library.setCover(id, CoverChange(color: "fucsia")))
    }
}
