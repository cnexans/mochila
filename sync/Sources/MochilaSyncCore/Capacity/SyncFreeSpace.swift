import Foundation

/// Free space on the volume holding `url` as the OS reports it for important (user-initiated) writes
/// (`volumeAvailableCapacityForImportantUsage`). Purgeable space the OS can reclaim counts as free. Android uses
/// `StatFsFreeSpaceProvider` in sync-android; the JVM uses `SyncFileFreeSpace`.
public final class SyncVolumeFreeSpace: SyncFreeSpaceProvider {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func freeBytes() throws -> Int {
        var probe = url
        // The library file may not exist yet; ask for its directory instead.
        if !FileManager.default.fileExists(atPath: probe.path) { probe = probe.deletingLastPathComponent() }
        let values = try probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey,
                                                        .volumeAvailableCapacityKey])
        if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
            return Int(clamping: important)
        }
        return values.volumeAvailableCapacity ?? 0
    }
}

/// A fixed answer for tests, previews and fixtures.
public final class SyncFixedFreeSpace: SyncFreeSpaceProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: Int

    public init(bytes: Int) {
        self.bytes = bytes
    }

    public var value: Int {
        get { lock.withLock { bytes } }
        set { lock.withLock { bytes = newValue } }
    }

    public func freeBytes() throws -> Int { value }
}

/// Wraps a real provider with an optional override. The e2e harness sets the override in Debug builds under
/// `MOCHILA_SYNC_E2E=1` (a test-environment substitute, never product behavior); nil reads the real volume.
public final class SyncFreeSpaceOverride: SyncFreeSpaceProvider, @unchecked Sendable {
    private let base: SyncFreeSpaceProvider
    private let lock = NSLock()
    private var forced: Int?

    public init(base: SyncFreeSpaceProvider, override: Int? = nil) {
        self.base = base
        forced = override
    }

    public var override: Int? {
        get { lock.withLock { forced } }
        set { lock.withLock { forced = newValue } }
    }

    public func freeBytes() throws -> Int {
        if let forced = override { return forced }
        return try base.freeBytes()
    }
}
