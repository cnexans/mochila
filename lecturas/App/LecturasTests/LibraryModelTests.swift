import XCTest
@_spi(Lecturas) import LibretaCore
import LecturasCore

/// The library screen's model: loading (CA1, CA22), filters and chips (CA2), sort, Focus, search (CA3), the ficha
/// (CA18, CA19), undoable deletion (CA26), and parity with the CLI's core calls (CA12).
@MainActor
final class LibraryModelTests: XCTestCase {
    var t: TestApp!

    override func setUp() async throws {
        t = try TestApp()
    }

    override func tearDown() async throws {
        t.app.libraryModel.stopWatching()
        t = nil
    }

    // MARK: CA1, CA22 — loading through the app's batch

    func test_CA1_batchLoadsCopiesAndSkipsDuplicates() throws {
        var urls: [URL] = []
        for i in 1...6 {
            urls.append(try t.write("libro-\(i).pdf", Fixtures.pdf(pages: Fixtures.textPages(3 + i), title: "Libro \(i)", author: "Autora \(i)")))
        }
        let epub = t.inputs.appendingPathComponent("novela.epub")
        try Fixtures.epub(at: epub, title: "Novela de prueba", author: "Ana Pérez", chapters: ["Uno dos tres.", "Cuatro cinco."])
        urls.append(epub)
        let dup = try t.write("copia.pdf", try Data(contentsOf: urls[0]))
        urls.append(dup)
        let junk = try t.write("notas.txt", Data("hola".utf8))
        urls.append(junk)
        let before = try urls.map { (try Data(contentsOf: $0), try FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date) }

        let model = t.app.libraryModel
        model.load(urls)
        let batch = try XCTUnwrap(model.importBatch)
        waitUntil("the batch finishes", timeout: 60) { batch.finished }

        XCTAssertEqual(batch.rows.count, urls.count)
        let statuses = batch.rows.map { $0.status }
        XCTAssertEqual(statuses.filter { $0 == .added }.count, 7)
        XCTAssertEqual(statuses.filter { $0 == .skipped }.count, 1)
        XCTAssertEqual(statuses.filter { $0 == .rejected }.count, 1)
        XCTAssertTrue(batch.rows.first { $0.name == "copia.pdf" }?.label.hasPrefix("Omitido · ya está: Libro 1") == true)
        XCTAssertTrue(batch.header.contains("7 cargados"), batch.header)
        // The ficha walk starts with the new books (step 7).
        XCTAssertEqual(model.ficha?.bookIds.count, 7)
        XCTAssertEqual(model.ficha?.afterImport, true)
        // Originals intact: same bytes and modification date.
        for (u, (data, date)) in zip(urls, before) {
            XCTAssertEqual(try Data(contentsOf: u), data, u.lastPathComponent)
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: u.path)[.modificationDate] as? Date, date)
        }
        // Each book has a title, author, pages and a copy named «Autor - Título».
        XCTAssertEqual(model.allBooks.count, 7)
        for b in model.allBooks {
            XCTAssertFalse(b.title.isEmpty)
            XCTAssertFalse(b.author.isEmpty)
            XCTAssertGreaterThan(b.pageCount, 0)
            XCTAssertTrue(FileManager.default.fileExists(atPath: t.library.location.bookURL(fileName: b.fileName).path))
        }
        XCTAssertNotNil(model.allBooks.first { $0.fileName == "Autora 3 - Libro 3.pdf" })
    }

    func test_CA22_cancelLeavesNoHalfCopiedBooks() throws {
        var urls: [URL] = []
        for i in 1...12 { urls.append(try t.write("c\(i).pdf", Fixtures.pdf(pages: Fixtures.textPages(40), title: "Cancelado \(i)", author: "X"))) }
        let model = t.app.libraryModel
        model.load(urls)
        let batch = try XCTUnwrap(model.importBatch)
        batch.cancel()
        waitUntil("the batch finishes", timeout: 60) { batch.finished }
        XCTAssertEqual(batch.title, "Carga cancelada")
        let added = batch.rows.filter { $0.status == .added }.count
        XCTAssertLessThan(added, 12)
        XCTAssertTrue(batch.rows.contains { $0.status == .cancelled })
        model.reload()
        XCTAssertEqual(model.allBooks.count, added)
        let files = try FileManager.default.contentsOfDirectory(atPath: t.library.location.booksURL.path)
        XCTAssertEqual(files.filter { $0.hasSuffix(".pdf") }.count, added, "no file without its row")
        XCTAssertEqual(try t.library.check().filter { $0.kind != "pending-deletion" }, [])
    }

    // MARK: CA2 — filters and chips

    func test_CA2_filtersCombineCategoriesLengthsAndTags() throws {
        let short = try t.addPDF("a.pdf", title: "Apunte corto", author: "Ana", pages: 5, index: false)
        let medium = try t.addPDF("b.pdf", title: "Libro medio", author: "Beto", pages: 120, index: false)
        let long = try t.addPDF("c.pdf", title: "Tratado largo", author: "Carla", pages: 320, index: false)
        let lib = t.library
        _ = try lib.edit(short.id, BookEdit(category: "papers", addTags: ["Física II", "Juegos de rol"]))
        _ = try lib.edit(medium.id, BookEdit(category: "guias-teoricas", addTags: ["Física II"]))
        _ = try lib.edit(long.id, BookEdit(category: "guias-practicas", addTags: ["juegos de ROL"]))
        let m = t.app.libraryModel
        m.reload()

        XCTAssertEqual(Set(m.books.map(\.id)), [short.id, medium.id, long.id])
        // «Guías» toggles both guide categories.
        let guides = try XCTUnwrap(m.categoryChips.first { $0.name == "Guías" })
        XCTAssertEqual(guides.count, 2)
        m.toggle(guides)
        XCTAssertEqual(Set(m.books.map(\.id)), [medium.id, long.id])
        // Lengths OR, combined with categories by AND.
        m.toggle(.largo)
        XCTAssertEqual(m.books.map(\.id), [long.id])
        m.toggle(.medio)
        XCTAssertEqual(Set(m.books.map(\.id)), [medium.id, long.id])
        m.clearFilters()
        // Tags AND, matched by key («juegos de ROL» = «Juegos de rol»).
        m.toggleTag("JUEGOS DE ROL")
        XCTAssertEqual(Set(m.books.map(\.id)), [short.id, long.id])
        m.toggleTag("física ii")
        XCTAssertEqual(m.books.map(\.id), [short.id])
        m.toggleTag("Juegos de rol")
        XCTAssertEqual(Set(m.books.map(\.id)), [short.id, medium.id])
        XCTAssertTrue(m.hasFilters)
        m.clearFilters()
        XCTAssertFalse(m.hasFilters)
        // The chip of a category without books is hidden; built-ins with books show their count.
        XCTAssertNil(m.categoryChips.first { $0.name == "Novelas" })
        XCTAssertEqual(m.categoryChips.first { $0.name == "Papers" }?.count, 1)
        XCTAssertEqual(m.documentTypes.map(\.category.name), ["Libros", "Papers", "Guías"])
        _ = try lib.edit(short.id, BookEdit(category: "apuntes"))
        m.reload()
        XCTAssertEqual(m.categoryChips.map(\.name), ["Guías"])
        XCTAssertEqual(m.categoryChips.first?.count, 3)
    }

    func test_sortAndReverseAreRemembered() throws {
        _ = try t.addPDF("a.pdf", title: "Zeta", author: "Ana", pages: 50, index: false)
        _ = try t.addPDF("b.pdf", title: "Alfa", author: "Zoe", pages: 10, index: false)
        let m = t.app.libraryModel
        m.sort = .titulo
        XCTAssertEqual(m.books.map(\.title), ["Alfa", "Zeta"])
        m.reverse = true
        XCTAssertEqual(m.books.map(\.title), ["Zeta", "Alfa"])
        m.sort = .paginas
        m.reverse = false
        XCTAssertEqual(m.books.map(\.title), ["Alfa", "Zeta"])
        XCTAssertEqual(UserDefaults.standard.string(forKey: "library.sort"), BookSort.paginas.rawValue)
        let again = try LibraryModel(library: t.library)
        XCTAssertEqual(again.sort, .paginas)
    }

    func test_focusNavigationClampsAndIsRemembered() throws {
        for i in 1...4 { _ = try t.addPDF("f\(i).pdf", title: "Libro \(i)", author: "A", pages: 2, index: false) }
        let m = t.app.libraryModel
        m.sort = .titulo
        m.focus(index: 0)
        m.focusPrevious()
        XCTAssertEqual(m.focusIndex, 0)
        m.focusNext(); m.focusNext()
        XCTAssertEqual(m.focusedBook?.title, "Libro 3")
        m.focus(index: 99)
        XCTAssertEqual(m.focusIndex, 3)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "library.focused"), m.focusedId)
    }

    // MARK: CA3 — search

    func test_CA3_searchFindsThePhraseOnItsPage() throws {
        let book = try t.addPDF("faro.pdf", title: "Manual del faro", author: "Rita", pages: 400,
                                extra: [312: "el guardián encendió la linterna sumergida"])
        _ = try t.addPDF("otro.pdf", title: "Otro libro", author: "Rita", pages: 20)
        let m = t.app.libraryModel
        m.query = "\"linterna sumergida\""
        waitUntil("search results") { m.results != nil && !m.searching }
        let r = try XCTUnwrap(m.results)
        let first = try XCTUnwrap(r.text.first)
        XCTAssertEqual(first.bookId, book.id)
        XCTAssertEqual(first.unit, 312)
        XCTAssertTrue(first.text.contains("linterna sumergida"), first.text)
        // Opening the hit puts the reader on page 312 with the in-book search primed (CA3).
        t.app.openReader(book.id, at: .pdf(page: first.unit, y: nil), search: m.query)
        let reader = try XCTUnwrap(t.app.reader)
        XCTAssertEqual(reader.page, 312)
        waitUntil("in-book hits") { !reader.hits.isEmpty && !reader.searching }
        XCTAssertEqual(reader.hits.first?.unit, 312)
        XCTAssertEqual(reader.currentHit, 0)
        XCTAssertFalse(reader.hits(on: 312).isEmpty)
        // Metadata first: the title matches.
        m.query = "faro"
        waitUntil("metadata results") { m.results?.metadata.first?.book.id == book.id && !m.searching }
    }

    func test_shortQuerySearchesOnlyMetadata() throws {
        _ = try t.addPDF("a.pdf", title: "Óp art y color", author: "Bo", pages: 3)
        _ = try t.addPDF("b.pdf", title: "Óptica", author: "Bo", pages: 3)
        let m = t.app.libraryModel
        m.query = "op"
        waitUntil("results") { m.results != nil && !m.searching }
        XCTAssertEqual(m.results?.shortQuery, true)
        XCTAssertEqual(m.results?.metadata.map(\.book.title), ["Óp art y color"], "terms of 1–2 letters are exact tokens (D15)")
        XCTAssertTrue(m.results?.text.isEmpty ?? false)
    }

    // MARK: Ficha (CA18, CA19)

    func test_CA19_fichaEditRenamesTheStoredFile() throws {
        let b = try t.addPDF("x.pdf", title: "Titulo viejo", author: "Ana Gómez", pages: 3, index: false)
        let original = t.inputs.appendingPathComponent("x.pdf")
        let originalBytes = try Data(contentsOf: original)
        let f = FichaModel(library: t.library, book: b)
        f.title = "Circuitos eléctricos"
        f.year = "2015"
        XCTAssertEqual(f.saveAsName, "Ana Gómez - Circuitos eléctricos (2015).pdf")
        XCTAssertTrue(f.save())
        XCTAssertEqual(f.book.fileName, "Ana Gómez - Circuitos eléctricos (2015).pdf")
        XCTAssertTrue(FileManager.default.fileExists(atPath: t.library.location.bookURL(fileName: f.book.fileName).path))
        XCTAssertEqual(try Data(contentsOf: original), originalBytes)
        // A second book with the same metadata gets « (1)».
        let c = try t.addPDF("y.pdf", title: "Otro", author: "Ana Gómez", pages: 4, index: false)
        let g = FichaModel(library: t.library, book: c)
        g.title = "Circuitos eléctricos"; g.year = "2015"
        XCTAssertTrue(g.save())
        XCTAssertEqual(g.book.fileName, "Ana Gómez - Circuitos eléctricos (2015) (1).pdf")
    }

    func test_fichaValidationAndISBNWarning() throws {
        let b = try t.addPDF("x.pdf", title: "Libro", author: "A", pages: 2, index: false)
        let f = FichaModel(library: t.library, book: b)
        f.year = "dos mil"
        XCTAssertFalse(f.save())
        XCTAssertEqual(f.error, "El año tiene que ser un número entre 1000 y 2999")
        f.year = "1999"
        f.isbn = "978-0-00-000000-1"
        XCTAssertTrue(f.save())
        XCTAssertEqual(f.warning, "El ISBN no parece válido")
    }

    func test_CA18_tagAutocompleteReusesTheExistingSpelling() throws {
        let a = try t.addPDF("a.pdf", title: "A", author: "A", pages: 2, index: false)
        let b = try t.addPDF("b.pdf", title: "B", author: "B", pages: 2, index: false)
        _ = try t.library.edit(a.id, BookEdit(addTags: ["Juegos de rol"]))
        let f = FichaModel(library: t.library, book: b)
        f.tagInput = "jueg"
        XCTAssertEqual(f.suggestions.map(\.tag.name), ["Juegos de rol"])
        XCTAssertFalse(f.canCreateTyped)
        f.tagInput = "juegos de ROL, Física II"
        f.commitTag()
        XCTAssertEqual(f.tags, ["Juegos de rol", "Física II"])
        XCTAssertTrue(f.save())
        XCTAssertEqual(try t.library.tags().map(\.tag.name).sorted(), ["Física II", "Juegos de rol"])
        f.tagInput = "Parc"
        XCTAssertTrue(f.canCreateTyped)
    }

    // MARK: CA26 — delete and undo

    func test_CA26_deleteThenUndoRestoresEverything() throws {
        let b = try t.addPDF("d.pdf", title: "Para borrar", author: "A", pages: 3)
        _ = try Annotations.addHighlight(t.library, bookId: b.id, page: 1, text: "Pagina 1")
        let m = t.app.libraryModel
        m.delete([b.id])
        XCTAssertEqual(m.banner?.text, "Libro eliminado")
        XCTAssertTrue(m.allBooks.isEmpty)
        m.performBannerAction()
        XCTAssertEqual(m.allBooks.map(\.id), [b.id])
        XCTAssertEqual(try t.library.highlights(bookId: b.id).count, 1)
    }

    func test_CA26_deleteThenBannerClosesPurgesTheBook() throws {
        let b = try t.addPDF("d.pdf", title: "Para borrar", author: "A", pages: 3)
        let file = t.library.location.bookURL(fileName: b.fileName)
        _ = try NotesNotebook.createSheet(t.library, bookId: b.id, reference: .pdf(page: 1, pageLabels: nil), paper: .rayado,
                                          text: "nota")
        let m = t.app.libraryModel
        m.delete([b.id])
        m.dismissBanner()
        waitUntil("purge") { !FileManager.default.fileExists(atPath: file.path) }
        XCTAssertNil(try t.library.book(id: b.id))
        let notebookId = NotesNotebook.notebookId(bookSHA256: b.sha256)
        // The notebook goes right after the file (same worker pass).
        waitUntil("notebook purged") { (try? self.t.library.notesStore().notebook(notebookId)) ?? nil == nil }
    }

    // MARK: CA12 — the app's action and the CLI's core call see the same library

    func test_CA12_appEditIsWhatTheCLIReads() throws {
        let b = try t.addPDF("p.pdf", title: "Paridad", author: "Ana", pages: 2, index: false)
        let m = t.app.libraryModel
        try m.edit(b.id, BookEdit(category: "papers", addTags: ["Lógica"]))
        // The CLI opens its own connection on the same home.
        let cli = try Library(location: t.library.location, maintenance: false)
        let seen = try XCTUnwrap(try BookRef.resolve(cli, "Paridad"))
        XCTAssertEqual(seen.category.builtin, "papers")
        XCTAssertEqual(seen.tags, ["Lógica"])
        // And a CLI-side change shows up after the poll.
        _ = try cli.edit(b.id, BookEdit(title: "Paridad editada"))
        let now = ContinuousClock.now
        m.noteFocusMotion(now: now)
        m.pollChanges(now: now + .milliseconds(100))
        XCTAssertEqual(m.book(b.id)?.title, "Paridad")
        m.pollChanges(now: now + .seconds(1))
        XCTAssertEqual(m.book(b.id)?.title, "Paridad editada")
    }

    func test_continueReadingListsOpenedUnfinishedBooks() throws {
        let a = try t.addPDF("a.pdf", title: "Abierto", author: "A", pages: 30, index: false)
        _ = try t.addPDF("b.pdf", title: "Nunca abierto", author: "B", pages: 30, index: false)
        let r = try t.open(a, at: .pdf(page: 7, y: nil))
        r.saveProgressNow()
        t.app.closeReader()
        let m = t.app.libraryModel
        XCTAssertEqual(m.continueReading.map(\.id), [a.id])
        XCTAssertEqual(m.continueReading.first?.progress?.page, 7)
    }

    // MARK: Estante (docs/SPEC.md «Library UI» Estante)

    func test_shelfSectionsPutReadingFirstThenOneSectionPerType() throws {
        let reading = try t.addPDF("a.pdf", title: "En curso", author: "Ana Paz", pages: 30, index: false)
        let book = try t.addPDF("b.pdf", title: "Manual", author: "Leo Sosa", pages: 40, index: false)
        let paper = try t.addPDF("c.pdf", title: "Artículo", author: "Eva Luna", pages: 12, index: false)
        _ = try t.library.edit(paper.id, BookEdit(category: "papers"))
        let r = try t.open(reading, at: .pdf(page: 7, y: nil))
        r.saveProgressNow()
        t.app.closeReader()
        let m = t.app.libraryModel
        m.reload()
        let sections = m.shelfSections
        XCTAssertEqual(sections.map(\.title), ["Leyendo", "Libros", "Papers"])
        XCTAssertEqual(sections.map(\.featured), [true, false, false])
        // A book being read stands on «Leyendo» only.
        XCTAssertEqual(sections.map { $0.books.map(\.id) }, [[reading.id], [book.id], [paper.id]])

        let rows = m.shelfRows(width: 900)
        XCTAssertEqual(rows.map(\.label), ["LEYENDO · 1", "LIBROS · 1", "PAPERS · 1"])
        XCTAssertEqual(rows.flatMap { $0.entries.map(\.id) }, [reading.id, book.id, paper.id])
        XCTAssertEqual(m.shelfOrder, [[reading.id], [book.id], [paper.id]])

        // The filters apply to every section, «Leyendo» included.
        m.toggle(try XCTUnwrap(m.categoryChips.first { $0.name == "Papers" }))
        XCTAssertEqual(m.shelfSections.map(\.title), ["Papers"])
        XCTAssertEqual(m.shelfRows(width: 900).flatMap { $0.entries.map(\.id) }, [paper.id])
    }

    func test_shelfViewIsRememberedAndRestoredAfterTheGallery() throws {
        _ = try t.addPDF("a.pdf", title: "Uno", author: "A", pages: 3, index: false)
        let m = t.app.libraryModel
        m.reload()
        m.setViewMode(.shelf)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "library.viewMode"), "shelf")
        m.openGallery()
        XCTAssertEqual(m.viewMode, .topics)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "library.viewMode"), "shelf")
        let type = try XCTUnwrap(m.galleryType)
        m.showTopics(["Sin categoría"], in: type)
        XCTAssertEqual(m.viewMode, .shelf)
        let reopened = try AppModel(library: t.library, services: t.services, launcher: t.launcher).libraryModel
        XCTAssertEqual(reopened.viewMode, .shelf)
        reopened.stopWatching()
    }

    func test_shelfNeighbourWalksReadingOrderAndRows() {
        let rows = [["a", "b", "c"], [], ["d"], ["e", "f"]]
        typealias M = LibraryModel
        XCTAssertEqual(M.shelfNeighbour(rows: rows, from: nil, dx: 1, dy: 0), "a")
        XCTAssertEqual(M.shelfNeighbour(rows: rows, from: "zz", dx: 0, dy: 1), "a")
        XCTAssertEqual(M.shelfNeighbour(rows: rows, from: "c", dx: 1, dy: 0), "d")
        XCTAssertEqual(M.shelfNeighbour(rows: rows, from: "d", dx: -1, dy: 0), "c")
        XCTAssertEqual(M.shelfNeighbour(rows: rows, from: "a", dx: -1, dy: 0), "a")
        XCTAssertEqual(M.shelfNeighbour(rows: rows, from: "f", dx: 1, dy: 0), "f")
        XCTAssertEqual(M.shelfNeighbour(rows: rows, from: "c", dx: 0, dy: 1), "d")
        XCTAssertEqual(M.shelfNeighbour(rows: rows, from: "d", dx: 0, dy: 1), "e")
        XCTAssertEqual(M.shelfNeighbour(rows: rows, from: "f", dx: 0, dy: -1), "d")
        XCTAssertEqual(M.shelfNeighbour(rows: rows, from: "b", dx: 0, dy: -1), "b")
        XCTAssertNil(M.shelfNeighbour(rows: [[]], from: "a", dx: 1, dy: 0))
    }

    func test_shelfCardFollowsTheSelectionAndClosesWithItsBook() throws {
        let a = try t.addPDF("a.pdf", title: "Alfa", author: "A", pages: 3, index: false)
        let b = try t.addPDF("b.pdf", title: "Beta", author: "B", pages: 3, index: false)
        let m = t.app.libraryModel
        m.reload()
        m.setViewMode(.shelf)
        let order = m.shelfRows(width: 900).flatMap { $0.entries.map(\.id) }
        XCTAssertEqual(Set(order), [a.id, b.id])
        m.openShelfCard(order[0])
        XCTAssertEqual(m.shelfCard, order[0])
        XCTAssertEqual(m.focusedBook?.id, order[0])
        m.shelfMove(dx: 1)
        XCTAssertEqual(m.shelfCard, order[1])
        m.shelfMove(dx: 1)
        XCTAssertEqual(m.shelfCard, order[1])
        // Deleting the book closes its card; leaving the shelf closes any card.
        m.delete([order[1]])
        XCTAssertNil(m.shelfCard)
        m.openShelfCard(order[0])
        m.setViewMode(.grid)
        XCTAssertNil(m.shelfCard)
        // Without a card the arrows only move the selection.
        m.setViewMode(.shelf)
        _ = m.shelfRows(width: 900)
        m.shelfMove(dx: -1)
        XCTAssertNil(m.shelfCard)
        XCTAssertEqual(m.focusedBook?.id, order[0])
        // Opening the reader closes the card.
        m.openShelfCard(order[0])
        _ = try t.open(try XCTUnwrap(m.book(order[0])))
        XCTAssertNil(m.shelfCard)
        t.app.closeReader()
    }

    func test_shelfSpineShowsTheFirstAuthorsSurname() {
        XCTAssertEqual(ShelfBookView.surname("Gabriel García Márquez"), "Márquez")
        XCTAssertEqual(ShelfBookView.surname("Ana Paz; Leo Sosa"), "Paz")
        XCTAssertEqual(ShelfBookView.surname(""), "")
    }
}

