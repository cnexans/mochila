import XCTest
@_spi(Lecturas) import LibretaCore
import LecturasCore

/// The notes sheet (D34–D38, CA7) and the hand-offs to Libreta through a fake launcher (CA8, CA14, D40–D42).
@MainActor
final class NotesAndLibretaTests: XCTestCase {
    var t: TestApp!

    override func setUp() async throws { t = try TestApp() }
    override func tearDown() async throws { t.app.reader?.close(); t = nil }

    private func stroke(_ x: Double, _ y: Double) -> [StrokePoint] {
        [StrokePoint(x: x, y: y), StrokePoint(x: x + 40, y: y + 10), StrokePoint(x: x + 80, y: y)]
    }

    // MARK: CA7 — references

    func test_CA7_sheetOnPage47CarriesItsReferenceAndReturns() throws {
        let b = try t.addPDF("n.pdf", title: "Notas", author: "A", pages: 60, index: false)
        let r = try t.open(b, at: .pdf(page: 47, y: nil))
        let notes = r.notes
        notes.mode = .panel
        notes.show()
        XCTAssertTrue(notes.visible)
        XCTAssertNil(notes.current, "a ghost until the first stroke (D34)")
        XCTAssertEqual(notes.referenceLabel, "p. 47")
        XCTAssertTrue(notes.sheets.isEmpty)
        notes.addStroke(stroke(60, 80))
        let sheet = try XCTUnwrap(notes.current)
        XCTAssertEqual(sheet.refLabel, "p. 47")
        XCTAssertEqual(notes.paperSize, CGSize(width: 612, height: 792))
        notes.mode = .calco
        notes.reloadElements()
        XCTAssertEqual(notes.paperSize, CGSize(width: 612, height: 792))
        notes.mode = .panel
        notes.reloadElements()
        XCTAssertEqual(notes.sheets.count, 1)
        // The chip goes back to page 47 from anywhere.
        r.jump(to: 3)
        notes.goToReference()
        XCTAssertEqual(r.page, 47)
        // «Nueva hoja» uses the current page.
        r.jump(to: 12)
        notes.newSheet()
        XCTAssertEqual(notes.referenceLabel, "p. 12")
        notes.addText("Resumen del capítulo", at: CGPoint(x: 40, y: 60))
        XCTAssertEqual(notes.sheets.map(\.refLabel), ["p. 12", "p. 47"], "sheets in page order")
    }

    func test_D34_emptySheetIsDiscardedWhenLeft() throws {
        let b = try t.addPDF("e.pdf", title: "Vacía", author: "A", pages: 5, index: false)
        let r = try t.open(b)
        let notes = r.notes
        notes.show()
        notes.addStroke(stroke(60, 80))
        let id = try XCTUnwrap(notes.current?.pageId)
        notes.undo()
        XCTAssertTrue(notes.elements.isEmpty)
        notes.hide()
        XCTAssertFalse(try t.library.sheets(bookId: b.id).contains { $0.pageId == id })
    }

    func test_CA7_epubSheetCarriesTheChapter() throws {
        let b = try t.addEPUB("c.epub", title: "Cuentos", author: "Ana", chapters: ["Había una vez.", "Otra vez."])
        let ref = try SheetReference.epub(t.library, bookId: b.id, locator: .epub(spine: 1, path: [0], offset: 0, progression: 0.6))
        XCTAssertEqual(try XCTUnwrap(ref).label, "Cap. 2")
        let s = try NotesNotebook.createSheet(t.library, bookId: b.id, reference: ref, text: "nota")
        XCTAssertEqual(s.refLabel, "Cap. 2")
        let reader = try t.open(b)
        let epub = try XCTUnwrap(reader.epub)
        epub.settled(page: 0, pages: 2, first: nil)
        let locator = try XCTUnwrap(epub.locator)
        let expected = try XCTUnwrap(SheetReference.epub(t.library, bookId: b.id, locator: locator))
        XCTAssertEqual(reader.notes.currentReference, expected)
    }

    func test_calcoOffsetSnapsAndAligns() throws {
        let b = try t.addPDF("k.pdf", title: "Calco", author: "A", pages: 3, index: false)
        let r = try t.open(b)
        let notes = r.notes
        notes.mode = .calco
        notes.show()
        XCTAssertTrue(notes.calcoActive)
        notes.addStroke(stroke(60, 80))
        notes.moveCalco(by: CGSize(width: 30, height: 12))
        XCTAssertEqual(notes.current?.calcoDX, 30)
        notes.moveCalco(by: CGSize(width: -25, height: -10))
        XCTAssertEqual(notes.current?.calcoDX, 0, "snaps to 0 within 8 pt (D36)")
        notes.moveCalco(by: CGSize(width: 50, height: 50))
        notes.alignCalco()
        XCTAssertEqual(notes.current?.calcoDY, 0)
        // The calco follows the page (D35): a ghost on another page.
        r.next()
        XCTAssertNil(notes.current)
        XCTAssertEqual(notes.referenceLabel, "p. 2")
    }

