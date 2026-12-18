import ArgumentParser
import Foundation
@_spi(Sync) import LibretaCore
import LibretaSync
import MochilaSyncCore
import MochilaSyncNet

// `libreta sync …`: personal-device sync from the terminal (docs/2026/12-15-sincronizacion-local, RFC delivery step 2).
// For tests, interop and power users; the apps use their own SyncController.
//
// The CLI identity is a P-256 key in a 0600 file, <library>/sync-identity/libreta.p256. It is CLI-only: the apps keep
// their key in the Keychain or the AndroidKeyStore and never read this file.
//
// Output is `key=value` lines on stdout (`status --json` prints one JSON document). Failures print `error=<CODE>` and
// exit 1 (session or transport), 3 (unknown peer), 4 (timeout) or 5 (pairing).

struct SyncCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sync", abstract: "Personal-device sync: enable, pair, grant, run sessions over TLS.",
        subcommands: [SyncEnable.self, SyncIdentityCommand.self, SyncPair.self, SyncGrantCommand.self, SyncApprove.self,
                      SyncServe.self, SyncConnect.self, SyncStatus.self, SyncRevoke.self, SyncForget.self])
}

// MARK: Support

enum SyncCLI {
    static func say(_ line: String) { Console.out(line) }

    static func fail(_ code: String, _ status: Int32) -> Never {
        say("error=\(code)")
        exit(status)
    }

    static func service(_ ctx: CLIContext) throws -> LibretaSyncService {
        let s = LibretaSyncService(store: try ctx.openStore())
        if let bytes = ProcessInfo.processInfo.environment["LIBRETA_SYNC_FREE_BYTES"].flatMap(Int.init) {
            s.freeSpace = SyncFixedFreeSpace(bytes: bytes)
        }
        return s
    }

    static func enabled(_ ctx: CLIContext) throws -> LibretaSyncService {
        let s = try service(ctx)
        guard s.isEnabled else { fail("NOT_ENABLED", 1) }
        return s
    }

    /// The CLI-only identity: a 0600 key file under the library root.
    static func identity(_ ctx: CLIContext) -> SyncLocalIdentity {
        let dir = ctx.location.root.appendingPathComponent("sync-identity", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            return try SyncKeyStorageIdentityProvider(storage: SyncFileKeyStorage(directory: dir)).loadOrCreate(app: LibretaSyncService.app)
        } catch {
            fail("IDENTITY", 1)
        }
    }

    static func pin(_ text: String) -> SHA256Hex {
        guard let p = SHA256Hex(text) else { fail("usage", 2) }
        return p
    }

    static func endpoint(_ text: String) -> SyncEndpoint {
        guard let colon = text.lastIndex(of: ":"), let port = UInt16(text[text.index(after: colon)...]) else { fail("usage", 2) }
        return SyncEndpoint(host: String(text[..<colon]), port: port)
    }

    /// Runs async work from a synchronous command, with a watchdog.
    static func blocking(timeout: Int, _ body: @escaping () async -> Void) {
        let done = DispatchSemaphore(value: 0)
        Task {
            await body()
            done.signal()
        }
        if done.wait(timeout: .now() + .seconds(timeout)) == .timedOut { fail("TIMEOUT", 4) }
    }

    static func report(_ error: Error) -> Never {
        switch error {
        case let e as SyncTransportError: fail(e.errorCode.rawValue, e == .untrustedPeer ? 3 : 1)
        case let e as SyncPairingError: fail("PAIRING_\(e)", 5)
        case is SyncPairingViolation: fail("PAIRING_PROTOCOL", 5)
        case let e as LibretaSyncServiceError: fail(e.rawValue.uppercased(), e == .unknownPeer ? 3 : 1)
        default: fail("FAILED", 1)
        }
    }

    /// One summary line per session; exit status 1 unless it ended with DONE both ways.
    static func summarize(_ s: SyncSessionSummary) -> Bool {
        func count(_ m: [WireUUID: SyncReceiptOutcome]) -> String {
            "\(m.values.filter { $0 == .committed }.count)/\(m.count)"
        }
        let end: String
        switch s.end {
        case .done: end = "done"
        case .cancelled: end = "cancelled"
        case .timedOut: end = "timed_out"
        case .error(let c): end = "error:" + c.rawValue
        case .transport(let e): end = "transport:" + e.errorCode.rawValue
        }
        say("session end=\(end) sent=\(count(s.sent)) received=\(count(s.received)) bytes_in=\(s.bytesIn) bytes_out=\(s.bytesOut)")
        return s.end == .done
    }