extension LibraryModelTests {
    func testFocusTracksLongDragsAndBoundsFlicksAndEdges() {
        XCTAssertEqual(FocusCarousel.dragOffset(-7.2, focus: 0, count: 291), -7.2)
        XCTAssertLessThan(FocusCarousel.dragOffset(12, focus: 0, count: 291), 0.25)
        XCTAssertGreaterThan(FocusCarousel.dragOffset(-12, focus: 290, count: 291), -0.25)
        XCTAssertEqual(FocusCarousel.snapSteps(actual: -0.2, predicted: -20), -1)
        XCTAssertEqual(FocusCarousel.snapSteps(actual: 6.1, predicted: 20), 7)
        XCTAssertEqual(FocusCarousel.snapSteps(actual: 0.1, predicted: 0.12), 0)
    }
}

#if DEBUG
extension LibraryModelTests {
    func testBridgeOnlyCorrectsSelectedGuidesOnce() throws {
        let a = try t.addPDF("a.pdf", title: "A", author: "Autor", pages: 2, index: false)
        let b = try t.addPDF("b.pdf", title: "B", author: "Autor", pages: 3, index: false)
        let lib = t.library
        _ = try lib.edit(a.id, BookEdit(category: "guias-practicas"))
        _ = try lib.edit(b.id, BookEdit(category: "papers"))
        let hashes = [a.sha256, b.sha256, a.sha256]
        XCTAssertEqual(try LibraryModel.correctStagedGuides(hashes, in: lib), 1)
        XCTAssertEqual(try LibraryModel.correctStagedGuides(hashes, in: lib), 0)
        XCTAssertEqual(try lib.book(id: a.id)?.category.builtin, "libros")
        XCTAssertEqual(try lib.book(id: b.id)?.category.builtin, "papers")
    }
}
#endif

