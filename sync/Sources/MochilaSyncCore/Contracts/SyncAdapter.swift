import Foundation

/// A selectable root offered to a peer (ROOTS) and shown in the selection UI. `parent` is local only, for the tree view;
/// it is never sent.
public struct SyncRoot: Equatable, Sendable {
    public var id: WireUUID
    public var kind: SyncRootKind
    public var title: String
    public var parent: WireUUID?
    /// Current size of payloads and assets under this root, for the selection MB figures.
    public var bytes: Int
    /// A folder that is also a document with content of its own (a Lienzo board with sub-boards and its own cards):
    /// the device page lists it with the documents. Local only, never sent. Kotlin twin: `containerDocument`.
    public var containerDocument: Bool

    public init(id: WireUUID, kind: SyncRootKind, title: String, parent: WireUUID?, bytes: Int, containerDocument: Bool = false) {
        self.id = id
        self.kind = kind
        self.title = title
        self.parent = parent
        self.bytes = bytes
        self.containerDocument = containerDocument
    }

    /// Listed as a document on the device page: documents and container documents; never the library or a plain folder.
    public var listsAsDocument: Bool { kind == .document || (kind == .folder && containerDocument) }
}

extension SyncRoot {
    /// Bytes a selection of each root covers, as ROOTS discloses them: a document its own size; a folder its own size
    /// plus everything under it; the library every other root once (adapters differ in what they report for library
    /// and folder rows themselves, so containers are summed from their contents). Kotlin twin: `SyncRoot.subtreeBytes`.
    public static func subtreeBytes(_ roots: [SyncRoot]) -> [WireUUID: Int] {
        let library = Set(roots.filter { $0.kind == .library }.map(\.id))
        var children: [WireUUID: [SyncRoot]] = [:]
        for r in roots where r.kind != .library { if let p = r.parent { children[p, default: []].append(r) } }
        var memo: [WireUUID: Int] = [:]
        func size(_ r: SyncRoot, _ depth: Int) -> Int {
            if let m = memo[r.id] { return m }
            guard depth < 64 else { return r.bytes }
            let total = r.bytes + (children[r.id] ?? []).reduce(0) { $0 + size($1, depth + 1) }
            memo[r.id] = total
            return total
        }
        let everything = roots.filter { $0.kind != .library }.reduce(0) { $0 + $1.bytes }
        var out: [WireUUID: Int] = [:]
        for r in roots { out[r.id] = library.contains(r.id) ? max(r.bytes, everything) : size(r, 0) }
        return out
    }
}

/// Documents touched since a generation (RFC: a local generation is assigned on mutation; derived indexes ignored).
public struct SyncChangeFeed: Equatable, Sendable {
    /// The generation this feed is consistent with; pass it to the next `changes(since:)`.
    public var generation: Int64
    /// Logical documents whose synced content changed, deletions included. Sorted, no duplicates.
    public var documents: [WireUUID]

    public init(generation: Int64, documents: [WireUUID]) {
        self.generation = generation
        self.documents = documents
    }
}

/// What the receiving peer may see of this device's tree, for projecting moves and redacting references
/// (RFC «Lienzo moves across grants»). Documents outside it are never named in records, history or dependencies.
public struct SyncVisibility: Equatable, Sendable {
    public var documents: Set<WireUUID>
    public init(documents: Set<WireUUID>) { self.documents = documents }
    public func contains(_ doc: WireUUID) -> Bool { documents.contains(doc) }
}

/// One exported revision: canonical manifest bytes plus every record payload by hash. Assets are read on demand
/// through `SyncAdapter.readObject` because they can be hundreds of MB.
public struct SyncExportedRevision: Equatable, Sendable {
    public var manifest: SyncManifest
    /// `SyncManifestCodec.encode(manifest)`; its SHA-256 is the revision digest.
    public var manifestBytes: Data
    public var records: [SHA256Hex: Data]

    public init(manifest: SyncManifest, manifestBytes: Data, records: [SHA256Hex: Data]) {
        self.manifest = manifest
        self.manifestBytes = manifestBytes
        self.records = records
    }