    /// Test-environment fault injection (never product behavior): close the connection before this side's binary
    /// frame number N, so interop tests can cut a transfer mid-DATA.
    static func faulted(_ t: SyncTransport, closeBeforeBinary: Int?) -> SyncTransport {
        guard let n = closeBeforeBinary else { return t }
        return SyncFaultTransport(t, faults: SyncFaultTransport.Faults(closeBeforeBinary: n))
    }
}

/// Pairing in the CLI: the user started it explicitly, so the final approval is given; codes are printed.
final class SyncCLIScreen: SyncPairingDelegate, @unchecked Sendable {
    func confirm(code: SyncSASCode, peerName: String) async -> Bool {
        SyncCLI.say("prompt=code code=\(code.digits)")
        return true
    }

    func approve(peerName: String, platform: SyncPlatform) async -> Bool {
        SyncCLI.say("prompt=approve")
        return true
    }
}

// MARK: Commands

struct SyncEnable: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "enable", abstract: "Create the sync tables in this library and turn change capture on (idempotent).")

    @OptionGroup var common: CommonOptions

    func run() throws {
        let ctx = CLIContext(common)
        let s = try SyncCLI.service(ctx)
        try s.enable()
        let pin = SyncCLI.identity(ctx).pin
        SyncCLI.say("enabled=true installation=\(try s.installation().string) pin=\(pin.string)")
    }
}

struct SyncIdentityCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "identity", abstract: "Print this library's CLI sync key pin (created on first use; 0600 file, CLI-only).")

    @OptionGroup var common: CommonOptions

    func run() throws {
        SyncCLI.say("pin=\(SyncCLI.identity(CLIContext(common)).pin.string)")
    }
}

struct SyncPair: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "pair", abstract: "Pair with another device: --show-qr listens and prints the QR URI; --qr <uri> scans it.")

    @OptionGroup var common: CommonOptions
    @Flag(name: .long, help: "Open a pairing window, print uri=<QR text> and wait for one device.") var showQr = false
    @Option(name: .long, help: "The other device's QR text.") var qr: String?
    @Option(name: .long, help: "Listen address with --show-qr.") var host = "127.0.0.1"
    @Option(name: .long, help: "Listen port with --show-qr (0 picks one).") var port: UInt16 = 0
    @Option(name: .long, help: "Device name shown to the other side.") var name = "libreta-cli"
    @Option(name: .long, help: "Seconds before giving up.") var timeout = 120

    func validate() throws {
        guard showQr != (qr != nil) else { throw ValidationError("Use exactly one of --show-qr and --qr") }
    }

    func run() throws {
        let ctx = CLIContext(common)
        let s = try SyncCLI.enabled(ctx)
        let local = SyncCLI.identity(ctx)
        let pairing = { (window: SyncPairingWindow?) in
            SyncPairingSession(app: LibretaSyncService.app, installation: (try? s.installation()) ?? .random(), window: window)
        }
        if let qr {
            let payload: SyncPairingPayload
            do { payload = try SyncPairingURI.decode(qr, app: LibretaSyncService.app) } catch { SyncCLI.fail("PAIRING_URI", 5) }
            SyncCLI.blocking(timeout: timeout) {
                do {
                    let t = try await SyncNWConnector(identity: local).connect(to: payload.endpoint, pin: payload.pin)
                    let peer = try await pairing(nil).pair(over: t, method: .scannedQR(payload), local: local, deviceName: name,
                                                          platform: .mac, delegate: SyncCLIScreen())
                    t.close()
                    try s.trust(peer)
                    SyncCLI.say("paired=\(peer.pin.string) name=\(peer.name)")
                } catch { SyncCLI.report(error) }
            }
            return
        }
        let window = SyncPairingWindow(app: LibretaSyncService.app, allowsCode: false)
        let connector = SyncNWConnector(identity: local, listenHost: host)
        let finished = AsyncStream<Error?>.makeStream()
        SyncCLI.blocking(timeout: timeout) {
            let bound: UInt16
            do {
                bound = try await connector.listen(port: port, isAcceptable: { pin in
                    SyncPairingWindow.admits(pin: pin, trusted: { (try? s.engine.peer(pin: $0)) != nil }, window: window)
                }, accept: { t in
                    Task {
                        do {
                            let peer = try await pairing(window).pair(over: t, method: .showQR, local: local, deviceName: name,
                                                                      platform: .mac, delegate: SyncCLIScreen())
                            t.close()
                            try s.trust(peer)
                            SyncCLI.say("paired=\(peer.pin.string) name=\(peer.name)")
                            finished.continuation.yield(nil)
                        } catch {
                            t.close()
                            finished.continuation.yield(error)
                        }
                    }
                })
            } catch { SyncCLI.report(error) }
            let payload = SyncPairingPayload(app: LibretaSyncService.app, endpoint: SyncEndpoint(host: host, port: bound), pin: local.pin,
                                             challenge: window.challenge, expires: window.expires)
            SyncCLI.say("pin=\(local.pin.string)")
            SyncCLI.say("uri=\((try? SyncPairingURI.encode(payload)) ?? "")")
            SyncCLI.say("listening=true")
            for await result in finished.stream {
                connector.stopListening()
                if let result { SyncCLI.report(result) }
                return
            }
        }
    }
}

