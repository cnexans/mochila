import CryptoKit
import Foundation
import MochilaSyncCore
import MochilaSyncNet

// mochila-sync-peer: the Swift side of `make interop` (twin: android/:peer). It runs real TLS 1.3 connections with
// pinned P-256 keys, real PAIR_* pairing and a small fake-adapter exchange built from session messages, so that the
// transport, pairing and frame/message codecs interoperate. The exchange is NOT SyncSession: it closes on malformed
// input without ERROR(PROTOCOL). Engine-over-TLS interop is the apps' `make sync-interop` (README «What each interop
// layer proves»).
//
// State directory: <app>.p256 (key), trust.json (paired peers), docs/<doc uuid> (one fake document per file).
// Fake exchange, initiator first: HELLO both ways; HEADS both ways (one page); the initiator WANTs every document it
// lacks (DATA, binary frames, END) and sends DONE; then the responder does the same. Output is key=value lines.

let usage = """
usage: mochila-sync-peer identity --app <app> --state <dir>
       mochila-sync-peer trust --app <app> --state <dir> --pin <sha256> [--name <alias>]
       mochila-sync-peer serve --app <app> --state <dir> [--host 127.0.0.1] [--port 0] [--print-endpoint]
                               [--pair qr|code] [--count <n>] [--reject] [--name <alias>]
       mochila-sync-peer connect --app <app> --state <dir> --endpoint <host:port> --pin <sha256>
       mochila-sync-peer pair --app <app> --state <dir> (--uri <qr text> | --endpoint <host:port> --code) [--reject]
"""

func say(_ line: String) {
    FileHandle.standardOutput.write(Data((line + "\n").utf8))
}

func fail(_ code: String, _ status: Int32) -> Never {
    say("error=\(code)")
    exit(status)
}

struct Options {
    var values: [String: String] = [:]
    var flags: Set<String> = []

    init(_ args: ArraySlice<String>) {
        var i = args.startIndex
        while i < args.endIndex {
            let key = args[i]
            guard key.hasPrefix("--") else { fail("usage", 2) }
            let name = String(key.dropFirst(2))
            if ["print-endpoint", "reject", "code"].contains(name) {
                flags.insert(name)
                i += 1
            } else {
                guard i + 1 < args.endIndex else { fail("usage", 2) }
                values[name] = args[i + 1]
                i += 2
            }
        }
    }

    func required(_ name: String) -> String {
        guard let value = values[name] else { fail("usage", 2) }
        return value
    }
}

let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    FileHandle.standardError.write(Data(usage.utf8))
    exit(2)
}
let command = arguments[1]
let options = Options(arguments.dropFirst(2))
let app = options.required("app")
let state = URL(fileURLWithPath: options.required("state"))
let docs = state.appendingPathComponent("docs")
let name = options.values["name"] ?? "peer-swift"

// Watchdog: interop runs never hang.
DispatchQueue.global().asyncAfter(deadline: .now() + 60) { fail("TIMEOUT", 4) }

func identity() -> SyncLocalIdentity {
    do {
        return try SyncKeyStorageIdentityProvider(storage: SyncFileKeyStorage(directory: state)).loadOrCreate(app: app)
    } catch {
        fail("IDENTITY", 1)
    }
}

func trustStore() -> SyncTrustFile {
    do { return try SyncTrustFile(file: state.appendingPathComponent("trust.json")) } catch { fail("TRUST_FILE", 1) }
}

func installation() -> WireUUID {
    let file = state.appendingPathComponent("installation")
    if let text = try? String(contentsOf: file, encoding: .utf8), let id = WireUUID(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
        return id
    }
    let id = WireUUID.random()
    try? FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    try? Data((id.string + "\n").utf8).write(to: file)
    return id
}

func endpoint(_ text: String) -> SyncEndpoint {
    guard let colon = text.lastIndex(of: ":"), let port = UInt16(text[text.index(after: colon)...]) else { fail("usage", 2) }
    return SyncEndpoint(host: String(text[..<colon]), port: port)
}

func report(_ error: Error) -> Never {
    switch error {
    case let e as SyncTransportError: fail(e.errorCode.rawValue, e == .untrustedPeer ? 3 : 1)
    case let e as SyncPairingError: fail("PAIRING_\(e)", 5)
    case is SyncPairingViolation: fail("PAIRING_PROTOCOL", 5)
    case let e as FakeError: fail(e.code, 1)
    default: fail("FAILED", 1)
    }
}

final class AutoScreen: SyncPairingDelegate, @unchecked Sendable {
    let accept: Bool
    init(accept: Bool) { self.accept = accept }

    func confirm(code: SyncSASCode, peerName: String) async -> Bool {
        say("prompt=code code=\(code.digits)")
        return accept
    }

    func approve(peerName: String, platform: SyncPlatform) async -> Bool {
        say("prompt=approve")
        return accept
    }
}

