import CryptoKit
import Foundation
import MochilaSyncCore
import Network
import Security

// TLS 1.3 mutual authentication with SPKI pinning over Network.framework (RFC «Connection lifecycle» 2, WIRE.md
// «Identity and TLS»). Twin: SyncTlsConnector in :net (JSSE).

@_silgen_name("SecIdentityCreate")
private func SecIdentityCreateFromParts(_ allocator: CFAllocator?, _ certificate: SecCertificate,
                                        _ privateKey: SecKey) -> Unmanaged<SecIdentity>?

enum SyncTLS {
    /// A SecIdentity built in memory from the certificate and key: no keychain item is created.
    static func secIdentity(_ identity: SyncLocalIdentity) throws -> sec_identity_t {
        guard let certificate = SecCertificateCreateWithData(nil, identity.certificateDER as CFData) else {
            throw SyncTransportError.failed(reason: "invalid local certificate")
        }
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits: 256,
        ]
        guard let key = SecKeyCreateWithData(identity.privateKey.x963Representation as CFData, attributes as CFDictionary, nil),
              let secIdentity = SecIdentityCreateFromParts(nil, certificate, key)?.takeRetainedValue(),
              let result = sec_identity_create(secIdentity)
        else { throw SyncTransportError.failed(reason: "cannot build the TLS identity") }
        return result
    }

    /// TLS 1.3 only, no tickets, no resumption (so no early data), the peer must present a certificate and `verify`
    /// decides from its SPKI pin alone. `versions` is overridable only so tests can prove TLS 1.2 is refused.
    static func options(identity: sec_identity_t, queue: DispatchQueue,
                        versions: ClosedRange<UInt16> = tls_protocol_version_t.TLSv13.rawValue...tls_protocol_version_t.TLSv13.rawValue,
                        verify: @escaping @Sendable (SHA256Hex?) -> Bool) -> NWProtocolTLS.Options {
        let options = NWProtocolTLS.Options()
        let sec = options.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(sec, tls_protocol_version_t(rawValue: versions.lowerBound)!)
        sec_protocol_options_set_max_tls_protocol_version(sec, tls_protocol_version_t(rawValue: versions.upperBound)!)
        sec_protocol_options_set_tls_tickets_enabled(sec, false)
        sec_protocol_options_set_tls_resumption_enabled(sec, false)
        sec_protocol_options_set_tls_false_start_enabled(sec, false)
        sec_protocol_options_set_peer_authentication_required(sec, true)
        sec_protocol_options_set_local_identity(sec, identity)
        sec_protocol_options_set_verify_block(sec, { _, trust, complete in
            let chain = SecTrustCopyCertificateChain(sec_trust_copy_ref(trust).takeRetainedValue()) as? [SecCertificate]
            complete(verify(chain?.first.flatMap(SyncCertificate.pin(of:))))
        }, queue)
        return options
    }

    /// The pin of the certificate the peer presented, read after the handshake, and whether TLS 1.3 was negotiated.
    static func peer(of connection: NWConnection) -> (pin: SHA256Hex?, tls13: Bool) {
        guard let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else {
            return (nil, false)
        }
        let sec = metadata.securityProtocolMetadata
        var pin: SHA256Hex?
        var first = true
        sec_protocol_metadata_access_peer_certificate_chain(sec) { certificate in
            if first { pin = SyncCertificate.pin(of: sec_certificate_copy_ref(certificate).takeRetainedValue()) }
            first = false
        }
        return (pin, sec_protocol_metadata_get_negotiated_tls_protocol_version(sec) == .TLSv13)
    }

    /// Certificate alerts from the peer: it refused this device's key (it forgot or never paired it).
    static let refusedOurKey: Set<OSStatus> = [errSSLPeerBadCert, errSSLPeerUnsupportedCert, errSSLPeerCertRevoked,
                                               errSSLPeerCertExpired, errSSLPeerCertUnknown, errSSLPeerUnknownCA,
                                               errSSLPeerAccessDenied]

    /// A TLS error alone is not a changed key: a listener that closes mid-handshake (an app shutting down, a busy
    /// port, an adb forward with nothing behind it) also ends in `.tls`. Only a presented certificate whose pin this
    /// side rejected (`verifyRejected`, or a mismatch after the handshake) is `untrustedPeer` (review round 3).
    static func map(_ error: NWError) -> SyncTransportError {
        switch error {
        case .tls(let status) where refusedOurKey.contains(status): .untrustedPeer
        case .tls(let status): .failed(reason: "tls \(status)")
        case .posix(let code): .failed(reason: "posix \(code.rawValue)")
        case .dns: .failed(reason: "dns")
        default: .failed(reason: "network")
        }
    }
}

