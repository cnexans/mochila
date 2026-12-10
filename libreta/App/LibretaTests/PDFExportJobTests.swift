import LibretaCore
import PDFKit
import XCTest

/// Finding (round 4): «Exportar PDF» built the whole PDF in memory on the main thread (the window froze on a long
/// notebook, nothing could stop it). The apps now stream it page by page into the file, off the main thread, with
/// progress and «Cancelar».
@MainActor
final class PDFExportJobTests: XCTestCase {
    var lib: TempLibrary!

    override func setUp() async throws { lib = try TempLibrary() }
    override func tearDown() async throws { lib = nil }

    private func notebook(pages: Int) throws -> EditorModel {
        let m = try lib.editor(pages: pages)
        for (k, p) in m.pages.enumerated() {
            m.addStroke(pageId: p.id, points: Fixtures.line(100, 300, y: 100 + Double(k) * 20), style: Fixtures.style)
            m.beginNewText(pageId: p.id, at: Point(x: 80, y: 400))
            m.commitText("Página número \(k + 1)")
        }
        return m
    }

    func testStreamedPDFMatchesTheCoreExportAndReportsProgress() throws {
        let m = try notebook(pages: 3)
        let url = lib.root.appendingPathComponent("libreta.pdf")
        var steps: [Int] = []
        try PDFStreamExporter.write(store: lib.store, notebookId: m.notebook.id, pageIds: nil, to: url,
                                    progress: { done, total in XCTAssertEqual(total, 3); steps.append(done) })
        XCTAssertEqual(steps, [0, 1, 2, 3])
        let streamed = try XCTUnwrap(PDFDocument(url: url))
        let core = try XCTUnwrap(PDFDocument(data: try m.exportPDF()))
        XCTAssertEqual(streamed.pageCount, core.pageCount)
        for i in 0..<core.pageCount {
            XCTAssertEqual(streamed.page(at: i)?.bounds(for: .mediaBox), core.page(at: i)?.bounds(for: .mediaBox))
            XCTAssertEqual(streamed.page(at: i)?.string, core.page(at: i)?.string, "selectable text, page \(i + 1)")
        }
        XCTAssertTrue(streamed.page(at: 1)?.string?.contains("Página número 2") == true)

        // Some pages, in notebook order.
        try PDFStreamExporter.write(store: lib.store, notebookId: m.notebook.id, pageIds: [m.pages[2].id, m.pages[0].id], to: url)
        let some = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertEqual(some.pageCount, 2)
        XCTAssertTrue(some.page(at: 0)?.string?.contains("Página número 1") == true)
    }

    func testCancelledExportLeavesNoFile() throws {
        let m = try notebook(pages: 4)
        let url = lib.root.appendingPathComponent("cancelada.pdf")
        var done = 0
        XCTAssertThrowsError(try PDFStreamExporter.write(store: lib.store, notebookId: m.notebook.id, pageIds: nil, to: url,
                                                         progress: { d, _ in done = d },
                                                         isCancelled: { done >= 2 })) { error in
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertEqual(done, 2, "stops between pages")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "no partial file")
        let left = try FileManager.default.contentsOfDirectory(atPath: lib.root.path).filter { $0.hasSuffix(".partial") }
        XCTAssertEqual(left, [], "the half-written file is removed")

        // Exporting over an existing file replaces it only when the export completes.
        try Data("viejo".utf8).write(to: url)
        XCTAssertThrowsError(try PDFStreamExporter.write(store: lib.store, notebookId: m.notebook.id, pageIds: nil, to: url,
                                                         isCancelled: { true }))
        XCTAssertEqual(try Data(contentsOf: url), Data("viejo".utf8), "a cancelled export keeps the old file")
        try PDFStreamExporter.write(store: lib.store, notebookId: m.notebook.id, pageIds: nil, to: url)
        XCTAssertEqual(PDFDocument(url: url)?.pageCount, 4)
    }

    func testAppExportRunsOffTheMainThreadWithACancellableActivity() async throws {
        let app = AppModel(location: LibraryLocation(root: lib.root), sessionId: "tests", persistTools: false)
        let nb = try notebook(pages: 2).notebook
        let url = lib.root.appendingPathComponent("app.pdf")

        let export = Task { try await app.exportPDF(notebookId: nb.id, to: url) }
        // The activity is up as soon as the export starts; the main actor stays free meanwhile.
        await Task.yield()
        XCTAssertNotNil(app.exportActivity)
        do {
            try await app.exportPDF(notebookId: nb.id, to: url)
            XCTFail("a second export at the same time must be refused")
        } catch {
            XCTAssertFalse(error is CancellationError)
        }
        try await export.value
        XCTAssertNil(app.exportActivity, "the banner goes away")
        XCTAssertEqual(PDFDocument(url: url)?.pageCount, 2)

        // «Cancelar» before the first page: CancellationError, no file.
        let cancelled = lib.root.appendingPathComponent("cancelada.pdf")
        let second = Task { try await app.exportPDF(notebookId: nb.id, to: cancelled) }
        await Task.yield()
        app.exportActivity?.cancel()
        do {
            try await second.value
            XCTFail("not cancelled")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cancelled.path))
        XCTAssertNil(app.exportActivity)
    }

    func testActivityDetailIsSpanish() {
        let a = ExportActivity(label: "Exportando PDF…")
        XCTAssertEqual(a.detail, "Preparando…")
        a.report(3, 40)
        XCTAssertEqual(a.detail, "3 de 40 páginas")
        XCTAssertEqual(a.fraction, 0.075, accuracy: 1e-9)
        a.report(1, 1)
        XCTAssertEqual(a.detail, "1 de 1 página")
    }
}