extension LibraryModelTests {
    func testGuidesAreIndependentOfOldPreferences() throws {
        let lib = t.library
        let a = try t.addPDF("part.pdf", title: "Fragmento", author: "Ana", pages: 2, index: false)
        let b = try t.addPDF("whole.pdf", title: "Compilación", author: "Ana", pages: 3, index: false)
        for item in [a, b] { _ = try lib.edit(item.id, BookEdit(category: "guias-practicas")) }
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        defaults.set([b.sha256: [a.sha256]], forKey: "library.guideGroups")
        let model = try LibraryModel(library: lib, defaults: defaults)
        XCTAssertEqual(model.books.count, 2)
        XCTAssertEqual(model.categoryChips.first { $0.id == "guias" }?.count, 2)
        #if DEBUG
        let file = lib.location.root.appendingPathComponent("debug-exclusions.json")
        try JSONEncoder().encode([a.id]).write(to: file)
        let local = try LibraryModel(library: lib, defaults: defaults)
        XCTAssertEqual(local.books.map(\.id), [b.id])
        XCTAssertTrue(try Search.run(lib, query: "Fragmento", filter: local.filter).metadata.isEmpty)
        XCTAssertEqual(try lib.books().count, 2)
        #endif
        _ = try lib.remove(b.id)
        model.reload()
        XCTAssertEqual(model.books.map(\.id), [a.id])
    }
}

