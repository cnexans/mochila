import Foundation

// Clocks, randomness and backoff for the lifecycle engine (RFC «Connection lifecycle» 5). All three are injectable so
// tests drive time and jitter deterministically. Kotlin twin: SyncScheduling.kt (milliseconds instead of seconds).

/// A handle that cancels scheduled work. Idempotent.
public final class SyncCancellable: @unchecked Sendable {
    private let lock = NSLock()
    private var action: (() -> Void)?

    public init(_ cancel: @escaping () -> Void) {
        action = cancel
    }

    public func cancel() {
        let a: (() -> Void)? = lock.withLock {
            defer { action = nil }
            return action
        }
        a?()
    }
}

/// Monotonic time and delayed work.
public protocol SyncScheduler: AnyObject, Sendable {
    /// Seconds on a monotonic clock; only differences matter.
    var now: TimeInterval { get }
    func schedule(after seconds: TimeInterval, _ work: @escaping @Sendable () -> Void) -> SyncCancellable
}

/// Uptime and a global dispatch queue.
public final class SyncDispatchScheduler: SyncScheduler, @unchecked Sendable {
    private let queue: DispatchQueue

    public init(queue: DispatchQueue = .global(qos: .utility)) {
        self.queue = queue
    }

    public var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    public func schedule(after seconds: TimeInterval, _ work: @escaping @Sendable () -> Void) -> SyncCancellable {
        let item = DispatchWorkItem(block: work)
        queue.asyncAfter(deadline: .now() + max(0, seconds), execute: item)
        return SyncCancellable { item.cancel() }
    }
}

/// Virtual time for tests: work runs on the caller's thread inside `advance(by:)`, in deadline order.
public final class SyncManualScheduler: SyncScheduler, @unchecked Sendable {
    private struct Entry {
        var id: Int
        var at: TimeInterval
        var work: @Sendable () -> Void
    }

    private let lock = NSRecursiveLock()
    private var time: TimeInterval
    private var entries: [Entry] = []
    private var nextID = 0

    public init(now: TimeInterval = 0) {
        time = now
    }

    public var now: TimeInterval { lock.withLock { time } }

    /// Pending work items (not yet run or cancelled).
    public var pending: Int { lock.withLock { entries.count } }

    /// Deadlines of pending work, ascending.
    public var deadlines: [TimeInterval] { lock.withLock { entries.map(\.at).sorted() } }

    public func schedule(after seconds: TimeInterval, _ work: @escaping @Sendable () -> Void) -> SyncCancellable {
        let id: Int = lock.withLock {
            nextID += 1
            entries.append(Entry(id: nextID, at: time + max(0, seconds), work: work))
            return nextID
        }
        return SyncCancellable { [weak self] in
            guard let self else { return }
            self.lock.withLock { self.entries.removeAll { $0.id == id } }
        }
    }

    public func advance(by seconds: TimeInterval) {
        let target = lock.withLock { time + seconds }
        while true {
            let next: Entry? = lock.withLock {
                guard let i = entries.indices.filter({ entries[$0].at <= target })
                    .min(by: { (entries[$0].at, entries[$0].id) < (entries[$1].at, entries[$1].id) }) else { return nil }
                let e = entries.remove(at: i)
                time = max(time, e.at)
                return e
            }
            guard let next else { break }
            next.work()
        }
        lock.withLock { time = target }
    }
}

/// 64-bit randomness. `unit` maps to [0, 1) with 53 bits.
public protocol SyncRandom: AnyObject {
    func next() -> UInt64
}

extension SyncRandom {
    public func unit() -> Double { Double(next() >> 11) / 9_007_199_254_740_992.0 }

    /// `count` lowercase hex digits.
    public func hex(_ count: Int) -> String {
        var out = ""
        while out.count < count { out += String(next(), radix: 16).leftPadded(to: 16) }
        return String(out.prefix(count))
    }
}

extension String {
    fileprivate func leftPadded(to n: Int) -> String { count >= n ? self : String(repeating: "0", count: n - count) + self }
}

/// The system generator.
public final class SyncSystemRandom: SyncRandom, @unchecked Sendable {
    public init() {}
    public func next() -> UInt64 { UInt64.random(in: .min ... .max) }
}

/// SplitMix64: deterministic and identical in Swift and Kotlin, for tests.
public final class SyncSeededRandom: SyncRandom, @unchecked Sendable {
    private let lock = NSLock()
    private var state: UInt64

    public init(seed: UInt64) {
        state = seed
    }

    public func next() -> UInt64 {
        lock.withLock {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}

/// Bounded exponential backoff with jitter: attempt n waits within [ceiling·(1−jitter), ceiling] where
/// ceiling = min(cap, base·2^(n−1)). Manual sync ignores it.
public struct SyncBackoff: Equatable, Sendable {
    public var base: TimeInterval
    public var cap: TimeInterval
    /// Fraction of the ceiling that is randomized (0 = fixed, 1 = full jitter).
    public var jitter: Double

    public init(base: TimeInterval = 2, cap: TimeInterval = 300, jitter: Double = 0.5) {
        self.base = base
        self.cap = cap
        self.jitter = min(1, max(0, jitter))
    }

    public func ceiling(attempt: Int) -> TimeInterval {
        guard attempt > 0 else { return 0 }
        return min(cap, base * pow(2, Double(min(attempt - 1, 62))))
    }

    /// `unit` in [0, 1).
    public func delay(attempt: Int, unit: Double) -> TimeInterval {
        let c = ceiling(attempt: attempt)
        return c * (1 - jitter) + c * jitter * min(1, max(0, unit))
    }
}
