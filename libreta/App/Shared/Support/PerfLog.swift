import Foundation

/// Measurement log for `make perf-ui` (docs/APP_NOTES.md "Performance"). When the app is launched with
/// `LIBRETA_PERF_LOG=<directory>` it appends samples there; the UI test runner (same file, compiled into the test
/// bundle) reads them back. Users never set the variable, so nothing is recorded in normal use.
///
/// Files (one value per line, milliseconds):
/// - `frames.txt` — main-thread frame intervals while the canvas pans, scrolls or zooms;
/// - `ink-latency.txt` — input event → next frame presented, per wet-ink update;
/// - `open.txt` — notebook opening: open request → first page rendered on screen.
enum PerfLog {
    enum Series: String, CaseIterable {
        case frames, inkLatency = "ink-latency", open
        var fileName: String { rawValue + ".txt" }
    }

    static let environmentKey = "LIBRETA_PERF_LOG"

    /// The directory, when measuring.
    static var directory: URL? {
        guard let path = ProcessInfo.processInfo.environment[environmentKey], !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    static var isEnabled: Bool { directory != nil }

    private static let queue = DispatchQueue(label: "dev.libreta.perflog")
    private static var buffers: [Series: [Double]] = [:]

    /// Records one sample (buffered; written by `flush` or every 64 samples).
    static func record(_ series: Series, _ milliseconds: Double) {
        guard isEnabled, milliseconds.isFinite else { return }
        queue.async {
            buffers[series, default: []].append(milliseconds)
            if buffers[series]!.count >= 64 { write(series) }
        }
    }

    /// Writes every buffered sample now (also called when the app resigns active and before it quits).
    static func flush() {
        guard isEnabled else { return }
        queue.sync { for s in Series.allCases { write(s) } }
    }

    private static func write(_ series: Series) {
        guard let dir = directory, let samples = buffers[series], !samples.isEmpty else { return }
        buffers[series] = []
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(series.fileName)
        let text = samples.map { String(format: "%.3f", $0) }.joined(separator: "\n") + "\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            try? handle.close()
        } else {
            try? Data(text.utf8).write(to: url)
        }
    }

    // MARK: Reading (UI test runner)

    static func read(_ series: Series, in directory: URL) -> [Double] {
        guard let text = try? String(contentsOf: directory.appendingPathComponent(series.fileName), encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { Double($0) }
    }

    /// The `p`-th percentile (0…100, nearest rank) of `samples`.
    static func percentile(_ samples: [Double], _ p: Double) -> Double? {
        guard !samples.isEmpty else { return nil }
        let sorted = samples.sorted()
        let rank = Int((p / 100 * Double(sorted.count)).rounded(.up))
        return sorted[min(max(rank, 1), sorted.count) - 1]
    }
}
