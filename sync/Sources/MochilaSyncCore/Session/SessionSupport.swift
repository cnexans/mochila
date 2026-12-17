import Foundation

/// Time for the session engine: wall-clock stamps for display and the idle timer. Tests inject `SyncManualClock`.
public protocol SyncClock: AnyObject, Sendable {
    func now() -> Date
    /// Suspends for `seconds`; may return early only by throwing `CancellationError`.
    func sleep(seconds: TimeInterval) async throws
}

public final class SyncSystemClock: SyncClock, @unchecked Sendable {
    public init() {}
    public func now() -> Date { Date() }
    public func sleep(seconds: TimeInterval) async throws {
        try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
    }
}

/// A clock that only moves when `advance` is called; sleepers wake when their deadline passes.
public final class SyncManualClock: SyncClock, @unchecked Sendable {
    private let lock = NSLock()
    private var current: TimeInterval
    private var sleepers: [(deadline: TimeInterval, continuation: CheckedContinuation<Void, Never>)] = []

    public init(start: Date = Date(timeIntervalSince1970: 1_800_000_000)) {
        current = start.timeIntervalSince1970
    }

    public func now() -> Date { lock.withLock { Date(timeIntervalSince1970: current) } }

    public var sleeperCount: Int { lock.withLock { sleepers.count } }

    public func sleep(seconds: TimeInterval) async throws {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            lock.withLock { sleepers.append((current + seconds, c)) }
        }
    }

    public func advance(seconds: TimeInterval) {
        let due: [CheckedContinuation<Void, Never>] = lock.withLock {
            current += seconds
            let ready = sleepers.filter { $0.deadline <= current }
            sleepers.removeAll { $0.deadline <= current }
            return ready.map(\.continuation)
        }
        due.forEach { $0.resume() }
    }
}

/// Deterministic UUIDs for fixtures and transcripts: SHA-256 of `prefix + n` formatted 8-4-4-4-12, n = 1, 2, …
public final class SyncSequentialIDs: @unchecked Sendable {
    private let lock = NSLock()
    private let prefix: String
    private var n = 0

    public init(prefix: String) { self.prefix = prefix }

    public func next() -> WireUUID {
        let k: Int = lock.withLock { n += 1; return n }
        return SyncIDs.label(prefix + String(k))
    }
}

public enum SyncIDs {
    /// The first 32 hex digits of SHA-256(label) as a UUID (the corpus labelling rule).
    public static func label(_ label: String) -> WireUUID {
        let h = Array(SHA256Hex.digest(of: Data(label.utf8)).string)
        return WireUUID(String(h[0..<8]) + "-" + String(h[8..<12]) + "-" + String(h[12..<16]) + "-" + String(h[16..<20])
                        + "-" + String(h[20..<32]))!
    }

    /// The operation ID of a plan: stable for the same sender, document, base, head and mode, so a retry after a lost
    /// acknowledgment reuses it and the receiver replays its receipt (RFC «Incremental transfer and recovery»).
    public static func plan(author: WireUUID, doc: WireUUID, base: WireUUID?, head: WireUUID, mode: SyncPlanMode) -> WireUUID {
        label("plan:\(author.string):\(doc.string):\(base?.string ?? "-"):\(head.string):\(mode.rawValue)")
    }

    /// The all-zero UUID: SCOPE and DONE use it when this device holds no agreement with the peer.
    public static let none = WireUUID("00000000-0000-0000-0000-000000000000")!
}

/// Frames read ahead from a transport, so that waiting for the next one can time out without cancelling the read.
/// Bounded: once `capacity` frames wait, `push` suspends the reader until the engine takes one (backpressure), so a
/// peer cannot make this device buffer frames while it writes to disk, SQLite or waits on a decision.
final class SyncMailbox: @unchecked Sendable {
    enum Item { case frame(SyncFrame), end, failure(Error), timeout, cancelled }

    /// At most this many frames are read ahead (each at most 256 KiB + 1).
    static let defaultCapacity = 8

    private let lock = NSLock()
    private let capacity: Int
    private var queue: [Item] = []
    private var waiter: CheckedContinuation<Item, Never>?
    private var space: CheckedContinuation<Void, Never>?
    private var token = 0
    private var cancelled = false

    init(capacity: Int = SyncMailbox.defaultCapacity) { self.capacity = max(1, capacity) }

    /// Frames read ahead and not yet taken (tests).
    var queued: Int { lock.withLock { queue.count } }

