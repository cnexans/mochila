import ArgumentParser
import Foundation
import LienzoCore
import LienzoSync
import MochilaSyncCore
import MochilaSyncNet

/// `lienzo sync …`: the personal-device sync from the command line. Adapter-level tools export and apply one board
/// document as wire records; `identity`, `trust`, `propose`, `revoke`, `status`, `serve` and `connect` run real sessions
/// (TLS 1.3, pinned P-256 keys) through `LienzoSyncService`. Used by the Swift ↔ Kotlin cross-checks (LIENZO_CLI).
struct SyncCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sync",
        abstract: "Personal-device sync: identity, trust, selection, sessions over TLS, and adapter tools.",
        subcommands: [SyncEnableCommand.self, SyncExportDocCommand.self, SyncApplyDocCommand.self, SyncIdentityCommand.self,
                      SyncTrustCommand.self, SyncProposeCommand.self, SyncRevokeCommand.self, SyncStatusCommand.self,
                      SyncServeCommand.self, SyncConnectCommand.self]
            + SyncCommand.reviewSubcommands)
}

struct SyncEnableCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "enable", abstract: "Create the sync adapter tables and turn change capture on.")
    @OptionGroup var common: CommonOptions

    func run() throws {
        let ctx = CLIContext(common, nil)
        let store = try ctx.openStore()
        try LienzoSyncAdapter(store: store).enable()
        Console.out(Console.jsonLine(.object(["enabled": .bool(true), "generation": .int(Int(try store.syncGeneration()))])))
    }
}

/// The JSON a document travels in between CLIs and tests: digest, manifest and record payloads in base64 (exact bytes).
enum SyncDocJSON {
    static func encode(_ r: SyncExportedRevision, assets: [SHA256Hex: Data]) -> JSONValue {
        .object([
            "digest": .string(r.digest.string),
            "manifest": .string(r.manifestBytes.base64EncodedString()),
            "records": .array(r.records.keys.sorted().map { .object(["hash": .string($0.string), "data": .string(r.records[$0]!.base64EncodedString())]) }),
            "assets": .array(assets.keys.sorted().map { .object(["hash": .string($0.string), "data": .string(assets[$0]!.base64EncodedString())]) }),
        ])
    }
}

struct SyncExportDocCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "export-doc",
        abstract: "Export one board document (manifest, record payloads and assets, base64) as JSON on stdout.")

    @Option(help: "Logical document UUID (or use --board).") var doc: String?
    @Option(help: "Board reference (allocates its logical ID when missing).") var board: String?
    @Option(help: "Revision UUID (default: random).") var rev: String?
    @Option(help: "Author UUID (default: the document UUID).") var author: String?
    @Option(help: "Parent revision UUID (repeatable).") var parent: [String] = []
    @Option(help: "Logical board UUID the receiver may see (repeatable; the document itself always is).") var visible: [String] = []
    @Flag(help: "Include asset bytes.") var withAssets = false
    @OptionGroup var common: CommonOptions

    func run() throws {
        let ctx = CLIContext(common, nil)
        let store = try ctx.openStore()
        let adapter = LienzoSyncAdapter(store: store)
        try adapter.enable()
        func uuid(_ s: String, _ what: String) throws -> WireUUID {
            guard let u = WireUUID(s) else { throw LienzoError(.invalid, "\(what) is not a lowercase UUID") }
            return u
        }
        let docID: WireUUID
        if let doc {
            docID = try uuid(doc, "--doc")
        } else if let board {
            docID = try adapter.ids.logicalOrCreate(.board, try store.resolveBoard(board).id)
        } else {
            throw LienzoError(.invalid, "give --doc or --board")
        }
        let r = try adapter.export(doc: docID, rev: try rev.map { try uuid($0, "--rev") } ?? .random(),
                                   parents: try parent.map { try uuid($0, "--parent") },
                                   author: try author.map { try uuid($0, "--author") } ?? docID,
                                   visibility: SyncVisibility(documents: Set(try visible.map { try uuid($0, "--visible") })))
        var assets: [SHA256Hex: Data] = [:]
        if withAssets {
            for a in r.manifest.records.flatMap(\.assets) { assets[a.hash] = try adapter.readObject(a.hash, offset: 0, length: a.bytes) }
        }
        Console.out(Console.jsonLine(SyncDocJSON.encode(r, assets: assets)))
    }
}

