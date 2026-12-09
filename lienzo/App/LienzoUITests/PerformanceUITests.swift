import LienzoCore
import XCTest

/// CA6: 500 cards pan/zoom smoothly. Two classes share the 500-card board and the scripted gestures:
///
/// - `PerformanceUITests` (blocking, `make e2e-ui`): guards against regressions and hangs. The board
///   renders within `maxFirstRender`, off-screen cards are culled, the scripted pan + zoom sequence runs
///   `guardSequences` times (36 timed steps) within `maxPanZoomSequences`, and the p95 step stays under
///   `maxFrameP95` (45 ms, about 1.6 × the worst recent Debug p95). It is not the CA6 measurement and does not
///   check the CA6 budget (33 ms): only `make perf-ui`, run by hand, does.
/// - `PerformanceMeasurementUITests` (`make perf-ui` on a Release build, never fails the build): the launch
///   metric and the pan / zoom step latencies (median / p95 / worst, and how many steps took longer than one
///   60 Hz frame), written to the summary file `make perf-ui` prints, to a key=value metrics file it compares
///   with docs/perf-baseline.txt, and attached to the result bundle.
///
/// Step times come from the app's `RenderLatencyProbe` (`LIENZO_EXPOSE_TIMINGS`): every pan / zoom step is
/// timed on the main thread from its event to the Core Animation commit of the frame that shows it. A sample
/// is a latency, not a frame interval: 1000 / ms is not a frame rate (a 7 ms step does not mean 140 fps on a
/// 60 Hz display), so no fps figure is derived from it. What maps to frames is the share of steps longer than
/// one 60 Hz frame (`frameBudget`, 16.7 ms): those steps miss at least one frame.
///
/// CA6 budget (docs/APP_NOTES.md "CA6 rendering"): p95 step ≤ `latencyBudget` = 33 ms, i.e. at most two frames
/// at 60 Hz. It is a latency budget, not a 60 fps claim.
class CA6UITestCase: LienzoUITestCase {
    static let cardCount = 500
    /// Milliseconds of one frame at 60 Hz: a longer step misses at least one frame.
    static let frameBudget = 1000.0 / 60
    /// Milliseconds: the CA6 budget for the p95 step, two frames at 60 Hz.
    static let latencyBudget = 2 * frameBudget

    /// Parses the probe text `"<total> <ms> <ms> …"` (`RenderLatencyProbe`, newest sample last).
    static func frameSamples(_ text: String) -> (total: Int, recent: [Double]) {
        let parts = text.split(separator: " ")
        return (parts.first.flatMap { Int($0) } ?? 0, parts.dropFirst().compactMap { Double($0) })
    }

    /// Median, 95th percentile and worst of the step latencies `steps` (milliseconds), and how many steps took
    /// longer than one 60 Hz frame (each of those misses at least one frame).
    struct FrameStats {
        let count: Int
        let median: Double
        let p95: Double
        let worst: Double
        /// Steps longer than `CA6UITestCase.frameBudget`.
        let overOneFrame: Int

