import Foundation
import MochilaSyncCore

/// Mapping kinds of the engine ID table for Libreta rows (RFC: wire-to-local mappings independent of native IDs).
public enum LibretaSyncKind {
    public static let library = "library"
    public static let folder = "folder"
    public static let notebook = "notebook"
    public static let page = "page"
    public static let element = "element"
}

/// The engine's logical ID table as the adapter sees it. `SyncStore` provides exactly these calls
/// (`SyncStoreIDMap` forwards them); tests and the CLI use `LibretaMemoryIDMap`.
public protocol LibretaSyncIDMap: AnyObject {
    func logicalID(kind: String, local: String) throws -> WireUUID?
    func localID(kind: String, logical: WireUUID) throws -> String?
    func map(kind: String, local: String, logical: WireUUID) throws
}

/// Forwards to the engine store, so mappings commit in the engine transaction.
public final class SyncStoreIDMap: LibretaSyncIDMap {
    public let store: SyncStore
    public init(store: SyncStore) { self.store = store }
    public func logicalID(kind: String, local: String) throws -> WireUUID? { try store.logicalID(kind: kind, local: local) }
    public func localID(kind: String, logical: WireUUID) throws -> String? { try store.localID(kind: kind, logical: logical) }
    public func map(kind: String, local: String, logical: WireUUID) throws { try store.map(kind: kind, local: local, logical: logical) }
}

/// In-memory mapping for tests and the debug CLI. Not durable.
public final class LibretaMemoryIDMap: LibretaSyncIDMap {
    private var forward: [String: WireUUID] = [:]
    private var backward: [String: String] = [:]
    private let lock = NSLock()

    public init() {}

    public func logicalID(kind: String, local: String) throws -> WireUUID? {
        lock.lock(); defer { lock.unlock() }
        return forward[kind + "\u{0}" + local]
    }

    public func localID(kind: String, logical: WireUUID) throws -> String? {
        lock.lock(); defer { lock.unlock() }
        return backward[kind + "\u{0}" + logical.string]
    }

    public func map(kind: String, local: String, logical: WireUUID) throws {
        lock.lock(); defer { lock.unlock() }
        forward[kind + "\u{0}" + local] = logical
        backward[kind + "\u{0}" + logical.string] = local
    }

    public var count: Int {
        lock.lock(); defer { lock.unlock() }
        return forward.count
    }
}

/// Allocates new logical IDs. `random` in production; `sequence` gives `00000000-0000-4000-8000-%012d` in call order
/// (fixtures, same in Swift and Kotlin).
public final class LibretaSyncIDAllocator {
    private let next: () -> WireUUID
    public init(_ next: @escaping () -> WireUUID) { self.next = next }
    public func allocate() -> WireUUID { next() }

    public static var random: LibretaSyncIDAllocator { LibretaSyncIDAllocator { WireUUID.random() } }

    public static func sequence(start: Int = 1) -> LibretaSyncIDAllocator {
        var n = start
        let lock = NSLock()
        return LibretaSyncIDAllocator {
            lock.lock(); defer { lock.unlock() }
            defer { n += 1 }
            return WireUUID(String(format: "00000000-0000-4000-8000-%012d", n))!
        }
    }

    /// The ID derived from `text` (first 32 hex digits of its SHA-256, 8-4-4-4-12): `libreta.pdf.v1` records.
    public static func derived(_ text: String) -> WireUUID {
        let h = Array(SHA256Hex.digest(of: Data(text.utf8)).string.prefix(32))
        let s = String(h[0..<8]) + "-" + String(h[8..<12]) + "-" + String(h[12..<16]) + "-" + String(h[16..<20]) + "-"
            + String(h[20..<32])
        return WireUUID(s)!
    }
}