// MARK: fake adapter exchange

struct FakeError: Error {
    let code: String
}

final class FakeExchange {
    let transport: SyncTransport
    var sent = 0
    var received = 0
    var docsReceived = 0
    static let epoch = WireUUID("00000000-0000-4000-8000-000000000000")!

    init(_ transport: SyncTransport) {
        self.transport = transport
    }

    func local() -> [WireUUID: Data] {
        var out: [WireUUID: Data] = [:]
        for name in (try? FileManager.default.contentsOfDirectory(atPath: docs.path)) ?? [] {
            if let id = WireUUID(name), let data = try? Data(contentsOf: docs.appendingPathComponent(name)) { out[id] = data }
        }
        return out
    }

    static func rev(_ digest: SHA256Hex) -> WireUUID {
        let h = Array(SHA256Hex.digest(of: Data("rev:\(digest.string)".utf8)).string.prefix(32))
        return WireUUID("\(String(h[0..<8]))-\(String(h[8..<12]))-\(String(h[12..<16]))-\(String(h[16..<20]))-\(String(h[20..<32]))")!
    }

    func send(_ message: SyncMessage) async throws { try await transport.send(try SyncMessageCodec.frame(message)) }

    func receive() async throws -> SyncMessage {
        guard let frame = try await transport.receive() else { throw FakeError(code: "CLOSED") }
        guard frame.kind == .json else { throw FakeError(code: SyncErrorCode.protocolViolation.rawValue) }
        let message = try SyncMessageCodec.decode(frame.body)
        if case .error(let report) = message { throw FakeError(code: report.code.rawValue) }
        return message
    }

    func hello() -> SyncMessage {
        .hello(SyncMessage.Hello(v: 1, app: app, adapter: 1, features: [], types: ["\(app).fake.v1"], maxBytes: 16_777_216))
    }

    func checkHello(_ message: SyncMessage) async throws {
        guard case .hello(let h) = message else { throw FakeError(code: SyncErrorCode.protocolViolation.rawValue) }
        guard h.app == app, h.v == 1, h.adapter == 1 else {
            try? await send(.error(SyncMessage.ErrorReport(code: .incompatible, id: nil)))
            throw FakeError(code: SyncErrorCode.incompatible.rawValue)
        }
    }

    func heads() -> SyncMessage {
        let entries = local().sorted { $0.key < $1.key }.map { id, data -> SyncMessage.HeadEntry in
            let digest = SHA256Hex.digest(of: data)
            return SyncMessage.HeadEntry(doc: id, rev: Self.rev(digest), kind: .update, digest: digest)
        }
        return .heads(SyncMessage.Heads(entries: entries, last: true))
    }

    func run() async throws {
        let initiator = transport.role == .initiator
        if initiator {
            try await send(hello())
            try await checkHello(try await receive())
            say("authenticated=true")
            try await send(heads())
            guard case .heads(let theirs) = try await receive() else { throw FakeError(code: "PROTOCOL") }
            try await pull(theirs.entries)
            try await serve()
        } else {
            try await checkHello(try await receive())
            say("authenticated=true")
            try await send(hello())
            guard case .heads(let theirs) = try await receive() else { throw FakeError(code: "PROTOCOL") }
            try await send(heads())
            try await serve()
            try await pull(theirs.entries)
        }
        say("session sent_bytes=\(sent) received_bytes=\(received) docs_received=\(docsReceived)")
    }

    /// WANT every document this side lacks, then DONE.
    func pull(_ entries: [SyncMessage.HeadEntry]) async throws {
        let have = local()
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        for entry in entries where have[entry.doc] == nil {
            try await send(.want(SyncMessage.Want(hash: entry.digest, offset: 0)))
            guard case .data(let header) = try await receive(), header.hash == entry.digest else { throw FakeError(code: "PROTOCOL") }
            var body = Data()
            while body.count < header.length {
                guard let frame = try await transport.receive(), frame.kind == .binary else { throw FakeError(code: "PROTOCOL") }
                body.append(frame.body)
            }
            guard case .end(let hash) = try await receive(), hash == entry.digest, SHA256Hex.digest(of: body) == entry.digest else {
                throw FakeError(code: SyncErrorCode.invalidObject.rawValue)
            }
            received += body.count
            docsReceived += 1
            try body.write(to: docs.appendingPathComponent(entry.doc.string))
        }
        try await send(.done(epoch: Self.epoch))
    }