        init(_ steps: [Double]) {
            let sorted = steps.sorted()
            count = sorted.count
            median = sorted.isEmpty ? 0 : sorted[sorted.count / 2]
            p95 = sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int((Double(sorted.count) * 0.95).rounded(.up)) - 1)]
            worst = sorted.last ?? 0
            overOneFrame = sorted.filter { $0 > CA6UITestCase.frameBudget }.count
        }

        /// Percentage of steps longer than one 60 Hz frame.
        var overOneFramePercent: Double { count > 0 ? 100 * Double(overOneFrame) / Double(count) : 0 }

        var summary: String {
            String(format: "%d steps (event → committed frame) · median %.1f ms · p95 %.1f ms · worst %.1f ms · "
                   + "%d steps (%.0f %%) over one 60 Hz frame (16.7 ms)",
                   count, median, p95, worst, overOneFrame, overOneFramePercent)
        }

        /// The p95 against the CA6 budget, e.g. "p95 23.6 ms within the budget p95 ≤ 33 ms (2 frames at 60 Hz)".
        var verdict: String {
            String(format: "p95 %.1f ms %@ the CA6 budget p95 ≤ %.0f ms (2 frames at 60 Hz, not 60 fps)",
                   p95, p95 <= CA6UITestCase.latencyBudget ? "within" : "OVER", CA6UITestCase.latencyBudget)
        }
    }

    /// Launches the app onto the seeded board and waits for the first cards. Returns the time to the first render.
    func launchOnto(_ board: String, maxFirstRender: TimeInterval) -> TimeInterval {
        let start = Date()
        launchApp()
        XCTAssertTrue(waitUntil(timeout: maxFirstRender) { self.visibleCards.count > 0 },
                      "no card rendered within \(maxFirstRender) s")
        let firstRender = Date().timeIntervalSince(start)
        XCTContext.runActivity(named: String(format: "First render of the 500-card board: %.0f ms", firstRender * 1000)) { _ in }
        waitForCurrentBoard(board)
        return firstRender
    }

    /// Zooms in around the center of the canvas (fewer cards on screen) and returns that point.
    func zoomIntoCenter() -> XCUICoordinate {
        let center = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.hover()
        for _ in 0..<4 { app.typeKey("=", modifierFlags: .command) }
        return center
    }

    /// The render latency probe (present while the app runs with `LIENZO_EXPOSE_TIMINGS=1`).
    var latencyProbe: XCUIElement { element(AccessibilityID.canvasRenderLatency) }

    /// Frame times (ms) of the pan / zoom steps timed since the probe reported `before` samples.
    func frames(since before: Int) -> [Double] {
        _ = waitUntil(timeout: 3) { Self.frameSamples(self.axText(self.latencyProbe)).total > before }
        let after = Self.frameSamples(axText(latencyProbe))
        return Array(after.recent.suffix(max(0, after.total - before)))
    }

    /// Two-finger-style scrolls in four directions, then zoom out / in around the pointer: 12 steps.
    func panAndZoom(around point: XCUICoordinate) {
        point.hover()
        for (dx, dy) in [(-400.0, 0.0), (0.0, -300.0), (400.0, 0.0), (0.0, 300.0), (-250.0, -250.0), (250.0, 250.0)] {
            canvas.scroll(byDeltaX: dx, deltaY: dy)
        }
        for _ in 0..<3 { app.typeKey("-", modifierFlags: .command) }
        for _ in 0..<3 { app.typeKey("=", modifierFlags: .command) }
    }

    /// One root board with exactly 500 cards: 10 columns holding 2 notes each (30 cards) and 470 free
    /// notes (markdown, checklists, wiki links, colors), plus 150 connections. Returns the board id.
    func seed500CardBoard() throws -> String {
        try library.seed("seed 500") { w -> String in
            let board = try w.createBoard(title: "Mapa grande").board
            let colors: [ItemColor?] = [nil, .yellow, .green, .blue, .red, .purple]
            var notes: [String] = []
            var count = 0
            // 10 columns with 2 notes each.
            for c in 0..<10 {
                let column = try w.addColumn(to: board.id, title: "Columna \(c + 1)", placement: .at(x: Double(c) * 300, y: -700))
                count += 1
                for k in 0..<2 {
                    _ = try w.addNote(to: board.id, text: "Tarea \(c + 1).\(k + 1)", columnId: column.id)
                    count += 1
                }
            }
            // Free notes on a 25-column grid.
            var index = 0
            while count < Self.cardCount {
                let text = index % 7 == 0
                    ? "## Tema \(index)\n- [ ] revisar\n- [x] hecho\n**negrita** y [[Mapa grande]]"
                    : "Idea \(index): \(String(repeating: "texto ", count: index % 5 + 1))"
                let note = try w.addNote(to: board.id, text: text, color: colors[index % colors.count],
                                         placement: .at(x: Double(index % 25) * 260, y: Double(index / 25) * 160))
                notes.append(note.id)
                index += 1
                count += 1
            }
            for i in 0..<150 {
                try w.connect(from: notes[i], to: notes[(i * 7 + 1) % notes.count], label: i % 10 == 0 ? "relación \(i)" : nil)
            }
            return board.id
        }
    }
}