extension LibraryModelTests {
    func testLargeSubjectIndexPrioritizesSelectionAndFindsWordsInAnyOrder() {
        var counts = Dictionary(uniqueKeysWithValues: (1...500).map { ("Tema \($0)", $0) })
        counts["Física de partículas"] = 17
        let index = SubjectIndex(counts: counts, selected: ["Tema 500"])
        XCTAssertEqual(index.matches("").first, "Tema 500")
        XCTAssertEqual(index.matches("  parti FIS  "), ["Física de partículas"])
        XCTAssertEqual(index.matches("tema").count, 500)
        XCTAssertTrue(index.matches("inexistente").isEmpty)
    }

    func testTopicReviewExplainsWhatWillBeApplied() {
        var draft = TopicDraft()
        draft.suggestions = ["existing": "A", "weak": "B", "ready": "B"]
        draft.grouped = ["A": "A", "B": "B"]
        draft.names = ["A": "Redes", "B": "Física"]
        draft.initial = ["existing"]
        draft.uncertain = ["weak"]
        draft.skipped = ["existing", "weak"]
        XCTAssertEqual(draft.status("existing"), "Ya asignada")
        XCTAssertEqual(draft.status("weak"), "Por revisar · sin aplicar")
        XCTAssertEqual(draft.selected, ["ready": "B"])
        draft.include("weak", true)
        draft.include("ready", false)
        XCTAssertEqual(draft.status("weak"), "Se aplicará")
        XCTAssertEqual(draft.status("ready"), "Se omite")
        XCTAssertEqual(draft.selected, ["weak": "B"])
        draft.names["B"] = " "
        XCTAssertTrue(draft.selected.isEmpty)
        XCTAssertFalse(draft.hasName("weak"))
    }

