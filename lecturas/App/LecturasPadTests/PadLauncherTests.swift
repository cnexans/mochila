import LecturasCore
@_spi(Lecturas) import LibretaCore
import PDFKit
import XCTest

/// The iPad's hand-offs (docs/SPEC.md «Libreta integration»: open-in with UTI `dev.libreta.notebook` /
/// `com.adobe.pdf`, channel `share`), CA14 without Libreta, CA17 on iPad (PDFKit reads the annotated export), and the
/// CA10 round trip logic (export on iPad, import back) with the iPad launcher and platform.
@MainActor
final class PadLauncherTests: XCTestCase {
    private var log: URL!

    override func setUp() async throws {
        log = FileManager.default.temporaryDirectory.appendingPathComponent("handoff-\(UUID().uuidString).log")
        setenv("LECTURAS_TEST_HANDOFF_LOG", log.path, 1)
        unsetenv("LECTURAS_TEST_NO_LIBRETA")
    }

    override func tearDown() async throws {
        unsetenv("LECTURAS_TEST_HANDOFF_LOG")
        unsetenv("LECTURAS_TEST_NO_LIBRETA")
        try? FileManager.default.removeItem(at: log)
    }

    private func padApp(_ t: TestApp) throws -> AppModel {
        try AppModel(library: t.library, services: t.services, launcher: PadLibretaLauncher())
    }

    func test_utiFollowsTheFile() {
        XCTAssertEqual(PadLibretaLauncher.uti(for: URL(fileURLWithPath: "/x/Notas — Libro.libreta")), "dev.libreta.notebook")
        XCTAssertEqual(PadLibretaLauncher.uti(for: URL(fileURLWithPath: "/x/Libro.PDF")), "com.adobe.pdf")
        XCTAssertEqual(PadLibretaLauncher().channel, .share)
    }

    /// Only a hand-off to Libreta counts (review round 1: the open-in menu may list other apps for this type).
    func test_onlyLibretaCountsAsTheReceiver() {
        XCTAssertTrue(PadLibretaLauncher.isLibreta("dev.libreta.LibretaPad"))
        XCTAssertTrue(PadLibretaLauncher.isLibreta("dev.libreta.Libreta"))
        XCTAssertFalse(PadLibretaLauncher.isLibreta("com.apple.DocumentsApp"))
        XCTAssertFalse(PadLibretaLauncher.isLibreta(nil))
    }

    func test_CA8_sendIsRecordedAsShareAfterTheHandOff() async throws {
        let t = try TestApp()
        let app = try padApp(t)
        let b = try t.addPDF("s.pdf", title: "Envío iPad", author: "A", pages: 10, index: false)
        _ = try NotesNotebook.createSheet(t.library, bookId: b.id, reference: .pdf(page: 4, pageLabels: nil), text: "uno")
        let text = await LibretaActions.send(app: app, book: b, scope: .changed)
        XCTAssertEqual(text, "Enviado a «Notas — Envío iPad» · 1 hoja nueva")
        let line = try String(contentsOf: log, encoding: .utf8)
        XCTAssertEqual(line, "dev.libreta.notebook\tNotas — Envío iPad.libreta\n")
        XCTAssertEqual(try LibretaPackage.sends(t.library, bookId: b.id).map { $0["channel"]?.stringValue }, ["share"])
        // «Abrir en Libreta»: the PDF with its own type.
        await LibretaActions.openInLibreta(app: app, book: b)
        XCTAssertTrue(try String(contentsOf: log, encoding: .utf8).hasSuffix("com.adobe.pdf\tEnvío iPad.pdf\n"))
    }

    func test_CA14_noAppToOpenItShowsTheFallbacks() async throws {
        setenv("LECTURAS_TEST_NO_LIBRETA", "1", 1)
        let t = try TestApp()
        let app = try padApp(t)
        let b = try t.addPDF("m.pdf", title: "Sin Libreta iPad", author: "A", pages: 3, index: false)
        let text = await LibretaActions.send(app: app, book: b, scope: .page(2), pageLabel: "p. 2")
        XCTAssertNil(text)
        let missing = try XCTUnwrap(app.libretaMissing)
        XCTAssertNotNil(missing.package)
        XCTAssertTrue(try LibretaPackage.sends(t.library, bookId: b.id).isEmpty)
        let pdf = try await XCTUnwrap(missing.notesPDF)()
        XCTAssertEqual(pdf.flatMap { PDFDocument(url: $0)?.pageCount }, 1, "«Exportar PDF…» of the page")
    }

