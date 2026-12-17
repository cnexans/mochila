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

/// TLS 1.3 mutual-auth NWConnection/NWListener transport with SPKI pinning (owner: T4). Compile-only stub.
public final class SyncNWConnector: SyncConnector {
    public let identity: SyncLocalIdentity

    public init(identity: SyncLocalIdentity) {
        self.identity = identity
    }

    public func connect(to endpoint: SyncEndpoint, pin: SHA256Hex) async throws -> SyncTransport {
        throw SyncNotImplemented("SyncNWConnector.connect (T4)")
    }

    public func listen(port: UInt16, isAcceptable: @escaping @Sendable (SHA256Hex) -> Bool,
                       accept: @escaping @Sendable (SyncTransport) -> Void) async throws -> UInt16 {
        throw SyncNotImplemented("SyncNWConnector.listen (T4)")
    }

    public func stopListening() {}
}

/// Self-signed X.509 for a P-256 key, written by hand in DER, and its SPKI pin (owner: T3). Compile-only stub; the
/// DER encoder itself may live in MochilaSyncCore so the CLI and tests share it.
public enum SyncCertificate {
    public static func selfSigned(privateKey: P256.Signing.PrivateKey) throws -> SyncLocalIdentity {
        throw SyncNotImplemented("SyncCertificate.selfSigned (T3)")
    }
}