    func testManualSubjectPersistsWithoutChangingTypeOrOtherAssignments() throws {
        let a = try t.addPDF("manual.pdf", title: "Manual", author: "Ana", pages: 2, index: false)
        let b = try t.addPDF("other.pdf", title: "Otro", author: "Leo", pages: 3, index: false)
        let prefs = UserDefaults(suiteName: UUID().uuidString)!
        let model = try LibraryModel(library: t.library, defaults: prefs)
        model.applySubjects([b.sha256: "Física"])
        model.assignSubject("  física ", to: a)
        XCTAssertEqual(model.subjectBooks["Física"], [a.id, b.id])
        model.assignSubject("Óptica", to: a)
        let reopened = try LibraryModel(library: t.library, defaults: prefs)
        XCTAssertEqual(reopened.subject(for: a), "Óptica")
        XCTAssertEqual(try t.library.requireBook(a.id).category.id, a.category.id)
        reopened.assignSubject(nil, to: a)
        XCTAssertEqual(reopened.subjectBooks["Sin categoría"], [a.id])
        XCTAssertEqual(reopened.subject(for: b), "Física")
    }

    func testGalleryScopesIdenticalTopicNamesByType() throws {
        let book = try t.addPDF("a.pdf", title: "Manual", author: "Ana", pages: 2, index: false)
        let paper = try t.addPDF("b.pdf", title: "Artículo", author: "Leo", pages: 3, index: false)
        _ = try t.library.edit(paper.id, BookEdit(category: "papers"))
        let m = t.app.libraryModel
        m.reload()
        m.applySubjects([book.sha256: "Redes", paper.sha256: "Redes"])
        let papers = try XCTUnwrap(m.categoryChips.first { $0.name == "Papers" })
        m.setViewMode(.focus)
        m.cycleView()
        XCTAssertEqual(m.viewMode, .grid)
        m.cycleView()
        XCTAssertEqual(m.viewMode, .topics)
        XCTAssertEqual(m.galleryGroups(for: try XCTUnwrap(m.galleryType))["Redes"]?.count, 2)
        m.cycleView()
        XCTAssertEqual(m.viewMode, .shelf)
        m.cycleView()
        XCTAssertEqual(m.viewMode, .focus)
        XCTAssertEqual(m.galleryGroups(for: papers)["Redes"]?.map(\.id), [paper.id])
        m.showTopics(["Redes"], in: papers)
        XCTAssertEqual(m.books.map(\.id), [paper.id])
        m.openGallery()
        XCTAssertEqual(m.viewMode, .topics)
        XCTAssertEqual(m.galleryType, papers)
        m.toggle(try XCTUnwrap(m.categoryChips.first { $0.name == "Libros" }))
        XCTAssertTrue(m.selectedSubjects.isEmpty)
        XCTAssertEqual(m.books.map(\.id), [book.id])
    }