    // MARK: CA8 — sending twice adds only the new sheets

    func test_CA8_sendingTwiceAddsOnlyNewSheets() async throws {
        let b = try t.addPDF("s.pdf", title: "Física de prueba", author: "A", pages: 50, index: false)
        _ = try NotesNotebook.createSheet(t.library, bookId: b.id, reference: .pdf(page: 3, pageLabels: nil), text: "uno")
        _ = try NotesNotebook.createSheet(t.library, bookId: b.id, reference: .pdf(page: 9, pageLabels: nil), text: "dos")
        let caption1 = try NotesNotebook.sendCaption(t.library, bookId: b.id)
        XCTAssertTrue(caption1.contains("2 nuevas"), caption1)

        let text1 = await LibretaActions.send(app: t.app, book: b, scope: .changed)
        XCTAssertEqual(text1, "Enviado a «Notas — Física de prueba» · 2 hojas nuevas")
        XCTAssertEqual(t.launcher.opened.count, 1)
        XCTAssertEqual(t.launcher.opened.first?.activate, false, "notes arrive in the background (D41)")
        XCTAssertEqual(t.launcher.opened.first?.url.lastPathComponent, "Notas — Física de prueba.libreta")
        XCTAssertEqual(try NotesNotebook.sendCaption(t.library, bookId: b.id).hasSuffix("Todo enviado"), true)

        _ = try NotesNotebook.createSheet(t.library, bookId: b.id, reference: .pdf(page: 20, pageLabels: nil), text: "tres")
        // The banner says what Libreta adds (the package carries all three sheets, D40).
        let text2 = await LibretaActions.send(app: t.app, book: b, scope: .changed)
        XCTAssertEqual(text2, "Enviado a «Notas — Física de prueba» · 1 hoja nueva")
        XCTAssertEqual(t.launcher.received.count, 2)
        let text3 = await LibretaActions.send(app: t.app, book: b, scope: .changed)
        XCTAssertEqual(text3, "Enviado a «Notas — Física de prueba» · Libreta agrega lo que le falte")

        // What Libreta does with them: one notebook, the second package only adds the new sheet.
        let libretaHome = t.root.appendingPathComponent("libreta")
        let store = try LibretaStore(home: libretaHome)
        let first = try store.receiveArchive(t.launcher.received[0])
        XCTAssertTrue(first.created)
        XCTAssertEqual(first.appendedPageIds.count, 2)
        let second = try store.receiveArchive(t.launcher.received[1])
        XCTAssertFalse(second.created)
        XCTAssertEqual(second.notebook.id, first.notebook.id)
        XCTAssertEqual(second.appendedPageIds.count, 1)
        XCTAssertEqual(second.skippedCount, 2)
    }

