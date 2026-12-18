import Foundation
import MochilaSyncCore

/// A `SyncTrustStore` kept in memory and, when `file` is set, in a JSON file (CLI, interop peer and tests only; the
/// apps keep peers in `mochila_sync_peers` through `SyncStore`). The file holds pins, installation IDs, aliases and
/// platforms, so it is written with mode 0600. Twin: SyncTrustFile in :net, same file layout.
public final class SyncTrustFile: SyncTrustStore, @unchecked Sendable {
    public let file: URL?
    private let lock = NSLock()
    private var byPin: [SHA256Hex: SyncPeer] = [:]

    public init(file: URL? = nil) throws {
        self.file = file
        if let file, let data = try? Data(contentsOf: file) {
            let json = try StrictJSON.parse(data)
            guard case .array(let items) = json else { throw SyncTransportError.failed(reason: "trust file") }
            for item in items {
                guard case .object(let members) = item else { throw SyncTransportError.failed(reason: "trust file") }
                var fields: [String: SyncJSON] = [:]
                members.forEach { fields[$0.key] = $0.value }
                guard case .string(let pinText) = fields["pin"], let pin = SHA256Hex(pinText),
                      case .string(let installationText) = fields["installation"], let installation = WireUUID(installationText),
                      case .string(let name) = fields["name"],
                      case .string(let platformText) = fields["platform"], let platform = SyncPlatform(rawValue: platformText),
                      case .int(let paired) = fields["pairedAt"]
                else { throw SyncTransportError.failed(reason: "trust file") }
                byPin[pin] = SyncPeer(pin: pin, installation: installation, name: name, platform: platform,
                                      pairedAt: Date(timeIntervalSince1970: TimeInterval(paired)))
            }
        }
    }

    public func peer(pin: SHA256Hex) throws -> SyncPeer? { lock.withLock { byPin[pin] } }

    public func peers() throws -> [SyncPeer] { lock.withLock { byPin.values.sorted { $0.pin < $1.pin } } }

    public func trust(_ peer: SyncPeer) throws {
        lock.withLock { byPin[peer.pin] = peer }
        try save()
    }

    public func forget(pin: SHA256Hex) throws {
        _ = lock.withLock { byPin.removeValue(forKey: pin) }
        try save()
    }

    public func isTrusted(_ pin: SHA256Hex) -> Bool { lock.withLock { byPin[pin] != nil } }

    private func save() throws {
        guard let file else { return }
        let items: [SyncJSON] = try peers().map { peer in
            .object([SyncJSONMember("pin", .string(peer.pin.string)),
                     SyncJSONMember("installation", .string(peer.installation.string)),
                     SyncJSONMember("name", .string(peer.name)),
                     SyncJSONMember("platform", .string(peer.platform.rawValue)),
                     SyncJSONMember("pairedAt", .int(Int(peer.pairedAt.timeIntervalSince1970)))])
        }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: file.path) {
            FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        try SyncJSONWriter.encode(.array(items)).write(to: file)
    }
}