    func testSubjectSelectionCombinesWithDocumentTypesAndTags() throws {
        let lib = t.library
        let a = try t.addPDF("a.pdf", title: "Curso", author: "Ana", pages: 2, index: false)
        let b = try t.addPDF("b.pdf", title: "Rol", author: "Luis", pages: 3, index: false)
        _ = try lib.edit(a.id, BookEdit(category: "papers", addTags: ["Matemáticas", "Redes"]))
        _ = try lib.edit(b.id, BookEdit(category: "libros", addTags: ["Juegos", "Dungeons & Dragons"]))
        let m = t.app.libraryModel
        m.reload()
        XCTAssertEqual(m.subjectBooks["Sin categoría"], [a.id, b.id])
        m.applySubjects([a.sha256: "Matemáticas", b.sha256: "Juegos de rol"])
        XCTAssertEqual(m.availableSubjectCounts, ["Juegos de rol": 1, "Matemáticas": 1])
        m.selectedSubjects = ["Matemáticas"]
        XCTAssertEqual(m.books.map(\.id), [a.id])
        XCTAssertTrue(try Search.run(lib, query: "Rol", filter: m.filter).metadata.isEmpty)
        m.selectedSubjects.insert("Juegos de rol")
        XCTAssertEqual(m.books.count, 2)
        m.toggleTag("Redes")
        XCTAssertEqual(m.books.map(\.id), [a.id])
        m.selectedCategories = [try XCTUnwrap(lib.book(id: b.id)).category.id]
        XCTAssertEqual(m.availableSubjectCounts, ["Juegos de rol": 1])
        XCTAssertTrue(m.books.isEmpty)
        m.clearFilters()
        XCTAssertEqual(m.books.count, 2)
        XCTAssertFalse(m.hasFilters)
    }
}