    func test_CA17_annotatedExportReadsInPDFKit() async throws {
        let t = try TestApp()
        let b = try t.addPDF("x.pdf", title: "Anotado iPad", author: "A", pages: 3)
        _ = try Annotations.addHighlight(t.library, bookId: b.id, page: 2, text: "Pagina 2")
        _ = try Annotations.addStickyNote(t.library, bookId: b.id, page: 1, at: (100, 100), text: "hola")
        await ExportActions.annotatedPDF(app: t.app, book: b)
        let url = try XCTUnwrap(t.services.saved.last)
        let original = try Data(contentsOf: t.library.location.bookURL(fileName: b.fileName))
        let exported = try Data(contentsOf: url)
        XCTAssertEqual(exported.prefix(original.count), original, "the original bytes are a prefix")
        let doc = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertEqual(doc.pageCount, 3)
        XCTAssertTrue(doc.page(at: 1)!.annotations.contains { $0.type == "Highlight" })
        XCTAssertTrue(doc.page(at: 0)!.annotations.contains { $0.type == "Text" })
        XCTAssertTrue(doc.page(at: 1)!.string?.contains("Pagina 2") == true, "the text is unchanged")
    }

    func test_CA10_roundTripThroughALecturasArchive() async throws {
        let t = try TestApp()
        let b = try t.addPDF("r.pdf", title: "Ida y vuelta", author: "A", pages: 4)
        _ = try Annotations.addHighlight(t.library, bookId: b.id, page: 3, text: "Pagina 3")
        _ = try NotesNotebook.createSheet(t.library, bookId: b.id, reference: .pdf(page: 3, pageLabels: nil), text: "nota")
        await ExportActions.lecturas(app: t.app, book: b)
        let archive = try XCTUnwrap(t.services.saved.last)
        let other = try Library(home: t.root.appendingPathComponent("other"))
        let r = try LecturasArchive.importArchive(other, from: archive, merge: false)
        XCTAssertEqual(r.book.title, "Ida y vuelta")
        XCTAssertEqual(try other.highlights(bookId: r.book.id).count, 1)
        XCTAssertEqual(try other.sheets(bookId: r.book.id).count, 1)
        XCTAssertEqual(r.book.sha256, b.sha256)
    }

    /// CA10 with the Mac CLI (`make e2e-ipad`): the CLI's archive (TEST_RUNNER_LECTURAS_CA10_DIR/mac.lecturas) imports
    /// here with its annotations and notes; this side exports pad.lecturas for the CLI to read back.
    func test_CA10_macCLIArchiveImportsOnIPad() throws {
        guard let dir = ProcessInfo.processInfo.environment["LECTURAS_CA10_DIR"], !dir.isEmpty else {
            throw XCTSkip("LECTURAS_CA10_DIR is set by make e2e-ipad")
        }
        let mac = URL(fileURLWithPath: dir).appendingPathComponent("mac.lecturas")
        let t = try TestApp()
        let r = try LecturasArchive.importArchive(t.library, from: mac, merge: false)
        XCTAssertEqual(r.book.title, "Ida y vuelta CA10")
        XCTAssertEqual(try t.library.highlights(bookId: r.book.id).count, 1)
        XCTAssertEqual(try t.library.stickyNotes(bookId: r.book.id).count, 1)
        XCTAssertEqual(try t.library.sheets(bookId: r.book.id).count, 1)
        _ = try Annotations.addBookmark(t.library, bookId: r.book.id, locator: .pdf(page: 2, y: nil))
        _ = try LecturasArchive.export(t.library, bookId: r.book.id, to: URL(fileURLWithPath: dir).appendingPathComponent("pad.lecturas"))
    }
}