    /// Answers WANTs until the other side sends DONE.
    func serve() async throws {
        let byDigest = Dictionary(local().values.map { (SHA256Hex.digest(of: $0), $0) }, uniquingKeysWith: { a, _ in a })
        while true {
            switch try await receive() {
            case .want(let want):
                guard let data = byDigest[want.hash], want.offset <= data.count else {
                    try await send(.error(SyncMessage.ErrorReport(code: .unauthorized, id: nil)))
                    throw FakeError(code: "UNAUTHORIZED")
                }
                let rest = data.dropFirst(want.offset)
                try await send(.data(SyncMessage.DataHeader(hash: want.hash, offset: want.offset, length: rest.count)))
                var index = rest.startIndex
                while index < rest.endIndex {
                    let end = rest.index(index, offsetBy: min(SyncFrameLimits.maxBinaryBody, rest.endIndex - index))
                    try await transport.send(try SyncFrame(kind: .binary, body: Data(rest[index..<end])))
                    index = end
                }
                try await send(.end(hash: want.hash))
                sent += rest.count
            case .done:
                return
            default:
                throw FakeError(code: "PROTOCOL")
            }
        }
    }
}

// MARK: commands

switch command {
case "identity":
    say("pin=\(identity().pin.string)")

case "trust":
    guard let pin = SHA256Hex(options.required("pin")) else { fail("usage", 2) }
    do {
        try trustStore().trust(SyncPeer(pin: pin, installation: .random(), name: options.values["name"] ?? "peer", platform: .other,
                                        pairedAt: Date()))
    } catch { fail("TRUST_FILE", 1) }
    say("trusted=\(pin.string)")

case "serve":
    let local = identity()
    let trust = trustStore()
    let count = Int(options.values["count"] ?? "1") ?? 1
    let pairMethod = options.values["pair"]
    let window: SyncPairingWindow? = pairMethod.map { _ in SyncPairingWindow(app: app) }
    let connector = SyncNWConnector(identity: local, listenHost: options.values["host"])
    let handled = AsyncStream<Bool>.makeStream()
    let me = installation()
    let accept: @Sendable (SyncTransport) -> Void = { transport in
        Task {
            do {
                if trust.isTrusted(transport.peerPin) {
                    try await FakeExchange(transport).run()
                } else {
                    let peer = try await SyncPairingSession(app: app, installation: me, window: window)
                        .pair(over: transport, method: .showQR, local: local, deviceName: name, platform: .mac,
                              delegate: AutoScreen(accept: !options.flags.contains("reject")))
                    try trust.trust(peer)
                    say("paired=\(peer.pin.string) alias=\(peer.name)")
                }
                transport.close()
                handled.continuation.yield(true)
            } catch {
                transport.close()
                say("handled_error=\(error)")
                handled.continuation.yield(false)
            }
        }
    }
    let port: UInt16
    do {
        port = try await connector.listen(port: UInt16(options.values["port"] ?? "0") ?? 0, isAcceptable: { pin in
            SyncPairingWindow.admits(pin: pin, trusted: trust.isTrusted, window: window)
        }, accept: accept)
    } catch { report(error) }
    say("pin=\(local.pin.string)")
    if options.flags.contains("print-endpoint") { say("endpoint=\(options.values["host"] ?? "127.0.0.1"):\(port)") }
    if let window, pairMethod == "qr" {
        let payload = SyncPairingPayload(app: app, endpoint: SyncEndpoint(host: options.values["host"] ?? "127.0.0.1", port: port),
                                         pin: local.pin, challenge: window.challenge, expires: window.expires)
        say("uri=\((try? SyncPairingURI.encode(payload)) ?? "")")
    }
    say("listening=true")
    var ok = true
    var seen = 0
    for await result in handled.stream {
        ok = ok && result
        seen += 1
        if seen >= count { break }
    }
    connector.stopListening()
    exit(ok ? 0 : 1)

case "connect":
    guard let pin = SHA256Hex(options.required("pin")) else { fail("usage", 2) }
    do {
        let transport = try await SyncNWConnector(identity: identity()).connect(to: endpoint(options.required("endpoint")), pin: pin)
        try await FakeExchange(transport).run()
        transport.close()
    } catch { report(error) }

case "pair":
    let local = identity()
    let trust = trustStore()
    let screen = AutoScreen(accept: !options.flags.contains("reject"))
    do {
        let peer: SyncPeer
        let session = SyncPairingSession(app: app, installation: installation())
        if let uri = options.values["uri"] {
            let payload = try SyncPairingURI.decode(uri, app: app)
            let transport = try await SyncNWConnector(identity: local).connect(to: payload.endpoint, pin: payload.pin)
            peer = try await session.pair(over: transport, method: .scannedQR(payload), local: local, deviceName: name,
                                          platform: .mac, delegate: screen)
            transport.close()
        } else {
            let transport = try await SyncNWConnector(identity: local).connectForCodePairing(to: endpoint(options.required("endpoint")))
            peer = try await session.pair(over: transport, method: .code, local: local, deviceName: name, platform: .mac,
                                          delegate: screen)
            transport.close()
        }
        try trust.trust(peer)
        say("paired=\(peer.pin.string) alias=\(peer.name)")
    } catch { report(error) }

default:
    FileHandle.standardError.write(Data(usage.utf8))
    exit(2)
}
exit(0)
