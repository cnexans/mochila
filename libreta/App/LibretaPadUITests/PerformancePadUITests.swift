import LibretaCore
import XCTest

/// CA12 on the iPad simulator (part of `make e2e-ipad`, so the budgets are checked on every run):
/// - pan and zoom of a page with 2000 strokes: p95 time between frames while the canvas moves ≤ 33 ms;
/// - a 300-page notebook opens (tap on its cover → first page drawn, measured in the app) in under 1 s.
/// The app records the samples itself (`LIBRETA_PERF_LOG`, Shared/Support/PerfLog.swift: `PadCanvasView.noteMotion`
/// and `pageDidRender`); this class drives it, checks the budgets and appends a summary to
/// `$LIBRETA_PERF_SUMMARY` when set (also printed in the test log).
final class PerformancePadUITests: PadUITestCase {
    static let frameBudgetMs = 33.0
    static let openBudgetMs = 1000.0

    private var perfDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        executionTimeAllowance = 240
        perfDir = root.appendingPathComponent("perf", isDirectory: true)
        try FileManager.default.createDirectory(at: perfDir, withIntermediateDirectories: true)
    }

    private func report(_ line: String) {
        print("perf-ipad: " + line)
        guard let path = ProcessInfo.processInfo.environment["LIBRETA_PERF_SUMMARY"], !path.isEmpty else { return }
        let text = line + "\n"
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile(); handle.write(Data(text.utf8)); try? handle.close()
        } else {
            try? text.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    private func stats(_ samples: [Double]) -> String {
        guard let p50 = PerfLog.percentile(samples, 50), let p95 = PerfLog.percentile(samples, 95), let worst = samples.max() else {
            return "no samples"
        }
        return String(format: "n=%d median %.1f ms, p95 %.1f ms, max %.1f ms", samples.count, p50, p95, worst)
    }

    private func launchMeasuring(notebook: String? = nil) {
        app.launchEnvironment["LIBRETA_PERF_LOG"] = perfDir.path
        launch(notebook: notebook, fingerDrawing: false, pencilSeen: true)
    }

    func test_perf_panZoom2000Strokes() throws {
        let nb = try makeNotebook("2000 trazos")
        let pageId = try store.pages(notebookId: nb.id)[0].id
        var rng = SplitMix(seed: 12)
        var contents: [ElementContent] = []
        for i in 0..<2000 {
            let x0 = 20 + rng.unit() * 500, y0 = 20 + rng.unit() * 780
            let pts = (0...30).map { k -> StrokePoint in
                let t = Double(k) / 30
                return StrokePoint(x: x0 + 60 * t, y: y0 + 12 * sin(t * 6 + Double(i)), pressure: 0.4 + 0.4 * t, time: Double(k) * 8)
            }
            let tool: InkTool = [.ballpoint, .fountain, .pencil, .marker, .highlighter][i % 5]
            let color = tool == .highlighter ? "#F4C84259" : "#1C1C1EFF"
            contents.append(try .stroke(StrokeStyle(tool: tool, color: color, width: tool == .highlighter ? 12 : 1.6), points: pts))
        }
        _ = try store.addElements(contents, pageId: pageId)
        launchMeasuring(notebook: nb.id)
        RunLoop.current.run(until: Date().addingTimeInterval(2))

        // Pencil-only mode: one finger scrolls, two pinch-zoom (CA4).
        for _ in 0..<3 {
            canvasPoint(0.5, 0.8).press(forDuration: 0.05, thenDragTo: canvasPoint(0.5, 0.25), withVelocity: 900, thenHoldForDuration: 0)
            canvasPoint(0.5, 0.25).press(forDuration: 0.05, thenDragTo: canvasPoint(0.5, 0.8), withVelocity: 900, thenHoldForDuration: 0)
        }
        for _ in 0..<2 {
            page(1).pinch(withScale: 0.6, velocity: -1)
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
            tap(AccessibilityID.zoomLabel) // back to the page width
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        }
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        app.terminate()

        let frames = PerfLog.read(.frames, in: perfDir)
        report("pan/zoom, 2000-stroke page: \(stats(frames)) (budget p95 <= \(Int(Self.frameBudgetMs)) ms)")
        XCTAssertGreaterThan(frames.count, 30, "too few frame samples: the canvas did not move")
        let p95 = try XCTUnwrap(PerfLog.percentile(frames, 95))
        XCTAssertLessThanOrEqual(p95, Self.frameBudgetMs, "pan/zoom p95 frame time over budget: \(stats(frames))")
    }

    func test_perf_open300Pages() throws {
        let nb = try makeNotebook("300 páginas", pages: 300)
        for page in [1, 2, 150, 300] {
            for k in 0..<20 { try addStroke(nb.id, page: page, from: (60, 80 + Double(k) * 30), to: (500, 90 + Double(k) * 30)) }
        }
        launchMeasuring()
        let cell = element(AccessibilityID.notebook(nb.id))
        XCTAssertTrue(cell.waitForExistence(timeout: uiTimeout))
        for _ in 0..<3 {
            XCTAssertTrue(waitUntil(timeout: 5) { cell.isHittable })
            cell.tap()
            XCTAssertTrue(page(1).waitForExistence(timeout: 20), "the notebook did not open")
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            tap(AccessibilityID.editorBack)
            XCTAssertTrue(cell.waitForExistence(timeout: uiTimeout))
        }
        app.terminate()

        let open = PerfLog.read(.open, in: perfDir)
        report("open 300-page notebook (tap → first page drawn, in app): \(stats(open)) (budget < \(Int(Self.openBudgetMs)) ms)")
        XCTAssertEqual(open.count, 3, "one sample per opening")
        let worst = try XCTUnwrap(open.max())
        XCTAssertLessThan(worst, Self.openBudgetMs, "opening a 300-page notebook is over budget: \(stats(open))")
    }
}

/// Deterministic random numbers (the same 2000 strokes every run).
struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}
