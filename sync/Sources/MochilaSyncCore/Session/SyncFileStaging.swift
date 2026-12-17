import CryptoKit
import Foundation

/// Objects of incoming plans staged as private files `<hash>.part` under the session's staging directory (RFC
/// «Incremental transfer and recovery»). Only fully verified objects are visible through `SyncStaging`; partial files
/// back the verified prefix recorded in `mochila_sync_pending`. Kotlin twin: `SyncFileStaging`.
public final class SyncFileStaging: SyncStaging {
    public let directory: URL
    private var verified: Set<SHA256Hex> = []

    public init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public func url(_ hash: SHA256Hex) -> URL { directory.appendingPathComponent(SQLSyncStore.stagedName(hash)) }

    /// Removes staged files that no pending transfer references (orphans of a crash or a finished plan).
    public func removeOrphans(keeping hashes: Set<SHA256Hex>) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasSuffix(".part") {
            let hash = SHA256Hex(String(name.dropLast(5)))
            if hash == nil || !hashes.contains(hash!) { try? FileManager.default.removeItem(at: directory.appendingPathComponent(name)) }
        }
    }

    /// Length of the staged prefix on disk (0 when missing).
    public func stagedLength(_ hash: SHA256Hex) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: url(hash).path))?[.size] as? NSNumber)?.intValue ?? 0
    }

    /// Opens the staged file truncated to `offset` for appending.
    func open(_ hash: SHA256Hex, at offset: Int) throws -> FileHandle {
        let u = url(hash)
        if !FileManager.default.fileExists(atPath: u.path) { FileManager.default.createFile(atPath: u.path, contents: nil) }
        let h = try FileHandle(forWritingTo: u)
        try h.truncate(atOffset: UInt64(offset))
        try h.seekToEnd()
        return h
    }

    /// SHA-256 of the whole staged file, read in 1 MiB chunks (assets can be hundreds of MB).
    func digest(_ hash: SHA256Hex) throws -> SHA256Hex {
        let h = try FileHandle(forReadingFrom: url(hash))
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try h.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return SHA256Hex(hasher.finalize().map { String(format: "%02x", $0) }.joined())!
    }

    func markVerified(_ hash: SHA256Hex) { verified.insert(hash) }

    public func remove(_ hash: SHA256Hex) {
        verified.remove(hash)
        try? FileManager.default.removeItem(at: url(hash))
    }

    public func contains(_ hash: SHA256Hex) -> Bool { verified.contains(hash) }

    public func data(_ hash: SHA256Hex) throws -> Data {
        guard verified.contains(hash) else { throw SyncAdapterError(.invalidObject, "staging") }
        return try Data(contentsOf: url(hash))
    }

    public func fileURL(_ hash: SHA256Hex) throws -> URL {
        guard verified.contains(hash) else { throw SyncAdapterError(.invalidObject, "staging") }
        return url(hash)
    }
}