    public var digest: SHA256Hex { SHA256Hex.digest(of: manifestBytes) }
}

/// Verified objects of one incoming plan, staged privately before commit (owner: T2). Every hash is verified in full.
public protocol SyncStaging: AnyObject {
    func contains(_ hash: SHA256Hex) -> Bool
    /// Whole object bytes (record payloads are small).
    func data(_ hash: SHA256Hex) throws -> Data
    /// A durable private file holding the object (assets); the adapter moves or copies it into place.
    func fileURL(_ hash: SHA256Hex) throws -> URL
}

/// An incoming revision whose manifest validated and whose closure is staged.
public struct SyncStagedRevision {
    public var manifest: SyncManifest
    public var digest: SHA256Hex
    public var peer: SHA256Hex
    public var staging: SyncStaging

    public init(manifest: SyncManifest, digest: SHA256Hex, peer: SHA256Hex, staging: SyncStaging) {
        self.manifest = manifest
        self.digest = digest
        self.peer = peer
        self.staging = staging
    }
}

/// The adapter's answer to `apply`.
public enum SyncApplyOutcome: Equatable, Sendable {
    case applied
    /// The local document moved past `expectedHead` under the write lock: report STALE_BASE, write nothing.
    case staleBase
    /// Unsaved editor state: write nothing and retry later (RFC: defer if unsaved edits exist).
    case deferred
}

/// A validation failure mapped to an ERROR code (INVALID_OBJECT or UNSUPPORTED_TYPE). `path` names fields and
/// indexes only, never values.
public struct SyncAdapterError: Error, Equatable, Sendable, CustomStringConvertible {
    public var code: SyncErrorCode
    public var path: String

    public init(_ code: SyncErrorCode, _ path: String) {
        self.code = code
        self.path = path
    }

    public var description: String { "\(code.rawValue) at \(path)" }
}

/// Text the review screen shows for each input; produced locally, never sent.
public struct SyncReviewPreview: Equatable, Sendable {
    public var title: String
    public var localSummary: String
    public var remoteSummary: String
    /// When each version was last edited, as far as the adapter knows (the records' own edit times); nil reads «Hora
    /// desconocida». Without them the user picks between two versions blind (fix round 2).
    public var localEditedAt: Date?
    public var remoteEditedAt: Date?

    public init(title: String, localSummary: String, remoteSummary: String, localEditedAt: Date? = nil,
                remoteEditedAt: Date? = nil) {
        self.title = title
        self.localSummary = localSummary
        self.remoteSummary = remoteSummary
        self.localEditedAt = localEditedAt
        self.remoteEditedAt = remoteEditedAt
    }
}

/// What each app implements (owners: T5 Libreta, T6 Lienzo). Kotlin twin: `SyncAdapter` in SyncAdapter.kt.
///
/// Calls marked «in transaction» run inside `SyncStore.transaction` on the same connection, so the adapter's rows,
/// the engine's mappings, history and receipt commit together. The adapter never opens its own transaction there.
public protocol SyncAdapter: AnyObject {
    /// HELLO `app`, for example "libreta".
    var app: String { get }
    /// HELLO `adapter`.
    var adapterVersion: Int { get }
    /// Structural and element type IDs with a working encoder, decoder and validator, strictly ascending.
    var supportedTypes: [String] { get }

    // MARK: Selection

    /// The library root, folders and documents this device can offer, for ROOTS and the selection UI.
    func roots() throws -> [SyncRoot]
    /// Expands roots over current descendants (recursive roots include future children), deduplicated and sorted.
    func documents(in roots: [SyncMessage.SubscribeRoot]) throws -> [WireUUID]
    /// Display title of a document, including one in trash.
    func title(doc: WireUUID) throws -> String?
    /// Documents outside `scope` that documents inside it reference (a Lienzo board or ref card naming a board the
    /// pair does not keep): the UI shows them «Fuera de la selección» (PRD «First use»). Default: none.
    func referencedOutside(scope: Set<WireUUID>) throws -> Set<WireUUID>