/// One verified TLS connection carrying frames. `isAuthenticated` turns true only when the first application frame
/// arrives: a finished handshake alone proves nothing to a TLS 1.3 client, whose certificate the server checks after
/// the client already reports ready.
public final class SyncNWTransport: SyncTransport, @unchecked Sendable {
    public let role: SyncRole
    public let peerPin: SHA256Hex
    let connection: NWConnection
    private let lock = NSLock()
    private var decoder = SyncFrameDecoder()
    private var queued: [SyncFrame] = []
    private var closed = false
    private var authenticated = false
    var onClose: (@Sendable () -> Void)?

    init(role: SyncRole, peerPin: SHA256Hex, connection: NWConnection) {
        self.role = role
        self.peerPin = peerPin
        self.connection = connection
    }

    public var isAuthenticated: Bool { lock.withLock { authenticated } }

    public func send(_ frame: SyncFrame) async throws {
        if lock.withLock({ closed }) { throw SyncTransportError.closed }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: frame.encoded(), completion: .contentProcessed { error in
                // Refused before its first frame: see receive().
                if let error {
                    continuation.resume(throwing: self.isAuthenticated ? SyncTLS.map(error) : SyncTransportError.untrustedPeer)
                } else {
                    continuation.resume()
                }
            })
        }
    }

    public func receive() async throws -> SyncFrame? {
        while true {
            let next: SyncFrame? = lock.withLock {
                guard !queued.isEmpty else { return nil }
                authenticated = true
                return queued.removeFirst()
            }
            if let next { return next }
            if lock.withLock({ closed }) { return nil }
            let (data, complete, error) = await withCheckedContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, complete, error in
                    continuation.resume(returning: (data, complete, error))
                }
            }
            if let data, !data.isEmpty {
                try lock.withLock { queued += try decoder.feed(data) }
                continue
            }
            if lock.withLock({ closed }) { return nil }
            // Before the peer's first frame, a failed read means the peer refused this connection, almost always
            // because it does not trust our key (TLS 1.3 clients learn that only after "ready").
            if let error { throw isAuthenticated ? SyncTLS.map(error) : SyncTransportError.untrustedPeer }
            if complete {
                try lock.withLock { try decoder.finish() }
                return nil
            }
        }
    }

    public func close() {
        let first: Bool = lock.withLock {
            defer { closed = true }
            return !closed
        }
        guard first else { return }
        connection.cancel()
        onClose?()
    }
}

/// TLS 1.3 mutual-auth NWConnection/NWListener connector with SPKI pinning.
/// A connector that can dial a listener whose key is not known yet, for code (SAS) pairing only.
public protocol SyncCodePairingConnector: SyncConnector {
    func connectForCodePairing(to endpoint: SyncEndpoint) async throws -> SyncTransport
}

/// A connector that can close every open connection with one peer (forget, or a re-pair that replaced its key).
public protocol SyncDisconnectingConnector: SyncConnector {
    func disconnect(pin: SHA256Hex)
}

public final class SyncNWConnector: SyncConnector, SyncCodePairingConnector, SyncDisconnectingConnector, @unchecked Sendable {
    public let identity: SyncLocalIdentity
    /// Bind the listener to this address only (the interop peer uses 127.0.0.1); nil listens on every interface.
    public let listenHost: String?
    var tlsVersions = tls_protocol_version_t.TLSv13.rawValue...tls_protocol_version_t.TLSv13.rawValue
    /// An unreachable address (for example an emulator's NAT-internal address seen over Bonjour) can sit in
    /// `.preparing` for minutes; give up after this many seconds so the round fails and the next endpoint is tried.
    public var connectTimeout: TimeInterval = 10
    private let queue = DispatchQueue(label: "dev.mochila.sync.net")
    private let lock = NSLock()
    private var listener: NWListener?
    private var live: [ObjectIdentifier: SyncNWTransport] = [:]
    private var pendingHandshakes = 0
    /// Unauthenticated inbound connections handshaking at once; the excess is closed at once.
    public static let maxPendingHandshakes = 8
    /// An inbound handshake that has not finished by then is closed (a LAN host cannot park connections).
    var handshakeTimeout: TimeInterval = 10

    /// Inbound handshakes in progress (tests).
    var handshaking: Int { lock.withLock { pendingHandshakes } }

    public init(identity: SyncLocalIdentity, listenHost: String? = nil) {
        self.identity = identity
        self.listenHost = listenHost
    }

    public func connect(to endpoint: SyncEndpoint, pin: SHA256Hex) async throws -> SyncTransport {
        try await open(endpoint, expected: pin)
    }

    /// Code (SAS) pairing only: accepts whatever key the listener presents and reports it as `peerPin`; the SAS then
    /// binds both pins. Never use the result for a session.
    public func connectForCodePairing(to endpoint: SyncEndpoint) async throws -> SyncTransport {
        try await open(endpoint, expected: nil)
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        var verifyRejected = false
        func claim() -> Bool { lock.withLock { defer { done = true }; return !done } }
    }

