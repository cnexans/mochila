import CryptoKit
import Foundation
import MochilaSyncCore
import Network

// MochilaSyncNet: Network.framework implementations of the MochilaSyncCore contracts (owners: T3 identity and pairing,
// T4 transport and discovery; sync/CONTRACTS.md). Lecturas and the app cores never link this target.

/// Bonjour advertising and browsing of `_mochila._tcp` (owner: T4). Compile-only stub.
public final class SyncBonjourDiscovery: SyncDiscovery {
    public static let serviceType = "_mochila._tcp"

    public init() {}

    public func advertise(alias: String, app: String, port: UInt16) throws {
        throw SyncNotImplemented("SyncBonjourDiscovery.advertise (T4)")
    }

    public func stopAdvertising() {}

    public func browse(app: String, events: @escaping @Sendable (SyncDiscoveryEvent) -> Void) throws {
        throw SyncNotImplemented("SyncBonjourDiscovery.browse (T4)")
    }

    public func stopBrowsing() {}
}