#if DEBUG
extension LibraryModelTests {
    func testRemovalRequiresEveryHashToMatch() throws {
        let a = try t.addPDF("a.pdf", title: "A", author: "Autor", pages: 2, index: false)
        let b = try t.addPDF("b.pdf", title: "B", author: "Autor", pages: 3, index: false)
        XCTAssertThrowsError(try LibraryModel.removeStaged([a.id: a.sha256, b.id: a.sha256], in: t.library))
        XCTAssertEqual(try t.library.books().count, 2)
        XCTAssertEqual(try LibraryModel.removeStaged([a.id: a.sha256], in: t.library), 1)
        XCTAssertEqual(try t.library.books().map(\.id), [b.id])
    }
}
#endif

extension LibraryModelTests {
    func testIndexReviewAndSaveSubject() async throws {
        let book = try t.addPDF("a.pdf", title: "Álgebra", author: "Autor", pages: 2,
                                extra: [1: "Machine learning and neural networks"], index: false)
        let scanner = try SubjectScanner(source: t.library)
        let name = try await scanner.scan(book.id)
        XCTAssertEqual(name, "Informática")
        let prefs = UserDefaults(suiteName: UUID().uuidString)!
        let model = try LibraryModel(library: t.library, defaults: prefs)
        XCTAssertNil(model.subjectBooks["Informática"])
        model.applySubjects([book.sha256: try XCTUnwrap(name)])
        let reopened = try LibraryModel(library: t.library, defaults: prefs)
        XCTAssertEqual(reopened.subjectBooks["Informática"], [book.id])
        XCTAssertEqual(try t.library.requireBook(book.id).tags, book.tags)
    }
}

