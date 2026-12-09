import LibretaCore
import XCTest

/// `make perf-ui` only (never `make e2e-ui`): docs/SPEC.md CA12 on a Release build.
/// - pan/zoom of a page with 2000 strokes: p95 time between frames while scrolling and zooming (budget 33 ms);
/// - a 300-page notebook opens (click → first page drawn) in under 1 s;
/// - wet ink latency (input event → the frame that shows it), informative.
/// The app records the samples itself (`LIBRETA_PERF_LOG`, Shared/Support/PerfLog.swift); this class drives it and
/// writes the summary to `$LIBRETA_PERF_SUMMARY`.
final class PerformanceUITests: LibretaUITestCase {
    override class var executionAllowance: TimeInterval { 400 }

    private var perfDir: URL!
    private var summary: [String] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        perfDir = library.root.appendingPathComponent("perf", isDirectory: true)
        try FileManager.default.createDirectory(at: perfDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if !summary.isEmpty, let path = ProcessInfo.processInfo.environment["LIBRETA_PERF_SUMMARY"], !path.isEmpty {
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

    func test_perf_panZoom2000Strokes() throws {
        let nb = try library.makeNotebook("2000 trazos")
        let pageId = try library.pages(nb.id)[0].id
        var rng = SystemRandomNumberGenerator()
        var contents: [ElementContent] = []
        for i in 0..<2000 {
            let x0 = Double.random(in: 20...520, using: &rng), y0 = Double.random(in: 20...800, using: &rng)
            let pts = (0...30).map { k -> StrokePoint in
                let t = Double(k) / 30
                return StrokePoint(x: x0 + 60 * t, y: y0 + 12 * sin(t * 6 + Double(i)), pressure: 0.4 + 0.4 * t, time: Double(k) * 8)
            }
            let tool: InkTool = [.ballpoint, .fountain, .pencil, .marker, .highlighter][i % 5]
            let color = tool == .highlighter ? "#F4C84259" : "#1C1C1EFF"
            contents.append(try .stroke(StrokeStyle(tool: tool, color: color, width: tool == .highlighter ? 12 : 1.6), points: pts))
        }
        _ = try library.store.addElements(contents, pageId: pageId)
        openNotebookId = nb.id
        launch(notebook: nb.id, environment: ["LIBRETA_PERF_LOG": perfDir.path])
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        let canvas = element(AccessibilityID.canvas)
        // Pan: scroll down and up; zoom: ⌘+ / ⌘− steps around the page.
        for _ in 0..<4 {
            canvas.scroll(byDeltaX: 0, deltaY: -300)
            canvas.scroll(byDeltaX: 0, deltaY: 300)
        }
        for _ in 0..<3 {
            for _ in 0..<4 { app.typeKey("+", modifierFlags: .command) }
            canvas.scroll(byDeltaX: -200, deltaY: -200)
            for _ in 0..<4 { app.typeKey("-", modifierFlags: .command) }
        }
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        app.terminate()
        let frames = PerfLog.read(.frames, in: perfDir)
        summary.append("pan/zoom, 2000-stroke page: \(stats(frames)) (budget p95 <= 33 ms)")
        XCTAssertFalse(frames.isEmpty, "no frame samples")
    }

    func test_perf_open300Pages() throws {
        let nb = try library.makeNotebook("300 páginas", pages: 300)
        for page in [1, 2, 150, 300] {
            for k in 0..<20 { try library.addStroke(nb.id, page: page, from: (60, 80 + Double(k) * 30), to: (500, 90 + Double(k) * 30)) }
        }
        launch(environment: ["LIBRETA_PERF_LOG": perfDir.path])
        let cell = element(AccessibilityID.notebook(nb.id))
        XCTAssertTrue(cell.waitForExistence(timeout: uiTimeout))
        var wall: [Double] = []
        for _ in 0..<3 {
            let t0 = Date()
            cell.click()
            XCTAssertTrue(page(1).waitForExistence(timeout: 20))
            wall.append(Date().timeIntervalSince(t0) * 1000)
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            click(AccessibilityID.editorBack)
            XCTAssertTrue(cell.waitForExistence(timeout: uiTimeout))
        }
        app.terminate()
        let open = PerfLog.read(.open, in: perfDir)
        summary.append("open 300-page notebook (click → first page drawn, in app): \(stats(open)) (budget < 1000 ms)")
        summary.append("open 300-page notebook (as seen by XCUITest, includes its polling): \(stats(wall))")
        XCTAssertFalse(open.isEmpty, "no open samples")
    }

    func test_perf_wetInkLatency() throws {
        let nb = try library.makeNotebook("Tinta")
        openNotebookId = nb.id
        launch(notebook: nb.id, environment: ["LIBRETA_PERF_LOG": perfDir.path])
        for i in 0..<8 {
            let y = 100.0 + Double(i) * 60
            drag(from: (80, y), to: (480, y + 20))
        }
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        app.terminate()
        let ink = PerfLog.read(.inkLatency, in: perfDir)
        summary.append("wet ink (input event → frame showing it, informative): \(stats(ink))")
    }
}