    private func open(_ endpoint: SyncEndpoint, expected: SHA256Hex?) async throws -> SyncNWTransport {
        guard let port = NWEndpoint.Port(rawValue: endpoint.port) else { throw SyncTransportError.failed(reason: "port") }
        let once = Once()
        let options = SyncTLS.options(identity: try SyncTLS.secIdentity(identity), queue: queue, versions: tlsVersions) { pin in
            let ok = pin != nil && (expected == nil || pin == expected)
            if !ok { once.verifyRejected = true }
            return ok
        }
        let parameters = NWParameters(tls: options, tcp: NWProtocolTCP.Options())
        // RFC «Connection lifecycle» 5: never an internet path, even to a remembered endpoint.
        parameters.prohibitedInterfaceTypes = [.cellular]
        let connection = NWConnection(host: NWEndpoint.Host(endpoint.host), port: port, using: parameters)
        return try await withCheckedThrowingContinuation { continuation in
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    guard once.claim() else { return }
                    let peer = SyncTLS.peer(of: connection)
                    guard SyncLocalPath.admits(connection, outbound: true) else {
                        connection.cancel()
                        continuation.resume(throwing: SyncTransportError.failed(reason: "not local"))
                        return
                    }
                    guard let pin = peer.pin, peer.tls13, let self else {
                        connection.cancel()
                        continuation.resume(throwing: SyncTransportError.failed(reason: "tls"))
                        return
                    }
                    guard expected == nil || pin == expected else {
                        connection.cancel()
                        continuation.resume(throwing: SyncTransportError.untrustedPeer)
                        return
                    }
                    continuation.resume(returning: self.register(SyncNWTransport(role: .initiator, peerPin: pin, connection: connection)))
                case .failed(let error), .waiting(let error):
                    // After ready, a refusal by the listener can park the connection in .waiting with a read pending
                    // forever: cancel so that read fails at once (untrustedPeer before the first frame).
                    guard once.claim() else { connection.cancel(); return }
                    connection.cancel()
                    continuation.resume(throwing: once.verifyRejected ? SyncTransportError.untrustedPeer : SyncTLS.map(error))
                case .cancelled:
                    if once.claim() { continuation.resume(throwing: SyncTransportError.closed) }
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + connectTimeout) {
                guard once.claim() else { return }
                connection.cancel()
                continuation.resume(throwing: SyncTransportError.failed(reason: "connect timeout"))
            }
        }
    }

    public func listen(port: UInt16, isAcceptable: @escaping @Sendable (SHA256Hex) -> Bool,
                       accept: @escaping @Sendable (SyncTransport) -> Void) async throws -> UInt16 {
        stopListening()
        let options = SyncTLS.options(identity: try SyncTLS.secIdentity(identity), queue: queue, versions: tlsVersions) { pin in
            pin.map(isAcceptable) ?? false
        }
        let parameters = NWParameters(tls: options, tcp: NWProtocolTCP.Options())
        parameters.allowLocalEndpointReuse = true
        // RFC «Connection lifecycle» 5: not reachable over cellular; other sources are checked per connection.
        parameters.prohibitedInterfaceTypes = [.cellular]
        let listener: NWListener
        if let listenHost {
            parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(listenHost), port: NWEndpoint.Port(rawValue: port) ?? .any)
            listener = try NWListener(using: parameters)
        } else {
            listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port) ?? .any)
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else {
                connection.cancel()
                return
            }
            let admitted: Bool = self.lock.withLock {
                guard self.pendingHandshakes < Self.maxPendingHandshakes else { return false }
                self.pendingHandshakes += 1
                return true
            }
            guard admitted else { return connection.cancel() }
            // A routable IPv4 source never reaches the TLS handshake (nor the pairing window); IPv6 needs the local
            // address too, so it is checked again once ready.
            guard SyncLocalPath.admits(remote: connection.endpoint, local: nil, partial: true) else {
                self.lock.withLock { self.pendingHandshakes -= 1 }
                return connection.cancel()
            }
            let pending = Once()
            let settle: @Sendable () -> Void = { [weak self] in
                if pending.claim() { self?.lock.withLock { self?.pendingHandshakes -= 1 } }
            }
            self.queue.asyncAfter(deadline: .now() + self.handshakeTimeout) {
                if pending.claim() {
                    self.lock.withLock { self.pendingHandshakes -= 1 }
                    connection.cancel()
                }
            }
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    settle()
                    let peer = SyncTLS.peer(of: connection)
                    // The verify block already ran; check again on the finished handshake.
                    guard SyncLocalPath.admits(connection), let pin = peer.pin, peer.tls13, isAcceptable(pin), let self else {
                        connection.cancel()
                        return
                    }
                    accept(self.register(SyncNWTransport(role: .responder, peerPin: pin, connection: connection)))
                case .failed, .waiting:
                    // A refused handshake can park an inbound connection in .waiting: close it so the client's first
                    // read fails (untrustedPeer) instead of waiting for the idle timeout.
                    settle()
                    connection.cancel()
                case .cancelled:
                    settle()
                default:
                    break
                }
            }
            connection.start(queue: self.queue)
        }
        lock.withLock { self.listener = listener }
        let once = Once()
        return try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.claim() { continuation.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error), .waiting(let error):
                    if once.claim() {
                        listener.cancel()
                        continuation.resume(throwing: SyncTLS.map(error))
                    }
                case .cancelled:
                    if once.claim() { continuation.resume(throwing: SyncTransportError.closed) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    public func stopListening() {
        let current = lock.withLock { defer { listener = nil }; return listener }
        current?.cancel()
    }

    /// Closes every open connection with this peer («Olvidar dispositivo» closes sessions before dropping the pin).
    public func disconnect(pin: SHA256Hex) {
        let matching = lock.withLock { live.values.filter { $0.peerPin == pin } }
        matching.forEach { $0.close() }
    }

    private func register(_ transport: SyncNWTransport) -> SyncNWTransport {
        let key = ObjectIdentifier(transport)
        lock.withLock { live[key] = transport }
        transport.onClose = { [weak self] in
            guard let self else { return }
            _ = self.lock.withLock { self.live.removeValue(forKey: key) }
        }
        return transport
    }
}

