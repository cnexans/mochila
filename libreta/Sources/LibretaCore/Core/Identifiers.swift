import Foundation

/// Random ids: 16 characters of a 32-symbol alphabet without ambiguous glyphs (no `l`, `o`, `0`, `1`), i.e.
/// 80 random bits. Used for folders, notebooks, pages and elements. Assets use their sha256 (64 hex chars).
public enum IDGenerator {
    public static let alphabet = Array("abcdefghijkmnpqrstuvwxyz23456789")
    public static let length = 16

    public static func make() -> String {
        var rng = SystemRandomNumberGenerator()
        return make(using: &rng)
    }

    public static func make<R: RandomNumberGenerator>(using rng: inout R) -> String {
        String((0..<length).map { _ in alphabet[Int(rng.next(upperBound: UInt64(alphabet.count)))] })
    }

    /// True when `s` is a well-formed id (16 characters of the alphabet).
    public static func isID(_ s: String) -> Bool {
        s.count == length && s.allSatisfy { alphabet.contains($0) }
    }

    /// True when `s` is a sha256 asset id (64 lowercase hex characters).
    public static func isAssetID(_ s: String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }
}

/// Clock used by the store: milliseconds since the Unix epoch (UTC). Tests and conformance runs inject a fixed clock.
public struct LibretaClock: Sendable {
    public let now: @Sendable () -> Int64

    public init(now: @escaping @Sendable () -> Int64) { self.now = now }

    public static let system = LibretaClock { Int64((Date().timeIntervalSince1970 * 1000).rounded(.down)) }

    /// A clock that starts at `start` and advances `step` ms per reading (deterministic tests).
    public static func stepping(from start: Int64, step: Int64 = 1) -> LibretaClock {
        let box = AtomicCounter(start)
        return LibretaClock { box.next(step) }
    }
}

final class AtomicCounter: @unchecked Sendable {
    private var value: Int64
    private let lock = NSLock()
    init(_ v: Int64) { value = v }
    func next(_ step: Int64) -> Int64 {
        lock.lock(); defer { lock.unlock() }
        let v = value
        value += step
        return v
    }
}

/// Milliseconds in one day; trash retention is `Trash.retentionDays` of these.
public let millisecondsPerDay: Int64 = 86_400_000
