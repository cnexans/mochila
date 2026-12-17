import ArgumentParser
import Foundation
import LienzoCore
import LienzoSync
import MochilaSyncCore

/// `lienzo sync receive|commit|store-review|reviews|resolve|roots|duplicates|link`: durable review and existing-library
/// tools over the engine tables of this library (`SyncReviewLedger`, `SyncDuplicates`). No sockets: documents travel as
/// export-doc JSON, so the Kotlin cross-checks (LIENZO_CLI) can play the other device, including across restarts (each
/// command is a fresh process).
struct SyncCLISession {
    let store: LienzoStore
    let adapter: LienzoSyncAdapter
    let sync: SQLSyncStore

    init(_ common: CommonOptions) throws {
        store = try CLIContext(common, nil).openStore()
        adapter = LienzoSyncAdapter(store: store)
        try adapter.enable()
        sync = SQLSyncStore(sql: LienzoSyncSQL(store: store))
        try sync.enable()
    }

    var ledger: SyncReviewLedger { SyncReviewLedger(store: sync, adapter: adapter) }
    var everything: SyncVisibility { SyncVisibility(documents: Set(((try? adapter.roots()) ?? []).map(\.id))) }

    static func uuid(_ s: String, _ what: String) throws -> WireUUID {
        guard let u = WireUUID(s) else { throw LienzoError(.invalid, "\(what) is not a lowercase UUID") }
        return u
    }

    static func pin(_ s: String?) throws -> SHA256Hex {
        guard let p = SHA256Hex(s ?? String(repeating: "0", count: 64)) else { throw LienzoError(.invalid, "--peer is not a SHA-256") }
        return p
    }

    func doc(_ doc: String?, board: String?) throws -> WireUUID {
        if let doc { return try Self.uuid(doc, "--doc") }
        if let board { return try adapter.ids.logicalOrCreate(.board, try store.resolveBoard(board).id) }
        throw LienzoError(.invalid, "give --doc or --board")
    }

    /// Reads export-doc JSON (file or stdin) into a staged revision whose staging also holds the manifest.
    func staged(_ input: String?, peer: SHA256Hex) throws -> (SyncStagedRevision, Data, LienzoMemoryStaging) {
        let raw = try input.map { try Data(contentsOf: Parse.fileURL($0)) } ?? FileHandle.standardInput.readDataToEndOfFile()
        let json = try LienzoJSON.decoder.decode(JSONValue.self, from: raw)
        func b64(_ v: JSONValue?) throws -> Data {
            guard let s = v?.stringValue, let d = Data(base64Encoded: s) else { throw LienzoError(.invalid, "bad base64 in export-doc JSON") }
            return d
        }
        let manifestBytes = try b64(json["manifest"])
        let manifest = try SyncManifestCodec.decode(manifestBytes, expecting: SyncProtocolID(app: LienzoSyncAdapter.appID))
        let staging = LienzoMemoryStaging(directory: store.location.root.appendingPathComponent(".staging/sync-\(UUID().uuidString)"))
        _ = staging.add(manifestBytes)
        for r in (json["records"]?.arrayValue ?? []) + (json["assets"]?.arrayValue ?? []) { _ = staging.add(try b64(r["data"])) }
        let revision = SyncStagedRevision(manifest: manifest, digest: SHA256Hex.digest(of: manifestBytes), peer: peer, staging: staging)
        return (revision, manifestBytes, staging)
    }

    func record(_ m: SyncManifest, bytes: Data) throws {
        let digest = SHA256Hex.digest(of: bytes)
        try sync.saveManifest(bytes, digest: digest)
        try sync.saveRevision(SyncStoredRevision(doc: m.doc, rev: m.rev, parents: m.parents, digest: digest, kind: m.kind, author: m.author))
        try sync.setHead(doc: m.doc, rev: m.rev)
    }

    static func adapterError<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch let e as SyncAdapterError {
            throw LienzoError(.invalid, "sync: \(e.code.rawValue) at \(e.path)")
        } catch let e as SyncReconcileError {
            throw LienzoError(.conflict, "sync: \(e)")
        }
    }
}