#if DEBUG
extension LibraryModelTests {
    func testRecoveryPreservesOwnedAndUnverifiedFiles() throws {
        let b = try t.addPDF("b.pdf", title: "B", author: "Autor", pages: 2, index: false)
        let lib = t.library
        let stray = lib.location.booksURL.appendingPathComponent("extra.pdf")
        try Data("sample".utf8).write(to: stray)
        let hash = Hashing.sha256("sample")
        XCTAssertThrowsError(try LibraryModel.recoverStaged(["books": [b.fileName: b.sha256]], in: lib))
        XCTAssertThrowsError(try LibraryModel.recoverStaged(["books": ["extra.pdf": b.sha256]], in: lib))
        XCTAssertEqual(try LibraryModel.recoverStaged(["books": ["extra.pdf": hash]], in: lib), 1)
        XCTAssertTrue(try lib.check(deep: true).isEmpty)
        let root = lib.location.root.appendingPathComponent("Recovered")
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects as? [URL]
        XCTAssertEqual(try Hashing.sha256(fileAt: XCTUnwrap(files?.first { $0.lastPathComponent == "extra.pdf" })), hash)
    }
}
#endif

extension LibraryModelTests {
    func testTopicFilterAfterReopeningAnUntaggedLibrary() async throws {
        let scanner = try SubjectScanner(source: t.library)
        var solar = Set<String>()
        for i in 0..<8 {
            let phrase = i < 4 ? "energía solar y energía solar" : "coral reefs and coral reefs"
            let book = try t.addPDF("sample-\(i).pdf", title: "", author: "", pages: 2,
                                    extra: [1: "\(phrase) \(i)"], index: false)
            if i < 4 { solar.insert(book.id) }
            _ = try await scanner.scan(book.id)
        }
        let proposals = await scanner.topics()
        let prefs = UserDefaults(suiteName: UUID().uuidString)!
        let model = try LibraryModel(library: t.library, defaults: prefs)
        XCTAssertNil(model.subjectBooks["Energía solar"])
        model.applySubjects(proposals)
        let reopened = try LibraryModel(library: t.library, defaults: prefs)
        reopened.selectedSubjects = ["Energía solar"]
        XCTAssertEqual(Set(reopened.books.map(\.id)), solar)
        XCTAssertEqual(reopened.subjectBooks["Coral reefs"]?.count, 4)
    }
}

extension LibraryModelTests {
    func testEditedTopicNameOnlyAppliesToConfirmedBooks() throws {
        let a = try t.addPDF("a.pdf", title: "", author: "", pages: 1)
        let b = try t.addPDF("b.pdf", title: "", author: "", pages: 2)
        let prefs = UserDefaults(suiteName: UUID().uuidString)!
        let model = try LibraryModel(library: t.library, defaults: prefs)
        model.applySubjects([a.sha256: "Coral reefs"], names: ["Coral reefs": "  Biología marina  ", "Other": "Otra"])
        let reopened = try LibraryModel(library: t.library, defaults: prefs)
        XCTAssertEqual(reopened.topicNames, ["Coral reefs": "Biología marina"])
        XCTAssertEqual(reopened.subjectBooks["Biología marina"], [a.id])
        XCTAssertFalse(reopened.subjectBooks["Biología marina"]!.contains(b.id))
        XCTAssertEqual(spanishTopicNames["coral reefs"], "Arrecifes de coral")
    }
}

extension LibraryModelTests {
    func testIndexProgressCoalescesRapidUpdatesAndPublishesLastBook() {
        var throttle = IndexProgressThrottle()
        let published = (1...317).filter { throttle.publish($0, total: 317, elapsed: .milliseconds($0 * 2)) }
        XCTAssertEqual(published, [125, 250, 317])
        var single = IndexProgressThrottle()
        XCTAssertTrue(single.publish(1, total: 1, elapsed: .zero))
    }
}