struct SyncGrantCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "grant", abstract: "Propose a selection to a paired device; both sides confirm it in the next session.")

    @OptionGroup var common: CommonOptions
    @Option(name: .long, help: "The paired device's pin.") var peer: String
    @Option(name: .long, help: "Notebook to offer (id, prefix or title); repeatable.") var notebook: [String] = []
    @Option(name: .long, help: "Folder to offer with everything inside (id or title); repeatable.") var folder: [String] = []
    @Flag(name: .long, help: "Offer the whole library.") var library = false

    func run() throws {
        let ctx = CLIContext(common)
        let s = try SyncCLI.enabled(ctx)
        var roots: [SyncMessage.SubscribeRoot] = []
        if library { roots.append(try s.libraryRoot()) }
        for n in notebook { roots.append(try s.root(notebook: try s.store.resolveNotebook(n).id)) }
        for f in folder { roots.append(try s.root(folder: try s.store.resolveFolder(f).id)) }
        guard !roots.isEmpty else { throw ValidationError("Nothing to offer: use --notebook, --folder or --library") }
        do {
            let g = try s.propose(peer: SyncCLI.pin(peer), roots: roots)
            SyncCLI.say("proposed=\(g.epoch.string) roots=\(g.outgoing.map(\.id.string).joined(separator: ","))")
        } catch { SyncCLI.report(error) }
    }
}

struct SyncApprove: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "approve", abstract: "Approve the next selection proposal from a paired device (CLI stand-in for the screen).")

    @OptionGroup var common: CommonOptions
    @Option(name: .long, help: "The paired device's pin.") var peer: String

    func run() throws {
        let s = try SyncCLI.enabled(CLIContext(common))
        do { try s.approve(peer: SyncCLI.pin(peer)) } catch { SyncCLI.report(error) }
        SyncCLI.say("approved=\(peer)")
    }
}

struct SyncServe: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "serve", abstract: "Listen for paired devices and run sessions (prints endpoint= then one line per session).")

    @OptionGroup var common: CommonOptions
    @Option(name: .long, help: "Listen address.") var host = "127.0.0.1"
    @Option(name: .long, help: "Listen port (0 picks one).") var port: UInt16 = 0
    @Option(name: .long, help: "Exit after this many sessions.") var count = 1
    @Option(name: .long, help: "Seconds before giving up.") var timeout = 120
    @Option(name: .long, help: .hidden) var closeBeforeBinary: Int?
    /// Test-environment substitute for an older build (never product behavior): leave this type out of HELLO.
    @Option(name: .long, help: .hidden) var withoutType: [String] = []

    func run() throws {
        let ctx = CLIContext(common)
        let s = try SyncCLI.enabled(ctx)
        s.adapter.supportedTypes.removeAll { withoutType.contains($0) }
        let local = SyncCLI.identity(ctx)
        let connector = SyncNWConnector(identity: local, listenHost: host)
        let handled = AsyncStream<Bool>.makeStream()
        let fault = closeBeforeBinary
        var ok = true
        SyncCLI.blocking(timeout: timeout) {
            let bound: UInt16
            do {
                bound = try await connector.listen(port: port, isAcceptable: { pin in (try? s.engine.peer(pin: pin)) != nil }, accept: { t in
                    Task {
                        let summary = await s.round(over: SyncCLI.faulted(t, closeBeforeBinary: fault), localPin: local.pin)
                        handled.continuation.yield(SyncCLI.summarize(summary))
                    }
                })
            } catch { SyncCLI.report(error) }
            SyncCLI.say("pin=\(local.pin.string)")
            SyncCLI.say("endpoint=\(host):\(bound)")
            SyncCLI.say("listening=true")
            var seen = 0
            for await result in handled.stream {
                ok = ok && result
                seen += 1
                if seen >= count { break }
            }
            connector.stopListening()
        }
        if !ok { throw ExitCode(1) }
    }
}