struct SyncReceiveCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "receive",
        abstract: "Apply one export-doc JSON document as a fast-forward and record it as the board's head.")
    @Option(help: ArgumentHelp("export-doc JSON file (default: stdin).", valueName: "file")) var input: String?
    @Option(help: "Sending peer fingerprint (SHA-256 hex; default: zeros).") var peer: String?
    @OptionGroup var common: CommonOptions

    func run() throws {
        let s = try SyncCLISession(common)
        let (revision, bytes, staging) = try s.staged(input, peer: try SyncCLISession.pin(peer))
        defer { try? FileManager.default.removeItem(at: staging.directory) }
        let outcome = try SyncCLISession.adapterError {
            try s.sync.transaction { () -> SyncApplyOutcome in
                let o = try s.adapter.apply(revision, expectedHead: nil)
                if o == .applied { try s.record(revision.manifest, bytes: bytes) }
                return o
            }
        }
        Console.out(Console.jsonLine(.object(["doc": .string(revision.manifest.doc.string), "rev": .string(revision.manifest.rev.string),
                                              "outcome": .string("\(outcome)")])))
    }
}

struct SyncCommitCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "commit",
        abstract: "Export a board as a new local revision on top of its head, record it and print it as export-doc JSON.")
    @Option(help: "Logical document UUID (or use --board).") var doc: String?
    @Option(help: "Board reference.") var board: String?
    @Option(help: "Revision UUID (default: random).") var rev: String?
    @OptionGroup var common: CommonOptions

    func run() throws {
        let s = try SyncCLISession(common)
        let docID = try s.doc(doc, board: board)
        let parents = try s.sync.heads(doc: docID).map(\.rev)
        let r = try s.adapter.export(doc: docID, rev: try rev.map { try SyncCLISession.uuid($0, "--rev") } ?? .random(), parents: parents,
                                     author: try s.sync.installation(), visibility: s.everything)
        try s.sync.transaction { try s.record(r.manifest, bytes: r.manifestBytes) }
        var assets: [SHA256Hex: Data] = [:]
        for a in r.manifest.records.flatMap(\.assets) { assets[a.hash] = try s.adapter.readObject(a.hash, offset: 0, length: a.bytes) }
        var json = SyncDocJSON.encode(r, assets: assets)
        if case .object(var o) = json {
            o["doc"] = .string(docID.string); o["rev"] = .string(r.manifest.rev.string)
            json = .object(o)
        }
        Console.out(Console.jsonLine(json))
    }
}

struct SyncStoreReviewCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "store-review",
        abstract: "Store a diverging export-doc JSON as the remote input of a review (STORED); the board does not change.")
    @Option(help: ArgumentHelp("export-doc JSON file (default: stdin).", valueName: "file")) var input: String?
    @Option(help: "Sending peer fingerprint (SHA-256 hex; default: zeros).") var peer: String?
    @OptionGroup var common: CommonOptions

    func run() throws {
        let s = try SyncCLISession(common)
        let pin = try SyncCLISession.pin(peer)
        let (revision, bytes, staging) = try s.staged(input, peer: pin)
        defer { try? FileManager.default.removeItem(at: staging.directory) }
        let m = revision.manifest
        guard let local = try s.sync.heads(doc: m.doc).first else { throw LienzoError(.notFound, "no local head for \(m.doc.string)") }
        let plan = SyncMessage.Plan(id: SyncDerivedID.uuid("plan:\(pin.string):\(m.rev.string)"), doc: m.doc, base: nil, head: m.rev,
                                    epoch: SyncDerivedID.uuid("epoch:cli"), manifestHash: revision.digest, bytes: bytes.count,
                                    requiredTypes: m.requiredTypes, mode: .review)
        let receipt = try SyncCLISession.adapterError { () -> SyncStoredReceipt in
            try s.adapter.validate(revision)
            let review = try s.ledger.open(doc: m.doc, localHead: local.rev, remoteHead: m.rev, peer: pin)
            _ = review
            return try s.ledger.storeRemoteInput(plan: plan, revision: revision)
        }
        let review = SyncDerivedID.review(doc: m.doc, local.rev, m.rev)
        Console.out(Console.jsonLine(.object(["review": .string((try s.ledger.pending().first { $0.doc == m.doc }?.id ?? review).string),
                                              "doc": .string(m.doc.string), "outcome": .string("\(receipt.outcome)")])))
    }
}

struct SyncReviewsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "reviews",
        abstract: "List unresolved reviews (one JSON line each): state, both heads and the review preview.")
    @OptionGroup var common: CommonOptions

    func run() throws {
        let s = try SyncCLISession(common)
        for r in try s.ledger.pending() {
            let p = try s.adapter.reviewPreview(r)
            Console.out(Console.jsonLine(.object([
                "review": .string(r.id.string), "doc": .string(r.doc.string), "state": .string(r.state.rawValue),
                "localHead": .string(r.localHead.string), "remoteHead": .string(r.remoteHead.string),
                "title": .string(p.title), "local": .string(p.localSummary), "remote": .string(p.remoteSummary),
            ])))
        }
    }
}