extension SyncTransportError {
    /// How a transport failure surfaces in ERROR codes and diagnostics: a wrong, unknown or changed key is
    /// UNAUTHORIZED, never silently retried with another key.
    public var errorCode: SyncErrorCode {
        switch self {
        case .untrustedPeer: .unauthorized
        case .closed, .timedOut, .failed: .protocolViolation
        }
    }
}

/// Whether a connection stays on the local network (RFC «Connection lifecycle» 5). Private, loopback and link-local
/// IPv4 (an IPv4-mapped IPv6 address counts as its IPv4); loopback, link-local and unique-local IPv6; a global IPv6 peer
/// only when it shares this end's /64 prefix (the same link: SLAAC hosts of one LAN share it, an internet host over
/// cellular never does). Kotlin twin: `SyncLocalPath` in SyncTlsTransport.kt.
enum SyncLocalPath {
    /// On a ready connection. An outbound dial whose resolved address is not reported (a name) is let through: it
    /// already excludes cellular, and an inbound connection always reports its source address.
    static func admits(_ connection: NWConnection, outbound: Bool = false) -> Bool {
        let remote = connection.currentPath?.remoteEndpoint ?? connection.endpoint
        if outbound, bytes(remote) == nil { return true }
        return admits(remote: remote, local: connection.currentPath?.localEndpoint)
    }

    /// `partial`: the local end is not known yet, so a global IPv6 remote is let through for the later full check.
    static func admits(remote: NWEndpoint, local: NWEndpoint?, partial: Bool = false) -> Bool {
        guard let r = bytes(remote) else { return false }
        let l = local.flatMap(bytes)
        if partial, r.count == 16, l == nil { return admits(remote: r, local: r) }
        return admits(remote: r, local: l)
    }

    static func admits(remote: [UInt8], local: [UInt8]?) -> Bool {
        let r = unmapped(remote)
        if r.count == 4 {
            return r[0] == 10 || r[0] == 127 || (r[0] == 172 && (16...31).contains(r[1])) || (r[0] == 192 && r[1] == 168)
                || (r[0] == 169 && r[1] == 254)
        }
        guard r.count == 16 else { return false }
        let loopback = r[0..<15].allSatisfy { $0 == 0 } && r[15] == 1
        if loopback || (r[0] == 0xFE && r[1] & 0xC0 == 0x80) || r[0] & 0xFE == 0xFC { return true }
        guard let l = local.map(unmapped), l.count == 16 else { return false }
        return r[0..<8] == l[0..<8]
    }

    private static func unmapped(_ a: [UInt8]) -> [UInt8] {
        a.count == 16 && a[0..<10].allSatisfy { $0 == 0 } && a[10] == 0xFF && a[11] == 0xFF ? Array(a[12..<16]) : a
    }

    private static func bytes(_ endpoint: NWEndpoint) -> [UInt8]? {
        guard case .hostPort(let host, _) = endpoint else { return nil }
        switch host {
        case .ipv4(let a): return [UInt8](a.rawValue)
        case .ipv6(let a): return [UInt8](a.rawValue)
        default: return nil
        }
    }
}
