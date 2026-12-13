import Foundation
import LecturasCore
import LibretaCore

/// One loading batch (docs/SPEC.md «Import pipeline» Batch UI and status): a row per file with its status as it
/// changes, the header «n archivos · c cargados · o omitidos · f fallaron», and «Cancelar» (the file in progress rolls
/// back its current step; files not started become «Cancelado»).
@MainActor
final class ImportBatch: ObservableObject, Identifiable {
    struct Row: Identifiable, Hashable {
        let id: Int
        var path: String
        var name: String
        var result: ImportResult?
        var label: String { result?.label ?? "En espera" }
        var status: ImportStatus? { result?.status }
    }

    let id = UUID()
    @Published private(set) var rows: [Row]
    @Published private(set) var finished = false
    @Published private(set) var cancelling = false
    private var cancelFlag = CancelFlag()
    private var queued: [URL] = []
    private(set) var results: [ImportResult] = []

    init(files: [URL]) {
        rows = files.enumerated().map { Row(id: $0.offset, path: $0.element.path, name: $0.element.lastPathComponent, result: nil) }
    }

    var header: String {
        let done = rows.compactMap(\.result).filter { $0.status != .loading }
        if finished || done.count == rows.count { return ImportSummary(done).header }
        let s = ImportSummary(done)
        return "\(rows.count) \(rows.count == 1 ? "archivo" : "archivos") · \(s.added) \(s.added == 1 ? "cargado" : "cargados")…"
    }

    var title: String { finished ? (cancelling ? "Carga cancelada" : "Carga terminada") : "Cargando libros" }

    var progress: Double {
        guard !rows.isEmpty else { return 1 }
        return Double(rows.filter { $0.result != nil && $0.result?.status != .loading }.count) / Double(rows.count)
    }

    func cancel() {
        cancelling = true
        cancelFlag.set()
    }

    /// Files dropped while the batch runs join its end.
    func enqueue(_ urls: [URL]) {
        let more = Importer.collect(urls)
        let base = rows.count
        rows.append(contentsOf: more.enumerated().map { Row(id: base + $0.offset, path: $0.element.path, name: $0.element.lastPathComponent) })
        queued.append(contentsOf: more)
    }

    /// Runs the batch on `queue` with `library` (the worker connection). `completion` runs on the main actor.
    func run(library: Library, queue: DispatchQueue, completion: @escaping ([ImportResult]) -> Void) {
        let files = rows.map { URL(fileURLWithPath: $0.path) }
        let flag = cancelFlag
        let options = ImportOptions(rasterizer: CGPageRasterizer(), decoder: CGImageDecoder(), organizeOffline: true)
        queue.async { [weak self] in
            var all = Importer.run(library, paths: files, options: options, progress: { i, r in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.update(i, r) } }
            }, isCancelled: { flag.isSet })
            // Files enqueued while running.
            while true {
                let more: [URL] = DispatchQueue.main.sync { MainActor.assumeIsolated { self?.takeQueued() ?? [] } }
                if more.isEmpty { break }
                let base = all.count
                all += Importer.run(library, paths: more, options: options, progress: { i, r in
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.update(base + i, r) } }
                }, isCancelled: { flag.isSet })
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.results = all
                    self.finished = true
                    completion(all)
                }
            }
        }
    }

    private func takeQueued() -> [URL] {
        let q = queued
        queued = []
        return q
    }

    private func update(_ i: Int, _ r: ImportResult) {
        guard i < rows.count else { return }
        rows[i].result = r
    }

    func row(forBook id: String) -> Row? { rows.first { $0.result?.book?.id == id } }
}

/// A thread-safe flag.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
    func reset() { lock.lock(); value = false; lock.unlock() }
}

/// Background text indexing (docs/SPEC.md «Import pipeline» step 7, D9): two workers on their own connection, FIFO by
/// `added_at`, claims owned by `app:<launch id>`, resumable. A book can be opened while it indexes.
final class IndexingService: @unchecked Sendable {
    let location: LecturasLocation
    let clock: LibretaClock
    private let owner = "app:\(AppEnvironment.launchId)"
    private let lock = NSLock()
    private var running = 0
    private var started = false
    private let stop = CancelFlag()
    private var progressById: [String: (Int, Int)] = [:]
    /// Called on the main queue when a book finished (or progressed noticeably).
    var onChange: (@MainActor () -> Void)?
    static let workers = 2

    init(location: LecturasLocation, clock: LibretaClock) {
        self.location = location
        self.clock = clock
    }

    /// Indexing progress of a book being indexed now (units done, total).
    func progress(_ bookId: String) -> (Int, Int)? {
        lock.lock(); defer { lock.unlock() }
        return progressById[bookId]
    }

    func start() {
        lock.lock()
        let first = !started
        started = true
        lock.unlock()
        if first, let lib = try? Library(location: location, clock: clock, maintenance: false) {
            _ = try? Indexer(library: lib, owner: owner).releaseStaleClaims()
        }
        poke()
    }

    /// Starts workers when there may be pending books.
    func poke() {
        lock.lock()
        guard started, !stop.isSet else { lock.unlock(); return }
        let toStart = Self.workers - running
        running += max(0, toStart)
        lock.unlock()
        for _ in 0..<max(0, toStart) {
            Thread.detachNewThread { [weak self] in self?.workLoop() }
        }
    }

    func shutdown() { stop.set() }

    private func workLoop() {
        defer {
            lock.lock(); running -= 1; lock.unlock()
        }
        guard let lib = try? Library(location: location, clock: clock, maintenance: false) else { return }
        let indexer = Indexer(library: lib, owner: owner, recognizeScans: true)
        while !stop.isSet {
            guard let id = (try? indexer.claimNext()) ?? nil else { return }
            var lastNotify = Date()
            try? indexer.index(id, progress: { [weak self] done, total in
                guard let self else { return }
                self.lock.lock(); self.progressById[id] = (done, total); self.lock.unlock()
                if Date().timeIntervalSince(lastNotify) > 1.5 {
                    lastNotify = Date()
                    self.notify()
                }
            }, isCancelled: { [stop] in stop.isSet })
            lock.lock(); progressById[id] = nil; lock.unlock()
            notify()
        }
    }

    private func notify() {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.onChange?() }
        }
    }
}
