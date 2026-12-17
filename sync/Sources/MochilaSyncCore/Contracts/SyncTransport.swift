import Foundation

/// A network endpoint on the local network or hotspot. Never an internet path (RFC «Connection lifecycle» 5).
public struct SyncEndpoint: Hashable, Sendable, CustomStringConvertible {
    public var host: String
    public var port: UInt16

    public init(host: String, port: UInt16) {
        self.host = host
        self.port = port
    }

    public var description: String { "\(host):\(port)" }
}

/// Which side opened the TLS connection. The initiator sends its inventory first (RFC «Session protocol v1»).
public enum SyncRole: String, CaseIterable, Sendable {
    case initiator, responder
}

public enum SyncTransportError: Error, Equatable, Sendable {
    /// The peer presented a key that is not the expected pin (or not trusted at all).
    case untrustedPeer
    /// Sending or receiving after `close`.
    case closed
    /// The idle timer (120 s) fired.
    case timedOut
    /// The platform reported a failure; `reason` is redacted (no addresses, names or keys).
    case failed(reason: String)
}

/// A mutually authenticated, bidirectional, framed byte stream (owner of implementations: track T4). TLS 1.3, pinning
/// and framing happen below this interface; the session engine sees only verified frames from a verified peer.
/// Kotlin twin: `SyncTransport` in SyncTransport.kt.
public protocol SyncTransport: AnyObject, Sendable {
    var role: SyncRole { get }
    /// The SPKI SHA-256 the peer proved possession of during the handshake.
    var peerPin: SHA256Hex { get }
    /// Sends one frame. Frames are delivered in order; a call returns once the frame is handed to the OS.
    func send(_ frame: SyncFrame) async throws
    /// The next frame, or nil at a clean end of stream. Malformed input throws `SyncFrameError`.
    func receive() async throws -> SyncFrame?
    /// Closes both directions; pending `receive` calls return nil or throw `closed`. Idempotent.
    func close()
}

/// Opens outgoing connections and accepts incoming ones (owner: T4; NWConnection/NWListener on Apple, JSSE on JVM).
public protocol SyncConnector: AnyObject {
    /// Connects and verifies that the peer's key hashes to `pin`. During pairing `pin` comes from the QR payload.
    func connect(to endpoint: SyncEndpoint, pin: SHA256Hex) async throws -> SyncTransport
    /// Starts a listener on `port` (0 picks one) and returns the bound port. `accept` receives each verified
    /// connection; `isAcceptable` decides per presented pin (trusted peers, or anyone during an open pairing window).
    func listen(port: UInt16, isAcceptable: @escaping @Sendable (SHA256Hex) -> Bool,
                accept: @escaping @Sendable (SyncTransport) -> Void) async throws -> UInt16
    func stopListening()
}

/// An in-memory connected pair for engine tests and previews: what one side sends the other receives, unchanged.
public final class SyncMemoryTransport: SyncTransport, @unchecked Sendable {
    public let role: SyncRole
    public let peerPin: SHA256Hex
    private let inbox: AsyncStream<SyncFrame>
    private let inboxInput: AsyncStream<SyncFrame>.Continuation
    private weak var other: SyncMemoryTransport?
    private var iterator: AsyncStream<SyncFrame>.AsyncIterator
    private let lock = NSLock()
    private var closed = false

    private init(role: SyncRole, peerPin: SHA256Hex) {
        self.role = role
        self.peerPin = peerPin
        (inbox, inboxInput) = AsyncStream.makeStream(of: SyncFrame.self)
        iterator = inbox.makeAsyncIterator()
    }

    /// Returns (initiator, responder). Each side's `peerPin` is the other side's pin.
    public static func pair(initiatorPin: SHA256Hex, responderPin: SHA256Hex) -> (SyncMemoryTransport, SyncMemoryTransport) {
        let a = SyncMemoryTransport(role: .initiator, peerPin: responderPin)
        let b = SyncMemoryTransport(role: .responder, peerPin: initiatorPin)
        a.other = b
        b.other = a
        return (a, b)
    }

    public func send(_ frame: SyncFrame) async throws {
        let target: SyncMemoryTransport? = lock.withLock { closed ? nil : other }
        guard let target else { throw SyncTransportError.closed }
        target.inboxInput.yield(frame)
    }

    public func receive() async throws -> SyncFrame? {
        var it = lock.withLock { iterator }
        let frame = await it.next()
        lock.withLock { iterator = it }
        return frame
    }

    public func close() {
        let target: SyncMemoryTransport? = lock.withLock {
            defer { closed = true }
            return closed ? nil : other
        }
        inboxInput.finish()
        target?.inboxInput.finish()
    }
}
