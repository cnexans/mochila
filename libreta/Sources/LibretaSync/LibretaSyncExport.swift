import Foundation
@_spi(Sync) import LibretaCore
import MochilaSyncCore

/// One record of an exported document before it becomes a manifest descriptor.
struct LibretaSyncRecord {
    var id: WireUUID
    var type: String
    var payload: Data
    var refs: [WireUUID]
    var assets: [SyncAssetRef]

    var descriptor: SyncRecordDescriptor {
        let refs = Array(Set(refs)).sorted()
        var seen = Set<SHA256Hex>()
        let assets = self.assets.filter { seen.insert($0.hash).inserted }.sorted { $0.hash < $1.hash }
        return SyncRecordDescriptor(id: id, type: type, hash: SHA256Hex.digest(of: payload), bytes: payload.count,
                                    refs: refs, assets: assets)
    }
}

/// Export of Libreta folders and notebooks as WIRE manifests (docs/2026/12-15-sincronizacion-local/WIRE.md «Libreta
/// documents»). Kotlin twin: `LibretaSyncExporter` in dev.libreta:sync.
public final class LibretaSyncExporter {
    public static let app = "libreta"

    /// The library's logical ID, the same on every device (RFC «Library scope unions both libraries»): a peer's library
    /// root names this library too. As a `parentId` or `folderId` it means «at the library root», sent only when the
    /// library is visible; null stays «parent redacted» (WIRE.md «Libreta documents»).
    public static let libraryID = LibretaSyncIDAllocator.derived("libreta.library")

    public let store: LibretaStore
    public let ids: LibretaSyncIDMap
    public let allocator: LibretaSyncIDAllocator

    public init(store: LibretaStore, ids: LibretaSyncIDMap, allocator: LibretaSyncIDAllocator = .random) {
        self.store = store
        self.ids = ids
        self.allocator = allocator
        sql = LibretaSyncSQL(store: store)
    }

    let sql: LibretaSyncSQL

    static let pendingSchema = """
        CREATE TABLE IF NOT EXISTS libreta_sync_pending_parents (
            kind TEXT NOT NULL, native_id TEXT NOT NULL, parent TEXT NOT NULL, PRIMARY KEY (kind, native_id))
        """

    private func hasWaitingTable() throws -> Bool {
        try !sql.query("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'libreta_sync_pending_parents'", []).isEmpty
    }

    /// The folder a received document waits for, if any: its export names that folder, not the placement it waits at.
    func waitingParent(_ kind: SyncDocumentKind, _ local: String) throws -> WireUUID? {
        guard try hasWaitingTable() else { return nil }
        return try sql.query("SELECT parent FROM libreta_sync_pending_parents WHERE kind = ? AND native_id = ?",
                             [.text(kind.rawValue), .text(local)]).first?.text("parent").flatMap(WireUUID.init)
    }

    /// Received documents waiting for a folder that has not arrived (`LibretaSyncApplier`), by that folder's logical
    /// ID. A grant on the folder covers them already, so the folder's revision is accepted where they wait.
    func waiting() throws -> [WireUUID: [(SyncDocumentKind, String)]] {
        guard try hasWaitingTable() else { return [:] }
        var out: [WireUUID: [(SyncDocumentKind, String)]] = [:]
        for r in try sql.query("SELECT kind, native_id, parent FROM libreta_sync_pending_parents", []) {
            guard let kind = SyncDocumentKind(rawValue: r.text("kind") ?? ""), let id = r.text("native_id"),
                  let parent = r.text("parent").flatMap(WireUUID.init) else { continue }
            out[parent, default: []].append((kind, id))
        }
        return out
    }

    /// The logical ID of a native row, allocated and mapped on first use. A round and the UI («Qué sincronizar») can
    /// both meet a new folder or notebook at once: when another caller mapped it between the lookup and the insert,
    /// its mapping wins (fix round 3: the loser's `mappingConflict` failed «Editar» or the round).
    public func logical(_ kind: String, _ local: String) throws -> WireUUID {
        if let l = try ids.logicalID(kind: kind, local: local) { return l }
        let l = allocator.allocate()
        do {
            try ids.map(kind: kind, local: local, logical: l)
        } catch {
            if let winner = try ids.logicalID(kind: kind, local: local) { return winner }
            throw error
        }
        return l
    }

    /// The native document behind a logical document ID, if it was ever mapped.
    public func native(doc: WireUUID) throws -> (SyncDocumentKind, String)? {
        if let f = try ids.localID(kind: LibretaSyncKind.folder, logical: doc) { return (.folder, f) }
        if let n = try ids.localID(kind: LibretaSyncKind.notebook, logical: doc) { return (.notebook, n) }
        return nil
    }

    public func logical(document kind: SyncDocumentKind, _ local: String) throws -> WireUUID {
        try logical(kind == .folder ? LibretaSyncKind.folder : LibretaSyncKind.notebook, local)
    }

    static func pdfRecordID(notebook: WireUUID, hash: String) -> WireUUID {
        LibretaSyncIDAllocator.derived("libreta.pdf:" + notebook.string + ":" + hash)
    }