struct SyncConnect: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "connect", abstract: "Run one session with a paired device.")

    @OptionGroup var common: CommonOptions
    @Option(name: .long, help: "host:port of the other device.") var endpoint: String
    @Option(name: .long, help: "The paired device's pin.") var peer: String
    @Option(name: .long, help: "Seconds before giving up.") var timeout = 120
    @Option(name: .long, help: .hidden) var closeBeforeBinary: Int?

    func run() throws {
        let ctx = CLIContext(common)
        let s = try SyncCLI.enabled(ctx)
        let local = SyncCLI.identity(ctx)
        let pin = SyncCLI.pin(peer)
        guard (try? s.engine.peer(pin: pin)) != nil else { SyncCLI.fail("UNKNOWN_PEER", 3) }
        var ok = false
        SyncCLI.blocking(timeout: timeout) {
            do {
                let t = try await SyncNWConnector(identity: local).connect(to: SyncCLI.endpoint(endpoint), pin: pin)
                ok = SyncCLI.summarize(await s.round(over: SyncCLI.faulted(t, closeBeforeBinary: closeBeforeBinary), localPin: local.pin))
            } catch { SyncCLI.report(error) }
        }
        if !ok { throw ExitCode(1) }
    }
}

struct SyncStatus: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "status", abstract: "Show sync state: peers, grants, documents.")

    @OptionGroup var common: CommonOptions

    func run() throws {
        let ctx = CLIContext(common)
        let st = try SyncCLI.service(ctx).status()
        func roots(_ r: [SyncMessage.SubscribeRoot]) -> JSONValue {
            .array(r.map { .object(["id": .string($0.id.string), "recursive": .bool($0.recursive)]) })
        }
        let peers: [JSONValue] = st.peers.map { p in
            .object([
                "pin": .string(p.peer.pin.string), "name": .string(p.peer.name), "platform": .string(p.peer.platform.rawValue),
                "approvalPending": .bool(p.approvalPending),
                "grants": .array(p.grants.map { g in
                    .object(["epoch": .string(g.epoch.string), "state": .string(g.state.rawValue),
                             "outgoing": roots(g.outgoing), "incoming": roots(g.incoming)])
                }),
            ])
        }
        let json: JSONValue = .object([
            "enabled": .bool(st.enabled), "installation": st.installation.map { .string($0.string) } ?? .null,
            "generation": .int64(st.generation), "documents": .int(st.documents), "pendingTransfers": .int(st.pendingTransfers),
            "peers": .array(peers),
        ])
        ctx.emit(json: json, text: """
            enabled=\(st.enabled) documents=\(st.documents) pending=\(st.pendingTransfers) generation=\(st.generation)
            """ + st.peers.map { p in
                "\npeer=\(p.peer.pin.string) name=\(p.peer.name) grants=" + p.grants.map { "\($0.state.rawValue):\($0.epoch.string)" }.joined(separator: ",")
            }.joined())
    }
}

struct SyncRevoke: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "revoke", abstract: "Stop syncing with a device; it learns it in the next session. Content stays.")

    @OptionGroup var common: CommonOptions
    @Option(name: .long, help: "The paired device's pin.") var peer: String

    func run() throws {
        let s = try SyncCLI.enabled(CLIContext(common))
        do { try s.revoke(peer: SyncCLI.pin(peer)) } catch { SyncCLI.report(error) }
        SyncCLI.say("revoked=\(peer)")
    }
}

struct SyncForget: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "forget", abstract: "Forget a paired device (pin, grants, pending transfers). Content stays.")

    @OptionGroup var common: CommonOptions
    @Option(name: .long, help: "The paired device's pin.") var peer: String

    func run() throws {
        let s = try SyncCLI.enabled(CLIContext(common))
        do { try s.forget(peer: SyncCLI.pin(peer)) } catch { SyncCLI.report(error) }
        SyncCLI.say("forgotten=\(peer)")
    }
}
