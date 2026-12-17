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

    public let store: LibretaStore
    public let ids: LibretaSyncIDMap
    public let allocator: LibretaSyncIDAllocator

    public init(store: LibretaStore, ids: LibretaSyncIDMap, allocator: LibretaSyncIDAllocator = .random) {
        self.store = store
        self.ids = ids
        self.allocator = allocator
    }

    /// The logical ID of a native row, allocated and mapped on first use.
    public func logical(_ kind: String, _ local: String) throws -> WireUUID {
        if let l = try ids.logicalID(kind: kind, local: local) { return l }
        let l = allocator.allocate()
        try ids.map(kind: kind, local: local, logical: l)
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
        if let p = f.parentId {
            let l = try logical(LibretaSyncKind.folder, p)
            if visibility?.contains(l) ?? true { parent = .string(l.string) }
        }
        let json: JSONValue = .object(["id": .string(doc.string), "title": .string(f.title), "parentId": parent])
        return [LibretaSyncRecord(id: doc, type: SyncStructure.folder.syncTypeID, payload: Self.payload(json), refs: [], assets: [])]
    }

    func notebookRecords(_ n: Notebook, doc: WireUUID, visibility: SyncVisibility?) throws -> [LibretaSyncRecord] {
        var records: [LibretaSyncRecord] = []
        var folder: JSONValue = .null
        if let f = n.folderId {
            let l = try logical(LibretaSyncKind.folder, f)
            if visibility?.contains(l) ?? true { folder = .string(l.string) }
        }
        let nbJSON: JSONValue = .object([
            "id": .string(doc.string), "title": .string(n.title), "cover": n.cover.json, "defaultPaper": n.defaultPaper.json,
            "createdAt": .int64(n.createdAt), "updatedAt": .int64(n.updatedAt), "sortKey": .string(n.sortKey), "folderId": folder,
        ])
        records.append(LibretaSyncRecord(id: doc, type: SyncStructure.notebook.syncTypeID, payload: Self.payload(nbJSON), refs: [],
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
            records.append(LibretaSyncRecord(id: pl, type: SyncStructure.page.syncTypeID, payload: Self.payload(pageJSON),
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
        let library = try logical(LibretaSyncKind.library, "library")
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

    /// Live documents under the roots (recursive roots include current descendants), deduplicated and sorted.
    public func documents(in roots: [SyncMessage.SubscribeRoot]) throws -> [WireUUID] {
        let (folders, notebooks) = try store.syncLiveDocuments()
        let library = try logical(LibretaSyncKind.library, "library")
        var children: [String?: [String]] = [:]
        for f in folders { children[f.parentId, default: []].append(f.id) }
        var notebooksIn: [String?: [String]] = [:]
        for n in notebooks { notebooksIn[n.folderId, default: []].append(n.id) }
        var out = Set<WireUUID>()
        func expand(folder: String?) throws {
            for n in notebooksIn[folder] ?? [] { out.insert(try logical(LibretaSyncKind.notebook, n)) }
            for f in children[folder] ?? [] {
                out.insert(try logical(LibretaSyncKind.folder, f))
                try expand(folder: f)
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
