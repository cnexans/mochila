import LecturasCore
import XCTest

/// `make perf-ui` only (never `make e2e-ui`), on the Perf configuration (Release optimization, docs/SPEC.md
/// «Performance budgets», CA2 and CA16), budgets enforced:
/// - Focus with 500 books: frame intervals while the carousel moves, p95 ≤ 16.7 ms and ≤ 1 % of frames > 33 ms;
/// - «Leer» → first page of a 1000-page PDF on screen < 1 s;
/// - the library: model loading → first frame of Focus < 700 ms (with the 500 books).
/// The app records the samples itself (`LECTURAS_PERF_LOG`, Shared/Support/PerfLog.swift); this class drives it and
/// appends a summary to `$LECTURAS_PERF_DIR/summary.txt`.
final class PerformanceUITests: LecturasUITestCase {
    override class var executionAllowance: TimeInterval { 600 }

    private var summary: [String] = []

    override func tearDownWithError() throws {
        if !summary.isEmpty {
            let dir = ProcessInfo.processInfo.environment["LECTURAS_PERF_DIR"].flatMap { $0.isEmpty ? nil : $0 } ?? "/private/tmp/lecturas-perf-ui"
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let path = (dir as NSString).appendingPathComponent("summary.txt")
            let text = summary.joined(separator: "\n") + "\n"
            if let handle = FileHandle(forWritingAtPath: path) {
                handle.seekToEndOfFile(); handle.write(Data(text.utf8)); try? handle.close()
            } else {
                try? text.write(toFile: path, atomically: true, encoding: .utf8)
            }
        }
        try super.tearDownWithError()
    }

    private func stats(_ samples: [Double]) -> String {
        guard !samples.isEmpty else { return "no samples" }
        let p50 = PerfLog.percentile(samples, 50)!, p95 = PerfLog.percentile(samples, 95)!, worst = samples.max()!
        return String(format: "n=%d median %.1f ms, p95 %.1f ms, max %.1f ms", samples.count, p50, p95, worst)
    }

    /// CA2: 60 fps in Focus with 500 books while the carousel steps through 60 books and back.
    func test_perf_focus500Books() throws {
        let urls = try (1...500).map { i -> URL in
            try shared.write(String(format: "libro-%03d.pdf", i),
                             Fixtures.pdf(pages: [["Pagina 1 del libro \(i)"], ["Pagina 2"]], title: "Libro de prueba \(i)",
                                          author: "Autora \(i % 37)"))
        }
        let books = try shared.add(urls, index: false)
        XCTAssertEqual(books.count, 500)
        // The app walks the carousel itself (`LECTURAS_PERF_SWEEP`, 150 ms per step, 60 steps forward and back): the
        // runner does not query the app while it moves (its accessibility snapshots run on the app's main thread).
        launch(environment: ["LECTURAS_PERF_LOG": shared.perf.path, "LECTURAS_PERF_SWEEP": "60"])
        XCTAssertTrue(element(AXID.carousel).waitForExistence(timeout: 20))
        Thread.sleep(forTimeInterval: 1.5 + 120 * 0.15 + 1.8)   // the sweep, then the meter stops and flushes
        app.terminate()
        let frames = PerfLog.read(.focusFrames, in: shared.perf)
        let p95 = PerfLog.percentile(frames, 95) ?? .infinity
        let late = frames.isEmpty ? 1 : Double(frames.filter { $0 > 33.4 }.count) / Double(frames.count)
        summary.append("Focus, 500 books: \(stats(frames)), \(String(format: "%.2f", late * 100)) % frames > 33 ms (budget p95 <= 16.7 ms, <= 1 %)")
        XCTAssertGreaterThan(frames.count, 60, "too few frame samples")
        // Display-link timestamps are vsync times: at 60 Hz an on-time frame is 16.67 ms (a small tolerance for jitter).
        XCTAssertLessThanOrEqual(p95, 16.7 + 0.4, "Focus p95 frame time over budget")
        XCTAssertLessThanOrEqual(late, 0.01, "more than 1 % of frames over 33 ms")
        // The library: its model starts loading → Focus's first frame (review round 2), with 500 books.
        let library = PerfLog.read(.library, in: shared.perf)
        summary.append("library → first Focus frame, 500 books: \(stats(library)) (budget < 700 ms)")
        XCTAssertEqual(library.count, 1, "one library sample per launch")
        XCTAssertLessThan(library.max() ?? .infinity, 700, "library opening over budget")
    }

    /// CA16: «Leer» → the first page of a 1000-page PDF on screen in under 1 s.
    func test_perf_open1000PagePDF() throws {
        let url = try shared.write("mil-paginas.pdf", Fixtures.pdf(pages: Fixtures.textPages(1000), title: "Mil páginas", author: "Perf"))
        let book = try XCTUnwrap(try shared.add([url], index: false).first)
        XCTAssertEqual(book.pageCount, 1000)
        launch(environment: ["LECTURAS_PERF_LOG": shared.perf.path])
        var wall: [Double] = []
        for _ in 0..<3 {
            let read = element(AXID.focusRead)
            XCTAssertTrue(read.waitForExistence(timeout: uiTimeout))
            let t0 = Date()
            read.click()
            XCTAssertTrue(page(1).waitForExistence(timeout: 20), "the first page did not show")
            wall.append(Date().timeIntervalSince(t0) * 1000)
            RunLoop.current.run(until: Date().addingTimeInterval(0.8))
            click(AXID.readerBack)
            XCTAssertTrue(element(AXID.carousel).waitForExistence(timeout: uiTimeout))
            // Back on the first page for the next round (the book reopens where it was).
        }
        app.terminate()
        let open = PerfLog.read(.open, in: shared.perf)
        summary.append("open 1000-page PDF («Leer» → first page drawn, in app): \(stats(open)) (budget < 1000 ms)")
        summary.append("open 1000-page PDF (as seen by XCUITest, includes its polling): \(stats(wall))")
        XCTAssertEqual(open.count, 3, "one sample per opening")
        XCTAssertLessThan(open.max() ?? .infinity, 1000, "first page over budget")
    }
}