    // MARK: Change feed

    /// The current generation (bumped once per outer write).
    func generation() throws -> Int64
    func changes(since generation: Int64) throws -> SyncChangeFeed

    // MARK: Export

    /// Exports a consistent read of `doc` as revision `rev` with the given parents. A document removed locally
    /// exports a `delete` manifest with its affected IDs; a move out of `visibility` exports an `exit`.
    func export(doc: WireUUID, rev: WireUUID, parents: [WireUUID], author: WireUUID, visibility: SyncVisibility) throws
        -> SyncExportedRevision
    /// Bytes of a payload or asset referenced by a manifest this device exported or holds. Never a general lookup:
    /// the engine checks authorization before calling.
    func readObject(_ hash: SHA256Hex, offset: Int, length: Int) throws -> Data
    /// Whether the object is already held locally (verified), so it is not requested again.
    func holds(_ hash: SHA256Hex) throws -> Bool

    // MARK: Apply

    /// Local costs beyond the download (RFC «Space reservation»).
    func estimateApply(_ manifest: SyncManifest) throws -> SyncApplyCost
    /// Decodes every staged record and checks references, ordering and app invariants. Throws `SyncAdapterError`.
    func validate(_ revision: SyncStagedRevision) throws
    /// In transaction: writes the revision over the local document if its head is still `expectedHead`.
    /// Deletions move content to recoverable trash; a remote page removal trashes the page.
    func apply(_ revision: SyncStagedRevision, expectedHead: WireUUID?) throws -> SyncApplyOutcome

    // MARK: Review

    /// In transaction: persists the remote snapshot and pins the local input for review. Leaves the head unchanged.
    func storeReviewInput(_ revision: SyncStagedRevision, review: SyncReviewRecord) throws
    func reviewPreview(_ review: SyncReviewRecord) throws -> SyncReviewPreview
    /// In transaction: applies the choice. `keepBoth` forks the remote branch under `fork` (a fresh logical doc ID
    /// the engine allocates and reuses on retry). The engine then exports the resolution revision with both parents.
    func resolve(_ review: SyncReviewRecord, choice: SyncReviewChoice, fork: WireUUID?) throws

    // MARK: Trash

    /// In transaction: restores a trashed document; the engine then exports a `restore` revision.
    func restore(doc: WireUUID) throws
    /// Removes restorable payloads after the retention; the engine keeps the marker.
    func purge(doc: WireUUID) throws

    // MARK: Existing libraries (defaulted in Reconcile/Duplicates.swift)

    /// In transaction: the local document `doc` takes the logical ID `remote` after the user confirmed a suspected
    /// duplicate (`SyncDuplicates.link`). Its records keep their own logical IDs.
    func relink(doc: WireUUID, to remote: WireUUID) throws

    /// Whether a document this device does not hold yet lies inside `roots` (the agreed scope), judged from its
    /// validated manifest, for example a notebook whose folder is a selected folder. Called only when a recursive
    /// container root could cover it; a document listed as a root is always admitted. Default: true.
    func admitsNew(_ manifest: SyncManifest, in roots: [SyncMessage.SubscribeRoot]) throws -> Bool
    /// The order to offer `docs` in (given in UUID order): a receiver applies plans as they arrive, so containers
    /// should come before what they hold, and a container's deletion after its contents' deletions (Libreta: a
    /// notebook whose folder has not arrived is outside the agreed scope at commit). Default: unchanged.
    func planOrder(_ docs: [WireUUID]) throws -> [WireUUID]
}

extension SyncAdapter {
    public func admitsNew(_ manifest: SyncManifest, in roots: [SyncMessage.SubscribeRoot]) throws -> Bool { true }
    public func planOrder(_ docs: [WireUUID]) throws -> [WireUUID] { docs }
}

extension SyncAdapter {
    public func referencedOutside(scope: Set<WireUUID>) throws -> Set<WireUUID> { [] }
}