struct SyncApplyDocCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "apply-doc",
        abstract: "Validate and apply one board document read as export-doc JSON (stdin or --input) into this library.")

    @Option(help: ArgumentHelp("export-doc JSON file (default: stdin).", valueName: "file")) var input: String?
    @Option(help: "Sending peer fingerprint (SHA-256 hex; default: zeros).") var peer: String?
    @OptionGroup var common: CommonOptions

    func run() throws {
        let ctx = CLIContext(common, nil)
        let store = try ctx.openStore()
        let adapter = LienzoSyncAdapter(store: store)
        try adapter.enable()
        let raw = try input.map { try Data(contentsOf: Parse.fileURL($0)) } ?? FileHandle.standardInput.readDataToEndOfFile()
        let json = try LienzoJSON.decoder.decode(JSONValue.self, from: raw)
        func b64(_ v: JSONValue?) throws -> Data {
            guard let s = v?.stringValue, let d = Data(base64Encoded: s) else { throw LienzoError(.invalid, "bad base64 in export-doc JSON") }
            return d
        }
        let manifestBytes = try b64(json["manifest"])
        let manifest = try SyncManifestCodec.decode(manifestBytes, expecting: SyncProtocolID(app: LienzoSyncAdapter.appID))
        let staging = LienzoMemoryStaging(directory: store.location.root.appendingPathComponent(".staging/sync-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: staging.directory) }
        for r in (json["records"]?.arrayValue ?? []) + (json["assets"]?.arrayValue ?? []) { _ = staging.add(try b64(r["data"])) }
        let peerHash = SHA256Hex(peer ?? String(repeating: "0", count: 64)) ?? SHA256Hex(String(repeating: "0", count: 64))!
        let revision = SyncStagedRevision(manifest: manifest, digest: SHA256Hex.digest(of: manifestBytes), peer: peerHash, staging: staging)
        let outcome: SyncApplyOutcome
        do {
            outcome = try adapter.apply(revision, expectedHead: nil)
        } catch let e as SyncAdapterError {
            throw LienzoError(.invalid, "sync: \(e.code.rawValue) at \(e.path)")
        }
        Console.out(Console.jsonLine(.object(["doc": .string(manifest.doc.string), "outcome": .string("\(outcome)"),
                                              "generation": .int(Int(try store.syncGeneration()))])))
    }
}

// MARK: Sessions (TLS 1.3, pinned peers)

/// Where the CLI keeps this library's sync key: `<library>/.sync/identity/lienzo.p256` (the apps use the Keychain).
enum SyncCLI {
    static func service(_ common: CommonOptions) throws -> LienzoSyncService {
        let store = try CLIContext(common, nil).openStore()
        store.postsNotifications = false
        let service = LienzoSyncService(store: store)
        try service.enable()
        return service
    }

    static func identity(_ service: LienzoSyncService) throws -> SyncLocalIdentity {
        let dir = service.store.location.root.appendingPathComponent(".sync/identity", isDirectory: true)
        return try SyncKeyStorageIdentityProvider(storage: SyncFileKeyStorage(directory: dir)).loadOrCreate(app: LienzoSyncAdapter.appID)
    }

    static func pin(_ s: String, _ what: String) throws -> SHA256Hex {
        guard let p = SHA256Hex(s) else { throw LienzoError(.invalid, "\(what) is not a lowercase SHA-256 hex pin") }
        return p
    }

    static func uuid(_ s: String, _ what: String) throws -> WireUUID {
        guard let u = WireUUID(s) else { throw LienzoError(.invalid, "\(what) is not a lowercase UUID") }
        return u
    }

    static func endpoint(_ s: String) throws -> SyncEndpoint {
        guard let colon = s.lastIndex(of: ":"), let port = UInt16(s[s.index(after: colon)...]), colon > s.startIndex else {
            throw LienzoError(.invalid, "--endpoint must be host:port")
        }
        return SyncEndpoint(host: String(s[..<colon]), port: port)
    }

    /// One JSON line per session: how it ended, receipts by document, bytes and per-plan errors.
    static func report(_ summary: SyncSessionSummary, hooks: LienzoSyncAutoHooks, peer: SHA256Hex) -> JSONValue {
        var o = LienzoSyncService.describe(summary)
        func docs(_ d: SyncPlanDirection) -> JSONValue {
            .object(Dictionary(uniqueKeysWithValues: hooks.outcomes(d).map { k, v -> (String, JSONValue) in
                let name: String
                switch v {
                case .committed: name = "committed"
                case .stored: name = "stored"
                case .conflict: name = "conflict"
                case .rejected(let c): name = "rejected:\(c.rawValue)"
                }
                return (k.string, .string(name))
            }))
        }
        o["sent"] = docs(.outgoing)
        o["received"] = docs(.incoming)
        o["errors"] = .array(hooks.planErrors.map { .string($0.rawValue) })
        o["peer"] = .string(peer.string)
        return .object(o)
    }

    static func run(_ service: LienzoSyncService, over transport: SyncTransport, local: SyncLocalIdentity, approve: Bool) async -> JSONValue {
        let hooks = LienzoSyncAutoHooks(approve: approve)
        let summary = await service.session(localPin: local.pin, hooks: hooks).run(over: transport)
        transport.close()
        return report(summary, hooks: hooks, peer: transport.peerPin)
    }
}

struct SyncIdentityCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "identity",
                                                    abstract: "Print this library's sync pin (creates its P-256 key on first use).")
    @OptionGroup var common: CommonOptions

    func run() throws {
        let service = try SyncCLI.service(common)
        let local = try SyncCLI.identity(service)
        Console.out(Console.jsonLine(.object(["pin": .string(local.pin.string), "installation": .string(try service.engine.installation().string),
                                              "library": .string(try service.library().string)])))
    }
}

