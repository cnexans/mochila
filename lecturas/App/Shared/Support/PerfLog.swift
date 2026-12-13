import Foundation

/// Measurement log for `make perf-ui` (docs/APP_NOTES.md «Performance»). When the app is launched with
/// `LECTURAS_PERF_LOG=<directory>` it appends samples there; the UI test runner (same file, compiled into the test
/// bundle) reads them back. Users never set the variable, so nothing is recorded in normal use.
///
/// Files (one value per line, milliseconds):
/// - `focus-frames.txt` — frame intervals while the Focus carousel moves;
/// - `open.txt` — «Leer» tapped → first page drawn on screen;
/// - `turn.txt` — page turn request → the new page drawn;
/// - `library.txt` — the library model starts loading → first frame of Focus (once per launch);
/// - `epub-open.txt` — an EPUB's package, table of contents and progression counts read (off the main thread).
enum PerfLog {
    enum Series: String, CaseIterable {
        case focusFrames = "focus-frames", open, turn, library, epubOpen = "epub-open"
        var fileName: String { rawValue + ".txt" }
    }

    static let environmentKey = "LECTURAS_PERF_LOG"

    static var directory: URL? {
        guard let path = ProcessInfo.processInfo.environment[environmentKey], !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    static var isEnabled: Bool { directory != nil }

    /// The library model started loading (once per launch): the start of the `library` sample.
    private static var libraryStart: Date?
    private static var libraryRecorded = false

    static func libraryOpening() {
        guard isEnabled, libraryStart == nil else { return }
        libraryStart = Date()
    }

    /// Focus drew its first frame: records library opening → first Focus frame (the next main-loop turn, after the
    /// frame is committed), once.
    static func focusFirstFrame() {
        guard isEnabled, !libraryRecorded, let start = libraryStart else { return }
        libraryRecorded = true
        DispatchQueue.main.async { record(.library, Date().timeIntervalSince(start) * 1000); flush() }
    }

    private static let queue = DispatchQueue(label: "dev.lecturas.perflog")
    private static var buffers: [Series: [Double]] = [:]

    static func record(_ series: Series, _ milliseconds: Double) {
        guard isEnabled, milliseconds.isFinite else { return }
        queue.async {
            buffers[series, default: []].append(milliseconds)
            if buffers[series]!.count >= 64 { write(series) }
        }
    }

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

    /// The `p`-th percentile (0…100, nearest rank).
    static func percentile(_ samples: [Double], _ p: Double) -> Double? {
        guard !samples.isEmpty else { return nil }
        let sorted = samples.sorted()
        let rank = Int((p / 100 * Double(sorted.count)).rounded(.up))
        return sorted[min(max(rank, 1), sorted.count) - 1]
    }
}