    func push(_ item: Item) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let ready: Bool = lock.withLock {
                if cancelled || waiter != nil || queue.count < capacity { return true }
                space = c
                return false
            }
            if ready { c.resume() }
        }
        let w: CheckedContinuation<Item, Never>? = lock.withLock {
            if cancelled { return nil }
            if let w = waiter {
                waiter = nil
                return w
            }
            queue.append(item)
            return nil
        }
        w?.resume(returning: item)
    }

    private func take() -> Item? {
        let (item, s): (Item?, CheckedContinuation<Void, Never>?) = lock.withLock {
            guard !queue.isEmpty else { return (nil, nil) }
            let item = queue.removeFirst()
            defer { space = nil }
            return (item, space)
        }
        s?.resume()
        return item
    }

    func cancel() {
        let (w, s): (CheckedContinuation<Item, Never>?, CheckedContinuation<Void, Never>?) = lock.withLock {
            cancelled = true
            defer { waiter = nil; space = nil }
            return (waiter, space)
        }
        w?.resume(returning: .cancelled)
        s?.resume()
    }

    /// The next item; `.timeout` once the clock passes `timeout` seconds without one.
    func next(clock: SyncClock, timeout: TimeInterval) async -> Item {
        let mine: Int? = lock.withLock {
            if cancelled { return nil }
            if !queue.isEmpty { return -1 }
            token += 1
            return token
        }
        guard let mine else { return .cancelled }
        if mine == -1, let item = take() { return item }
        let timer = Task { [weak self] in
            do { try await clock.sleep(seconds: timeout) } catch { return }
            self?.expire(mine)
        }
        defer { timer.cancel() }
        return await withCheckedContinuation { (c: CheckedContinuation<Item, Never>) in
            let (ready, s): (Item?, CheckedContinuation<Void, Never>?) = lock.withLock {
                if cancelled { return (.cancelled, nil) }
                if !queue.isEmpty {
                    defer { space = nil }
                    return (queue.removeFirst(), space)
                }
                if token != mine { return (.timeout, nil) }
                waiter = c
                return (nil, nil)
            }
            s?.resume()
            if let ready { c.resume(returning: ready) }
        }
    }

    private func expire(_ t: Int) {
        let w: CheckedContinuation<Item, Never>? = lock.withLock {
            guard token == t else { return nil }
            token += 1
            defer { waiter = nil }
            return waiter
        }
        w?.resume(returning: .timeout)
    }
}

/// Wraps a transport and injects faults for tests (M04): close after N frames sent, corrupt a binary byte, drop the
/// first frame of a message type, or delay every send.
public final class SyncFaultTransport: SyncTransport, @unchecked Sendable {
    public struct Faults: Sendable {
        /// Close the connection instead of sending frame number N (0-based, counting this side's frames).
        public var closeBeforeSend: Int?
        /// Flip one bit of the first byte of the binary frame number N sent by this side.
        public var corruptBinary: Int?
        /// Close instead of sending the first JSON frame of this message type.
        public var closeBeforeType: SyncMessageType?
        /// Close instead of sending the binary frame number N (0-based) of this side.
        public var closeBeforeBinary: Int?
        /// Replaces each JSON message before it is sent (a misbehaving peer).
        public var rewrite: (@Sendable (SyncMessage) -> SyncMessage)?
        /// Close instead of sending the first frame for which this returns true.
        public var closeWhen: (@Sendable (SyncFrame) -> Bool)?
        public var delayNanoseconds: UInt64

        public init(closeBeforeSend: Int? = nil, corruptBinary: Int? = nil, closeBeforeType: SyncMessageType? = nil,
                    closeBeforeBinary: Int? = nil, rewrite: (@Sendable (SyncMessage) -> SyncMessage)? = nil,
                    closeWhen: (@Sendable (SyncFrame) -> Bool)? = nil, delayNanoseconds: UInt64 = 0) {
            self.closeWhen = closeWhen
            self.closeBeforeSend = closeBeforeSend
            self.corruptBinary = corruptBinary
            self.closeBeforeType = closeBeforeType
            self.closeBeforeBinary = closeBeforeBinary
            self.rewrite = rewrite
            self.delayNanoseconds = delayNanoseconds
        }
    }

    public let inner: SyncTransport
    public var faults: Faults
    private let lock = NSLock()
    private var sent = 0
    private var binaries = 0
    /// Every frame this side handed to the inner transport, in order.
    public private(set) var log: [SyncFrame] = []

    public init(_ inner: SyncTransport, faults: Faults = Faults()) {
        self.inner = inner
        self.faults = faults
    }

    public var role: SyncRole { inner.role }
    public var peerPin: SHA256Hex { inner.peerPin }

