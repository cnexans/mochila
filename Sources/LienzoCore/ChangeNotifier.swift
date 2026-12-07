import Foundation

extension Notification.Name {
    /// In-process notification posted after every committed write; `object` = library path.
    public static let lienzoLibraryChanged = Notification.Name("dev.lienzo.changed")
}

/// Posts change notifications after commits.
public enum ChangeNotifier {
    /// Name of the cross-process (DistributedNotificationCenter) notification.
    public static let distributedName = "dev.lienzo.changed"

    /// Posts `dev.lienzo.changed` in-process (NotificationCenter.default) and, on macOS, through
    /// DistributedNotificationCenter with `object` = library path.
    public static func post(libraryPath: String) {
        NotificationCenter.default.post(name: .lienzoLibraryChanged, object: libraryPath)
        #if os(macOS)
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(distributedName), object: libraryPath, userInfo: nil, deliverImmediately: true)
        #endif
    }

    static func post(store: LienzoStore) {
        guard store.postsNotifications else { return }
        post(libraryPath: store.location.path)
    }
}

/// Watches the change log of a library and delivers new changes in order.
///
/// Wakes up on (1) the in-process notification, (2) the `dev.lienzo.changed` distributed
/// notification (macOS; delivered only while the main run loop runs — `RunLoop.main.run()` or an
/// app), and (3) a polling timer (default 200 ms) on `max(seq)`, which always works (also when the
/// main thread is parked in `dispatchMain()`).
///
/// Changes are delivered on `queue` in ascending seq order, at most `pageSize` per callback.
/// With `boardId`, only changes whose `affectedBoardIds` contain that board are delivered.
public final class ChangeObserver: @unchecked Sendable {
    public let store: LienzoStore
    public let boardId: String?
    public let pollInterval: TimeInterval
    private let queue: DispatchQueue
    private let handler: ([Change]) -> Void
    private let work = DispatchQueue(label: "dev.lienzo.ChangeObserver")
    private var timer: DispatchSourceTimer?
    private var tokens: [NSObjectProtocol] = []
    private var distributedToken: NSObjectProtocol?
    private var _lastSeq: Int
    private let lock = NSLock()
    public var pageSize = 500

    /// - Parameters:
    ///   - since: deliver changes with seq > since; nil = start from the current latest seq.
    ///   - queue: queue on which `handler` runs (default main).
    public init(store: LienzoStore, since: Int? = nil, boardId: String? = nil, pollInterval: TimeInterval = 0.2,
                queue: DispatchQueue = .main, handler: @escaping ([Change]) -> Void) {
        self.store = store
        self.boardId = boardId
        self.pollInterval = pollInterval
        self.queue = queue
        self.handler = handler
        self._lastSeq = since ?? ((try? store.latestSeq()) ?? 0)
    }

    deinit { stop() }

    /// Highest seq already delivered (or skipped by the board filter).
    public var lastSeq: Int {
        lock.lock(); defer { lock.unlock() }
        return _lastSeq
    }

    /// Starts observing (idempotent). Immediately checks for changes after `since`.
    public func start() {
        lock.lock()
        guard timer == nil else { lock.unlock(); return }
        let t = DispatchSource.makeTimerSource(queue: work)
        t.schedule(deadline: .now(), repeating: pollInterval, leeway: .milliseconds(20))
        t.setEventHandler { [weak self] in self?.poll() }
        timer = t
        let path = store.location.path
        tokens.append(NotificationCenter.default.addObserver(forName: .lienzoLibraryChanged, object: nil, queue: nil) { [weak self] n in
            guard (n.object as? String) == path else { return }
            self?.checkNow()
        })
        #if os(macOS)
        distributedToken = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(ChangeNotifier.distributedName), object: path, queue: nil) { [weak self] _ in
            self?.checkNow()
        }
        #endif
        lock.unlock()
        t.resume()
    }

    /// Stops observing (idempotent).
    public func stop() {
        lock.lock()
        timer?.cancel()
        timer = nil
        for t in tokens { NotificationCenter.default.removeObserver(t) }
        tokens.removeAll()
        #if os(macOS)
        if let d = distributedToken { DistributedNotificationCenter.default().removeObserver(d) }
        #endif
        distributedToken = nil
        lock.unlock()
    }

    /// Schedules an immediate check.
    public func checkNow() {
        work.async { [weak self] in self?.poll() }
    }

    /// Synchronously reads and returns new changes (advancing `lastSeq`) without calling the handler.
    /// Useful for tests and for clients that drive polling themselves.
    public func drain() throws -> [Change] {
        var all: [Change] = []
        while true {
            let since = lastSeq
            let page = try store.changes(since: since, limit: pageSize)
            guard let last = page.last else { break }
            lock.lock(); _lastSeq = max(_lastSeq, last.seq); lock.unlock()
            all += filter(page)
            if page.count < pageSize { break }
        }
        return all
    }

    private func filter(_ changes: [Change]) -> [Change] {
        guard let boardId else { return changes }
        return changes.filter { $0.affectedBoardIds.contains(boardId) }
    }

    private func poll() {
        guard let latest = try? store.latestSeq(), latest > lastSeq else { return }
        guard let changes = try? drain(), !changes.isEmpty else { return }
        var start = 0
        while start < changes.count {
            let page = Array(changes[start..<min(changes.count, start + pageSize)])
            queue.async { self.handler(page) }
            start += pageSize
        }
    }
}