    static func payload(_ json: JSONValue) -> Data { CanonicalJSON.data(json) }

    private func assetRef(_ id: String) throws -> SyncAssetRef {
        let a = try store.requireAsset(id)
        guard let hash = SHA256Hex(a.id) else { throw SyncAdapterError(.invalidObject, "asset") }
        return SyncAssetRef(hash: hash, bytes: a.byteSize, mime: a.mime)
    }

    // MARK: Records

    func folderRecords(_ f: Folder, doc: WireUUID, visibility: SyncVisibility?) throws -> [LibretaSyncRecord] {
        var parent: JSONValue = .null
        // A waiting parent came from the peer's own revision: naming it leaks nothing and keeps the export stable when
        // the folder later becomes visible (adopting it is not a new edit).
        let waiting = try waitingParent(.folder, f.id)
        let p = try waiting ?? f.parentId.map { try logical(LibretaSyncKind.folder, $0) } ?? Self.libraryID
        if waiting != nil || (visibility?.contains(p) ?? true) { parent = .string(p.string) }
        let json: JSONValue = .object(["id": .string(doc.string), "title": .string(f.title), "parentId": parent])
        return [LibretaSyncRecord(id: doc, type: SyncStructure.folder.syncTypeID, payload: Self.payload(json), refs: [], assets: [])]
    }

    func notebookRecords(_ n: Notebook, doc: WireUUID, visibility: SyncVisibility?) throws -> [LibretaSyncRecord] {
        var records: [LibretaSyncRecord] = []
        var folder: JSONValue = .null
        let waiting = try waitingParent(.notebook, n.id)
        let f = try waiting ?? n.folderId.map { try logical(LibretaSyncKind.folder, $0) } ?? Self.libraryID
        if waiting != nil || (visibility?.contains(f) ?? true) { folder = .string(f.string) }
        let nbJSON: JSONValue = .object([
            "id": .string(doc.string), "title": .string(n.title), "cover": n.cover.json, "defaultPaper": n.defaultPaper.json,
            "createdAt": .int64(n.createdAt), "updatedAt": .int64(n.updatedAt), "sortKey": .string(n.sortKey), "folderId": folder,
        ])
        records.append(LibretaSyncRecord(id: doc, type: SyncStructure.notebook.syncTypeID(paper: n.defaultPaper.template), payload: Self.payload(nbJSON), refs: [],
                                         assets: try n.cover.imageAssetId.map { [try assetRef($0)] } ?? []))
        var pdfs: [String: WireUUID] = [:]
        for p in try store.pages(notebookId: n.id) {
            let pl = try logical(LibretaSyncKind.page, p.id)
            var refs = [doc]
            var assets: [SyncAssetRef] = []
            switch p.background {
            case .none: break
            case .pdf(let assetId, _):
                let rid = Self.pdfRecordID(notebook: doc, hash: assetId)
                if pdfs[assetId] == nil {
                    pdfs[assetId] = rid
                    let json: JSONValue = .object(["id": .string(rid.string), "assetHash": .string(assetId)])
                    records.append(LibretaSyncRecord(id: rid, type: SyncStructure.pdf.syncTypeID, payload: Self.payload(json),
                                                     refs: [], assets: [try assetRef(assetId)]))
                }
                refs.append(rid)
            case .image(let assetId):
                assets.append(try assetRef(assetId))
            }
            let pageJSON: JSONValue = .object([
                "id": .string(pl.string), "notebookId": .string(doc.string), "sortKey": .string(p.sortKey), "paper": p.paper.json,
                "background": p.background.json, "bookmarked": .bool(p.bookmarked), "createdAt": .int64(p.createdAt),
                "updatedAt": .int64(p.updatedAt),
            ])
            records.append(LibretaSyncRecord(id: pl, type: SyncStructure.page.syncTypeID(paper: p.paper.template), payload: Self.payload(pageJSON),
                                             refs: refs, assets: assets))
            for e in try store.elements(pageId: p.id) {
                let el = try logical(LibretaSyncKind.element, e.id)
                var copy = e
                copy.content = e.content.keepingGrain(of: e.id)
                guard var o = copy.json.objectValue else { continue }
                o["id"] = .string(el.string)
                o["pageId"] = .string(pl.string)
                records.append(LibretaSyncRecord(id: el, type: e.kind.syncTypeID, payload: Self.payload(.object(o)), refs: [pl],
                                                 assets: try e.content.assetId.map { [try assetRef($0)] } ?? []))
            }
        }
        return records
    }

    // MARK: Export