    public func send(_ frame: SyncFrame) async throws {
        if faults.delayNanoseconds > 0 { try? await Task.sleep(nanoseconds: faults.delayNanoseconds) }
        var out = frame
        if frame.kind == .json, let rewrite = faults.rewrite, let m = try? SyncMessageCodec.decode(frame.body) {
            out = try SyncMessageCodec.frame(rewrite(m))
        }
        let action: Int = lock.withLock {
            defer { sent += 1 }
            if faults.closeBeforeSend == sent { return 1 }
            if let when = faults.closeWhen, when(frame) { return 1 }
            if frame.kind == .json, let t = faults.closeBeforeType, (try? SyncMessageCodec.decode(frame.body))?.type == t {
                return 1
            }
            if frame.kind == .binary {
                defer { binaries += 1 }
                if faults.closeBeforeBinary == binaries { return 1 }
                if faults.corruptBinary == binaries { return 2 }
            }
            return 0
        }
        if action == 1 {
            inner.close()
            throw SyncTransportError.closed
        }
        if action == 2 {
            var body = frame.body
            body[body.startIndex] ^= 0x01
            out = try SyncFrame(kind: .binary, body: body)
        }
        try await inner.send(out)
        lock.withLock { log.append(out) }
    }

    public func receive() async throws -> SyncFrame? { try await inner.receive() }
    public func close() { inner.close() }
}

/// Frames on their way to the peer, written in order by one writer task, so the engine never blocks in `send` while
/// the peer is blocked sending to it: both sides post their bulk lists (ROOTS, SUBSCRIBE, HEADS, PLAN and OBJECTS) and
/// go on reading, which drains the other side's writer. Only binary frames wait for their write (backpressure while
/// streaming an object from disk); that wait ends the round when the writer makes no progress for the idle timeout.
final class SyncOutbox: @unchecked Sendable {
    private let transport: SyncTransport
    private let lock = NSLock()
    private var queue: [SyncFrame] = []
    private var posted = 0
    private var written = 0
    private var writing = false
    private var failure: Error?
    private var waiters: [Int: CheckedContinuation<Bool, Never>] = [:]
    private var nextWaiter = 0
    private var expired: Set<Int> = []

    init(transport: SyncTransport) { self.transport = transport }

    /// Frames written so far.
    var progress: Int { lock.withLock { written } }
    /// True while frames wait to be written and the writer has not failed.
    var backlogged: Bool { lock.withLock { failure == nil && written < posted } }

    /// Queues a frame and returns its sequence number. Throws the writer's failure once the transport failed.
    @discardableResult
    func post(_ frame: SyncFrame) throws -> Int {
        let (seq, start): (Int, Bool) = try lock.withLock {
            if let failure { throw failure }
            queue.append(frame)
            posted += 1
            defer { writing = true }
            return (posted, !writing)
        }
        if start { Task { await self.drainLoop() } }
        return seq
    }

    private func drainLoop() async {
        while true {
            let next: SyncFrame? = lock.withLock {
                if queue.isEmpty || failure != nil { writing = false; return nil }
                return queue.removeFirst()
            }
            guard let next else { return }
            do {
                try await transport.send(next)
                lock.withLock { written += 1 }
            } catch {
                lock.withLock { failure = error; queue = [] }
            }
            wakeAll()
        }
    }

    private func wakeAll() {
        let all: [CheckedContinuation<Bool, Never>] = lock.withLock {
            defer { waiters = [:] }
            return Array(waiters.values)
        }
        all.forEach { $0.resume(returning: false) }
    }

    private func expire(_ id: Int) {
        let c: CheckedContinuation<Bool, Never>? = lock.withLock {
            if let c = waiters.removeValue(forKey: id) { return c }
            expired.insert(id)
            return nil
        }
        c?.resume(returning: true)
    }

    /// Waits until frame `seq` (default: everything posted) is written. Throws the writer's failure, or
    /// `SyncTransportError.timedOut` once no frame was written for `timeout` seconds.
    func flush(through seq: Int? = nil, clock: SyncClock, timeout: TimeInterval) async throws {
        while true {
            let (target, mark): (Int, Int) = try lock.withLock {
                if let failure { throw failure }
                return (seq ?? posted, written)
            }
            if mark >= target { return }
            let id: Int = lock.withLock { nextWaiter += 1; return nextWaiter }
            let timer = Task { [weak self] in
                do { try await clock.sleep(seconds: timeout) } catch { return }
                self?.expire(id)
            }
            let timedOut = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                let ready: Bool? = lock.withLock {
                    if expired.remove(id) != nil { return true }
                    if written != mark || failure != nil { return false }
                    waiters[id] = c
                    return nil
                }
                if let ready { c.resume(returning: ready) }
            }
            timer.cancel()
            lock.withLock { _ = expired.remove(id) }
            if timedOut, lock.withLock({ written == mark && failure == nil }) { throw SyncTransportError.timedOut }
        }
    }
}