/// CA6 regression / hang guard of the blocking suite (`make e2e-ui`). The step latencies themselves are measured by
/// `PerformanceMeasurementUITests` (`make perf-ui`).
final class PerformanceUITests: CA6UITestCase {
    /// Bounds that catch regressions such as rendering every card or blocking the main thread.
    static let maxFirstRender: TimeInterval = 8
    /// Scripted sequences (6 scrolls + 6 zoom keys each): 3 give 36 timed steps, so the p95 is not just the
    /// slowest step.
    static let guardSequences = 3
    /// One sequence takes about 5 s of XCUITest time on an M-series Mac.
    static let maxPanZoomSequences: TimeInterval = 30
    /// Milliseconds: the 95th percentile of the pan / zoom steps (event → committed frame). The Debug build this
    /// guard runs measured p95 17.7-27.7 ms in the last runs (25.7 ms in LienzoUITests-20261207-091006) and
    /// `make perf-ui` (Release) 23.6-28.1 ms (docs/perf-baseline.txt). 45 ms is about 1.6 × the worst of those,
    /// room for a busy Mac, and fails on a regression to the old full re-render of every card per step (about
    /// 100 ms). It is NOT the CA6 budget (p95 ≤ 33 ms): a p95 between 33 and 45 ms breaks CA6 and still passes
    /// here. Only `make perf-ui`, run by hand, judges the budget (it prints REGRESSION lines, never fails).
    static let maxFrameP95: Double = 45

    /// Seeding, launch and three sequences take about 1.5 minutes.
    override class var executionAllowance: TimeInterval { 240 }

    func test_CA6_500CardBoardRendersAndPanZoomDoesNotHang() throws {
        let board = try seed500CardBoard()
        _ = launchOnto(board, maxFirstRender: Self.maxFirstRender)
        XCTAssertEqual(try library.store.itemCount(in: board), Self.cardCount)

        // Culling: zoomed in, only a fraction of the 500 cards is rendered (and in the accessibility tree).
        let center = zoomIntoCenter()
        let zoomedIn = visibleCards.count
        XCTAssertGreaterThan(zoomedIn, 0)
        XCTAssertLessThan(zoomedIn, Self.cardCount, "zoomed in, off-screen cards must be culled")

        XCTAssertTrue(latencyProbe.waitForExistence(timeout: uiTimeout), "the render latency probe is missing (LIENZO_EXPOSE_TIMINGS)")
        let before = Self.frameSamples(axText(latencyProbe)).total
        let sequenceStart = Date()
        for _ in 0..<Self.guardSequences { panAndZoom(around: center) }
        let sequences = Date().timeIntervalSince(sequenceStart)
        XCTAssertLessThan(sequences, Self.maxPanZoomSequences, "pan/zoom on 500 cards is too slow: \(sequences) s")

        let frames = frames(since: before)
        let stats = FrameStats(frames)
        XCTContext.runActivity(named: "Pan/zoom guard on 500 cards: \(stats.summary)") { _ in }
        print("CA6 guard: pan/zoom on 500 cards: \(stats.summary)")
        XCTAssertGreaterThanOrEqual(frames.count, 12 * Self.guardSequences - 6, "expected the pan / zoom steps to be timed")
        XCTAssertLessThan(stats.p95, Self.maxFrameP95, "pan/zoom regressed: p95 step \(stats.p95) ms (guard \(Self.maxFrameP95) ms)")

        // Still responsive and consistent after the gestures.
        app.typeKey("0", modifierFlags: [.command, .shift]) // fit
        XCTAssertTrue(waitUntil(timeout: 5) { self.visibleCards.count > 0 })
        XCTAssertTrue(element(AccessibilityID.zoomLabel).exists)
    }
}

/// CA6 measurement (`make perf-ui` only; `make e2e-ui` skips this class). Reports, never judges: the numbers
/// go to the activity log, to attachments and to `$LIENZO_PERF_SUMMARY` (a file `make perf-ui` prints). The
/// only failures are missing data (no step timed), and `make perf-ui` never fails the build on them.
/// The CA6 budget is p95 ≤ 33 ms per step (`latencyBudget`, two frames at 60 Hz); docs/APP_NOTES.md keeps the
/// latest numbers. `make perf-ui` runs with test timeouts on, so a hung measurement fails after this allowance
/// instead of holding the mouse and keyboard.
final class PerformanceMeasurementUITests: CA6UITestCase {
    /// Each test (measure blocks with 3 + 1 iterations) takes about a minute; the allowance leaves room for a
    /// busy Mac and stops a hung run (`make perf-ui` passes `-test-timeouts-enabled YES`).
    override class var executionAllowance: TimeInterval { 300 }

