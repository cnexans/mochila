import Foundation
import SwiftUI

/// Profiling aid for CA6 (docs/APP_NOTES.md "CA6"): with `LIENZO_PERF_AUTOPILOT=<file>` and
/// `LIENZO_EXPOSE_TIMINGS=1` the app plays the pan / zoom sequence of `PerformanceUITests` by itself (same
/// `AppModel.pan` / `zoomIn` / `zoomOut` calls the event monitor makes, no synthesized events, so it does not
/// take the mouse) once the board is on screen, then writes the `RenderLatencyProbe` samples to `<file>` (one
/// millisecond value per line) and quits. Useful under Instruments and to compare builds quickly; the CA6
/// measurement itself stays `make perf-ui` (real input events through XCUITest). Users never get it.
@MainActor
enum PerfAutopilot {
    static var outputPath: String? {
        let path = ProcessInfo.processInfo.environment["LIENZO_PERF_AUTOPILOT"] ?? ""
        return path.isEmpty || !RenderLatencyProbe.isEnabled ? nil : path
    }

    /// Repetitions of the 12-step sequence (`LIENZO_PERF_AUTOPILOT_RUNS`, default 4).
    static var runs: Int { Int(ProcessInfo.processInfo.environment["LIENZO_PERF_AUTOPILOT_RUNS"] ?? "") ?? 4 }

    static func startIfEnabled(_ app: AppModel) {
        guard let path = outputPath else { return }
        Task { @MainActor in
            // Wait for the board and the canvas size, then for the first render to settle.
            while app.document.items.isEmpty || app.canvas.canvasSize == .zero {
                try? await Task.sleep(for: .milliseconds(100))
            }
            try? await Task.sleep(for: .seconds(2))
            let center = app.canvas.screenCenter
            // `seed500CardBoard` opens zoomed to fit; zoom in to a working zoom like the UI test does.
            for _ in 0..<4 {
                app.zoomIn(around: center)
                try? await Task.sleep(for: .milliseconds(400))
            }
            try? await Task.sleep(for: .seconds(1))
            let before = RenderLatencyProbe.shared.totalSamples
            for _ in 0..<runs {
                for (dx, dy) in [(-400.0, 0.0), (0.0, -300.0), (400.0, 0.0), (0.0, 300.0), (-250.0, -250.0), (250.0, 250.0)] {
                    app.pan(by: CGSize(width: dx, height: dy))
                    try? await Task.sleep(for: .milliseconds(350))
                }
                for _ in 0..<3 {
                    app.zoomOut(around: center)
                    try? await Task.sleep(for: .milliseconds(350))
                }
                for _ in 0..<3 {
                    app.zoomIn(around: center)
                    try? await Task.sleep(for: .milliseconds(350))
                }
            }
            try? await Task.sleep(for: .milliseconds(500))
            let samples = RenderLatencyProbe.shared.samples(since: before)
            let text = samples.map { String(format: "%.1f", $0) }.joined(separator: "\n") + "\n"
            try? text.write(toFile: path, atomically: true, encoding: .utf8)
            exit(0)
        }
    }
}