    /// Exports `doc` at the store's current state (one read transaction). `visibility` nil = everything visible.
    public func export(doc: WireUUID, rev: WireUUID, parents: [WireUUID], author: WireUUID,
                       visibility: SyncVisibility?) throws -> SyncExportedRevision {
        guard let (kind, local) = try native(doc: doc) else { throw SyncAdapterError(.invalidObject, "doc") }
        var records: [LibretaSyncRecord]?
        try store.read {
            switch kind {
            case .folder:
                if let f = try store.folder(local), f.deletedAt == nil {
                    records = try folderRecords(f, doc: doc, visibility: visibility)
                }
            case .notebook:
                if let n = try store.notebook(local), n.deletedAt == nil {
                    records = try notebookRecords(n, doc: doc, visibility: visibility)
                }
            }
        }
        let manifest: SyncManifest
        var payloads: [SHA256Hex: Data] = [:]
        if let records {
            let sorted = records.sorted { $0.id < $1.id }
            for r in sorted { payloads[SHA256Hex.digest(of: r.payload)] = r.payload }
            manifest = SyncManifest(app: Self.app, doc: doc, rev: rev, author: author, parents: parents, kind: .update, root: doc,
                                    records: sorted.map(\.descriptor), affected: [], group: nil)
        } else {
            manifest = SyncManifest(app: Self.app, doc: doc, rev: rev, author: author, parents: parents, kind: .delete, root: nil,
                                    records: [], affected: [doc], group: nil)
        }
        return SyncExportedRevision(manifest: manifest, manifestBytes: try SyncManifestCodec.encode(manifest), records: payloads)
    }

    // MARK: Enumeration

    /// The library root plus every live folder and notebook, for ROOTS and the selection UI.
    public func roots() throws -> [SyncRoot] {
        let (folders, notebooks) = try store.syncLiveDocuments()
        let library = Self.libraryID
        var out = [SyncRoot(id: library, kind: .library, title: "Biblioteca", parent: nil, bytes: 0)]
        var total = 0
        for f in folders {
            out.append(SyncRoot(id: try logical(LibretaSyncKind.folder, f.id), kind: .folder, title: f.title,
                                parent: try f.parentId.map { try logical(LibretaSyncKind.folder, $0) } ?? library, bytes: 0))
        }
        for n in notebooks {
            let bytes = try store.syncNotebookBytes(n.id)
            total += bytes
            out.append(SyncRoot(id: try logical(LibretaSyncKind.notebook, n.id), kind: .document, title: n.title,
                                parent: try n.folderId.map { try logical(LibretaSyncKind.folder, $0) } ?? library, bytes: bytes))
        }
        out[0].bytes = total
        return out
    }

    /// Documents under the roots (recursive roots include current descendants), deduplicated and sorted. Trashed
    /// documents that were already synced stay covered, so their deletes reach the peer and the peer's revisions for
    /// them are compared instead of refused.
    public func documents(in roots: [SyncMessage.SubscribeRoot]) throws -> [WireUUID] {
        let (folders, notebooks) = try store.syncAllDocuments()
        let library = Self.libraryID
        var children: [String?: [Folder]] = [:]
        for f in folders { children[f.parentId, default: []].append(f) }
        var notebooksIn: [String?: [Notebook]] = [:]
        for n in notebooks { notebooksIn[n.folderId, default: []].append(n) }
        let waiting = try waiting()
        let folderByID = Dictionary(folders.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let notebookByID = Dictionary(notebooks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out = Set<WireUUID>()
        func add(_ kind: String, _ local: String, live: Bool) throws {
            if live {
                out.insert(try logical(kind, local))
            } else if let l = try ids.logicalID(kind: kind, local: local) {
                out.insert(l)
            }
        }
        var expanded = Set<String?>()
        func expand(folder: String?) throws {
            guard expanded.insert(folder).inserted else { return }
            for n in notebooksIn[folder] ?? [] { try add(LibretaSyncKind.notebook, n.id, live: n.deletedAt == nil) }
            for f in children[folder] ?? [] {
                try add(LibretaSyncKind.folder, f.id, live: f.deletedAt == nil)
                try expand(folder: f.id)
            }
            if let folder, let l = try ids.logicalID(kind: LibretaSyncKind.folder, local: folder) { try expandWaiting(l) }
        }
        func expandWaiting(_ parent: WireUUID) throws {
            for (kind, id) in waiting[parent] ?? [] {
                switch kind {
                case .notebook:
                    if let n = notebookByID[id] { try add(LibretaSyncKind.notebook, id, live: n.deletedAt == nil) }
                case .folder:
                    if let f = folderByID[id] {
                        try add(LibretaSyncKind.folder, id, live: f.deletedAt == nil)
                        try expand(folder: id)
                    }
                }
            }
        }
        for r in roots {
            if r.id == library {
                try expand(folder: nil)
            } else if let (kind, local) = try native(doc: r.id) {
                switch kind {
                case .folder:
                    guard folders.contains(where: { $0.id == local }) else { continue }
                    out.insert(r.id)
                    if r.recursive { try expand(folder: local) }
                case .notebook:
                    guard notebooks.contains(where: { $0.id == local }) else { continue }
                    out.insert(r.id)
                }
            } else if r.recursive {
                // A folder that has not arrived yet: what already waits for it.
                try expandWaiting(r.id)
            }
        }
        return out.sorted()
    }

    /// Logical documents changed after `generation` (deletions included).
    public func changes(since generation: Int64) throws -> SyncChangeFeed {
        let (current, docs) = try store.syncChanges(since: generation)
        let logical = try docs.map { try self.logical(document: $0.kind, $0.nativeId) }
        return SyncChangeFeed(generation: current, documents: Array(Set(logical)).sorted())
    }
}