    /// Appends `line` to the summary file `make perf-ui` prints (`TEST_RUNNER_LIENZO_PERF_SUMMARY`).
    private func report(_ line: String) {
        XCTContext.runActivity(named: line) { _ in }
        print("perf-ui: \(line)")
        Self.append(line, toFileIn: "LIENZO_PERF_SUMMARY")
    }

    /// Records `key=value` in the metrics file `make perf-ui` compares with docs/perf-baseline.txt
    /// (`TEST_RUNNER_LIENZO_PERF_METRICS`).
    private func metric(_ key: String, _ value: Double) {
        Self.append(String(format: "%@=%.1f", key, value), toFileIn: "LIENZO_PERF_METRICS")
    }

    private static func append(_ line: String, toFileIn variable: String) {
        guard let path = ProcessInfo.processInfo.environment[variable], !path.isEmpty else { return }
        if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
        guard let handle = FileHandle(forWritingAtPath: path) else { return }
        handle.seekToEndOfFile()
        handle.write(Data((line + "\n").utf8))
        try? handle.close()
    }

    func test_CA6_measureLaunchOnto500CardBoard() throws {
        let board = try seed500CardBoard()
        configure(app)

        let options = XCTMeasureOptions()
        options.iterationCount = 3
        // Time to the first frame: `waitUntilResponsive` intermittently reports no metric for an iteration
        // on macOS 26 ("Received unexpected number of metrics: 0"); responsiveness on the big board is
        // measured by `test_CA6_measurePanZoomLatencyOn500CardBoard`.
        var launches: [TimeInterval] = []
        measure(metrics: [XCTApplicationLaunchMetric()], options: options) {
            let start = Date()
            app.launch()
            launches.append(Date().timeIntervalSince(start))
        }
        let sorted = launches.sorted()
        if !sorted.isEmpty {
            report(String(format: "CA6 launch onto the 500-card board (until the app is idle): %d launches, median %.0f ms, worst %.0f ms",
                          sorted.count, sorted[sorted.count / 2] * 1000, (sorted.last ?? 0) * 1000))
            metric("launch_median_ms", sorted[sorted.count / 2] * 1000)
        }

        // After the measured launches: the board is open and rendered.
        if app.state != .runningForeground { app.launch() }
        XCTAssertTrue(canvas.waitForExistence(timeout: 20))
        waitForCurrentBoard(board)
        XCTAssertGreaterThan(visibleCards.count, 0, "no card rendered")
    }

    func test_CA6_measurePanZoomLatencyOn500CardBoard() throws {
        let board = try seed500CardBoard()
        let firstRender = launchOnto(board, maxFirstRender: 30)
        report(String(format: "CA6 first render of the 500-card board: %.0f ms", firstRender * 1000))
        metric("first_render_ms", firstRender * 1000)
        let center = zoomIntoCenter()
        XCTAssertTrue(latencyProbe.waitForExistence(timeout: uiTimeout), "the render latency probe is missing (LIENZO_EXPOSE_TIMINGS)")

        let before = Self.frameSamples(axText(latencyProbe)).total
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        measure(metrics: [XCTClockMetric(), XCTCPUMetric(application: app), XCTMemoryMetric(application: app)], options: options) {
            panAndZoom(around: center)
        }

        // Every step of the sequence (the measured iterations plus XCTest's extra first run).
        let frames = frames(since: before)
        guard !frames.isEmpty else { return XCTFail("no pan/zoom step was timed") }
        let stats = FrameStats(frames)
        report("CA6 pan/zoom on 500 cards: \(stats.summary)")
        report("CA6 verdict: \(stats.verdict)")
        metric("pan_zoom_median_ms", stats.median)
        metric("pan_zoom_p95_ms", stats.p95)
        metric("pan_zoom_over_frame_pct", stats.overOneFramePercent)
        let attachment = XCTAttachment(string: frames.map { String(format: "%.1f", $0) }.joined(separator: "\n"))
        attachment.name = "pan-zoom-step-ms"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