struct SyncTrustCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "trust",
        abstract: "Trust a peer by its pin (test and recovery path; devices pair with a QR or code in the apps).")
    @Option(help: "Peer pin (SHA-256 hex of its public key).") var pin: String
    @Option(help: "Name shown for the peer.") var name = "peer"
    @OptionGroup var common: CommonOptions

    func run() throws {
        let service = try SyncCLI.service(common)
        let p = try SyncCLI.pin(pin, "--pin")
        try service.trust(pin: p, name: name)
        Console.out(Console.jsonLine(.object(["trusted": .string(p.string)])))
    }
}

struct SyncProposeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "propose",
        abstract: "Propose offering boards to a trusted peer; the next session asks it to approve the exact selection.")
    @Option(help: "Peer pin.") var peer: String
    @Option(help: "Board reference to offer with its sub-boards (repeatable).") var board: [String] = []
    @Option(help: "Logical document UUID to offer with its sub-boards (repeatable).") var doc: [String] = []
    @Flag(help: "Offer the whole library.") var library = false
    @OptionGroup var common: CommonOptions

    func run() throws {
        let service = try SyncCLI.service(common)
        var roots: [WireUUID] = try doc.map { try SyncCLI.uuid($0, "--doc") }
        for b in board { roots.append(try service.logicalBoard(try service.store.resolveBoard(b).id)) }
        if library { roots.append(try service.library()) }
        guard !roots.isEmpty else { throw LienzoError(.invalid, "give --board, --doc or --library") }
        let epoch = try service.propose(peer: try SyncCLI.pin(peer, "--peer"),
                                        roots: roots.map { SyncMessage.SubscribeRoot(id: $0, recursive: true) })
        Console.out(Console.jsonLine(.object(["epoch": .string(epoch.string), "roots": .array(roots.map { .string($0.string) })])))
    }
}

struct SyncRevokeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "revoke",
                                                    abstract: "Stop syncing with a peer: later edits stay on this device.")
    @Option(help: "Peer pin.") var peer: String
    @OptionGroup var common: CommonOptions

    func run() throws {
        let service = try SyncCLI.service(common)
        let p = try SyncCLI.pin(peer, "--peer")
        try service.revoke(peer: p)
        Console.out(Console.jsonLine(.object(["revoked": .string(p.string)])))
    }
}