    /// Review round 1: every send reused one outbox file, so a quick second send could replace a package Libreta had
    /// not read yet (cold launch). Each hand-off now has its own file, left intact.
    func test_quickSecondSendKeepsTheFirstPackage() async throws {
        let b = try t.addPDF("q.pdf", title: "Rápido", author: "A", pages: 5, index: false)
        _ = await LibretaActions.send(app: t.app, book: b, scope: .page(1), pageLabel: "p. 1")
        _ = await LibretaActions.send(app: t.app, book: b, scope: .page(2), pageLabel: "p. 2")
        XCTAssertEqual(t.launcher.opened.count, 2)
        let (a, c) = (t.launcher.opened[0].url, t.launcher.opened[1].url)
        XCTAssertNotEqual(a, c)
        XCTAssertEqual(a.lastPathComponent, "Notas — Rápido.libreta", "Libreta sees the usual file name")
        XCTAssertEqual(try Data(contentsOf: a), t.launcher.received[0], "the first package is still there, unchanged")
        XCTAssertTrue(a.path.hasPrefix(t.library.location.outboxURL.path))
        // The library's one-day sweep removes the per-send folders.
        t.library.cleanTemporaryFiles(olderThan: -1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: a.path))
    }

    /// iPad: picking another app in the open-in menu is not a send to Libreta (review round 1).
    func test_sendToAnotherAppIsNotRecorded() async throws {
        let b = try t.addPDF("o2.pdf", title: "Otra app", author: "A", pages: 5, index: false)
        _ = try NotesNotebook.createSheet(t.library, bookId: b.id, reference: .pdf(page: 1, pageLabels: nil), text: "hola")
        t.launcher.otherApp = "com.example.Files"
        let text = await LibretaActions.send(app: t.app, book: b, scope: .changed)
        XCTAssertEqual(text, "Enviado a otra app (com.example.Files): no cuenta como enviado a Libreta")
        XCTAssertTrue(try LibretaPackage.sends(t.library, bookId: b.id).isEmpty)
        XCTAssertTrue(try NotesNotebook.sendCaption(t.library, bookId: b.id).contains("1 nueva"))
    }

    func test_sendCurrentPageBuildsAOnePagePackage() async throws {
        let b = try t.addPDF("p.pdf", title: "Página", author: "A", pages: 5, index: false)
        let text = await LibretaActions.send(app: t.app, book: b, scope: .page(3), pageLabel: "p. 3")
        XCTAssertEqual(text, "Enviado a «Notas — Página» · la p. 3")
        let data = try XCTUnwrap(t.launcher.received.first)
        let store = try LibretaStore(home: t.root.appendingPathComponent("libreta"))
        let r = try store.receiveArchive(data)
        XCTAssertEqual(r.appendedPageIds.count, 1)
        XCTAssertEqual(try LibretaPackage.sends(t.library, bookId: b.id).count, 1, "recorded after the hand-off")
    }

    // MARK: CA14 — without Libreta

    func test_CA14_missingLibretaOffersThePackageAndPDF() async throws {
        let b = try t.addPDF("m.pdf", title: "Sin Libreta", author: "A", pages: 5, index: false)
        _ = try NotesNotebook.createSheet(t.library, bookId: b.id, reference: .pdf(page: 1, pageLabels: nil), text: "hola")
        t.launcher.available = false
        let text = await LibretaActions.send(app: t.app, book: b, scope: .changed)
        XCTAssertNil(text)
        let missing = try XCTUnwrap(t.app.libretaMissing)
        XCTAssertEqual(missing.savePackageName, "Notas — Sin Libreta.libreta")
        XCTAssertTrue(try LibretaPackage.sends(t.library, bookId: b.id).isEmpty, "nothing recorded without a hand-off")
        await LibretaActions.savePackage(app: t.app, missing: missing)
        XCTAssertEqual(t.services.saved.last?.lastPathComponent, "Notas — Sin Libreta.libreta")
        let pdf = try await XCTUnwrap(missing.notesPDF)()
        XCTAssertEqual(pdf.map { CGPDFDocument($0 as CFURL)?.numberOfPages }, 1)
    }

    func test_openInLibretaHandsACopyOfThePDF() async throws {
        let b = try t.addPDF("o.pdf", title: "Abrir afuera", author: "A", pages: 5, index: false)
        await LibretaActions.openInLibreta(app: t.app, book: b)
        let handed = try XCTUnwrap(t.launcher.opened.first)
        XCTAssertTrue(handed.activate)
        XCTAssertEqual(handed.url.lastPathComponent, "Abrir afuera.pdf")
        XCTAssertEqual(try Data(contentsOf: handed.url), try Data(contentsOf: t.library.location.bookURL(fileName: b.fileName)))
        XCTAssertTrue(handed.url.path.hasPrefix(t.library.location.outboxURL.path))
    }

    // MARK: Exports

    func test_exportsFromTheFicha() async throws {
        let b = try t.addPDF("x.pdf", title: "Exportable", author: "A", pages: 4)
        _ = try Annotations.addHighlight(t.library, bookId: b.id, page: 2, text: "Pagina 2")
        await ExportActions.lecturas(app: t.app, book: b)
        await ExportActions.annotatedPDF(app: t.app, book: b)
        XCTAssertNil(t.app.alert?.message)
        let names = t.services.saved.map(\.lastPathComponent)
        XCTAssertEqual(names, ["Exportable.lecturas", "A - Exportable (anotado).pdf"], "«<stem> (anotado).pdf» (N11)")
        // CA17: PDFKit-level reading through CoreGraphics: same page count, the annotation is there.
        let doc = try XCTUnwrap(CGPDFDocument(t.services.saved[1] as CFURL))
        XCTAssertEqual(doc.numberOfPages, 4)
        var annots: CGPDFArrayRef?
        XCTAssertTrue(CGPDFDictionaryGetArray(try XCTUnwrap(doc.page(at: 2)?.dictionary), "Annots", &annots))
        // CA10 logic: the archive imports back into another library.
        let other = try Library(home: t.root.appendingPathComponent("other"))
        let r = try LecturasArchive.importArchive(other, from: t.services.saved[0], merge: false)
        XCTAssertEqual(r.book.title, "Exportable")
        XCTAssertEqual(try other.highlights(bookId: r.book.id).count, 1)
    }
}
