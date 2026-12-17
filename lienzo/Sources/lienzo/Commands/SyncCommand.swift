import ArgumentParser
import Foundation
import LienzoCore
import LienzoSync
import MochilaSyncCore

/// `lienzo sync …`: adapter-level tools for the personal-device sync (export and apply one board document as the wire
/// records). Used by the Swift ↔ Kotlin cross-checks (LIENZO_CLI) and for inspection; never opens a socket.
struct SyncCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "sync",
        abstract: "Sync adapter tools: enable change capture, export or apply one board document as wire records.",
        subcommands: [SyncEnableCommand.self, SyncExportDocCommand.self, SyncApplyDocCommand.self]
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

extension SyncCommand {
    /// Review and existing-library tools (SyncReviewCommands.swift).
    static let reviewSubcommands: [ParsableCommand.Type] = [
        SyncReceiveCommand.self, SyncCommitCommand.self, SyncStoreReviewCommand.self, SyncReviewsCommand.self,
        SyncResolveCommand.self, SyncRootsCommand.self, SyncDuplicatesCommand.self, SyncLinkCommand.self,
    ]
}