struct SyncStatusCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "status", abstract: "Peers, grants and the documents in scope.")
    @OptionGroup var common: CommonOptions

    func run() throws {
        let service = try SyncCLI.service(common)
        var peers: [JSONValue] = []
        for p in try service.engine.peers() {
            let grants = try service.engine.grants(peer: p.pin).map { g -> JSONValue in
                .object(["epoch": .string(g.epoch.string), "state": .string(g.state.rawValue),
                         "outgoing": .array(g.outgoing.map { .string($0.id.string) }),
                         "incoming": .array(g.incoming.map { .string($0.id.string) })])
            }
            peers.append(.object(["pin": .string(p.pin.string), "name": .string(p.name), "grants": .array(grants)]))
        }
        let scope = try service.scopeDocuments().sorted().map { JSONValue.string($0.string) }
        Console.out(Console.jsonLine(.object(["peers": .array(peers), "scope": .array(scope),
                                              "generation": .number(Double(try service.store.syncGeneration()))])))
    }
}

struct SyncServeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "serve",
        abstract: "Listen for trusted peers and run one session per connection (prints the port, then one line per session).")
    @Option(help: "Address to listen on.") var host = "127.0.0.1"
    @Option(help: "Port (0 picks a free one).") var port: UInt16 = 0
    @Option(help: "Sessions to run before exiting.") var count = 1
    @Flag(help: "Refuse incoming selection proposals (default: approve).") var refuse = false
    /// Test-environment substitute for an older build (never product behavior): leave this type out of HELLO.
    @Option(name: .long, help: .hidden) var withoutType: [String] = []
    @OptionGroup var common: CommonOptions

    func run() throws {
        let service = try SyncCLI.service(common)
        service.adapter.supportedTypes.removeAll { withoutType.contains($0) }
        let local = try SyncCLI.identity(service)
        let engine = service.engine
        let approve = !refuse
        let sessions = count
        let connector = SyncNWConnector(identity: local, listenHost: host)
        let results = AsyncStream<JSONValue>.makeStream()
        let bound = try AsyncBridge.run {
            try await connector.listen(port: self.port, isAcceptable: { pin in (try? engine.peer(pin: pin)) != nil }, accept: { transport in
                Task { results.continuation.yield(await SyncCLI.run(service, over: transport, local: local, approve: approve)) }
            })
        }
        Console.out(Console.jsonLine(.object(["listening": .bool(true), "port": .number(Double(bound)), "pin": .string(local.pin.string)])))
        let ok = AsyncBridge.value {
            var ok = true
            var seen = 0
            for await line in results.stream {
                Console.out(Console.jsonLine(line))
                ok = ok && line["end"]?.stringValue == "done"
                seen += 1
                if seen >= sessions { break }
            }
            return ok
        }
        connector.stopListening()
        if !ok { throw ExitCode(1) }
    }
}

struct SyncConnectCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "connect",
                                                    abstract: "Connect to a trusted peer and run one session (prints one JSON line).")
    @Option(help: "host:port of the peer's listener.") var endpoint: String
    @Option(help: "The peer's pin.") var pin: String
    @Flag(help: "Refuse incoming selection proposals (default: approve).") var refuse = false
    @OptionGroup var common: CommonOptions

    func run() throws {
        let service = try SyncCLI.service(common)
        let local = try SyncCLI.identity(service)
        let peer = try SyncCLI.pin(pin, "--pin")
        guard try service.engine.peer(pin: peer) != nil else { throw LienzoError(.invalid, "unknown peer: run `lienzo sync trust` first") }
        let target = try SyncCLI.endpoint(endpoint)
        let approve = !refuse
        let line = try AsyncBridge.run {
            let transport = try await SyncNWConnector(identity: local).connect(to: target, pin: peer)
            return await SyncCLI.run(service, over: transport, local: local, approve: approve)
        }
        Console.out(Console.jsonLine(line))
        if line["end"]?.stringValue != "done" { throw ExitCode(1) }
    }
}

extension SyncCommand {
    /// Review and existing-library tools (SyncReviewCommands.swift).
    static let reviewSubcommands: [ParsableCommand.Type] = [
        SyncReceiveCommand.self, SyncCommitCommand.self, SyncStoreReviewCommand.self, SyncReviewsCommand.self,
        SyncResolveCommand.self, SyncRootsCommand.self, SyncDuplicatesCommand.self, SyncLinkCommand.self,
    ]
}