struct SyncResolveCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "resolve",
        abstract: "Resolve a ready review offline: keep-local, keep-remote or keep-both (forks the received board).")
    @Option(help: "Review UUID.") var review: String
    @Option(help: "keep-local, keep-remote or keep-both.") var choice: String
    @OptionGroup var common: CommonOptions

    func run() throws {
        let s = try SyncCLISession(common)
        let id = try SyncCLISession.uuid(review, "--review")
        let c: SyncReviewChoice
        switch choice {
        case "keep-local": c = .keepLocal
        case "keep-remote": c = .keepRemote
        case "keep-both": c = .keepBoth
        default: throw LienzoError(.invalid, "--choice must be keep-local, keep-remote or keep-both")
        }
        let r = try SyncCLISession.adapterError { try s.ledger.resolve(id: id, choice: c, visibility: s.everything) }
        var o: [String: JSONValue] = ["review": .string(id.string), "doc": .string(r.doc.string), "rev": .string(r.revision.rev.string),
                                      "parents": .array(r.revision.parents.map { .string($0.string) })]
        if let f = r.fork { o["fork"] = .string(f.doc.string); o["forkRev"] = .string(f.rev.string) }
        Console.out(Console.jsonLine(.object(o)))
    }
}

struct SyncRootsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "roots", abstract: "Print the ROOTS this library offers: [{id, kind, title}].")
    @OptionGroup var common: CommonOptions

    func run() throws {
        let s = try SyncCLISession(common)
        Console.out(Console.jsonLine(.array(try s.adapter.roots().map {
            .object(["id": .string($0.id.string), "kind": .string($0.kind.rawValue), "title": .string($0.title)])
        })))
    }
}

struct SyncDuplicatesCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "duplicates",
        abstract: "Suspected duplicates against a peer's ROOTS JSON (same kind and title, no common lineage). Nothing is linked.")
    @Option(help: ArgumentHelp("The peer's roots JSON ([{id, kind, title}]; default: stdin).", valueName: "file")) var remote: String?
    @OptionGroup var common: CommonOptions

    func run() throws {
        let s = try SyncCLISession(common)
        let raw = try remote.map { try Data(contentsOf: Parse.fileURL($0)) } ?? FileHandle.standardInput.readDataToEndOfFile()
        let json = try LienzoJSON.decoder.decode(JSONValue.self, from: raw)
        let entries: [SyncMessage.RootEntry] = try (json.arrayValue ?? []).map { e in
            guard let id = e["id"]?.stringValue.flatMap(WireUUID.init), let kind = e["kind"]?.stringValue.flatMap(SyncRootKind.init(rawValue:)),
                  let title = e["title"]?.stringValue else { throw LienzoError(.invalid, "bad roots entry") }
            return SyncMessage.RootEntry(id: id, kind: kind, title: title)
        }
        Console.out(Console.jsonLine(.array(SyncDuplicates.suspected(local: try s.adapter.roots(), remote: entries).map {
            .object(["local": .string($0.local.string), "remote": .string($0.remote.string), "kind": .string($0.kind.rawValue),
                     "localTitle": .string($0.localTitle), "remoteTitle": .string($0.remoteTitle)])
        })))
    }
}

struct SyncLinkCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "link",
        abstract: "Confirm a suspected duplicate: the local board takes the remote ID with no common history, so the next sync opens a review.")
    @Option(help: "Local document UUID.") var local: String
    @Option(help: "Remote document UUID.") var remote: String
    @OptionGroup var common: CommonOptions

    func run() throws {
        let s = try SyncCLISession(common)
        let l = try SyncCLISession.uuid(local, "--local"), r = try SyncCLISession.uuid(remote, "--remote")
        let candidate = SyncDuplicateCandidate(local: l, remote: r, kind: .document, localTitle: "", remoteTitle: "")
        let rev = try SyncCLISession.adapterError { try SyncDuplicates.link(candidate, store: s.sync, adapter: s.adapter) }
        Console.out(Console.jsonLine(.object(["doc": .string(r.string), "rev": .string(rev.rev.string)])))
    }
}
