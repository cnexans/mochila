import Foundation
@_spi(Sync) import LibretaCore
import MochilaSyncCore

/// Tells the adapter that an editor holds unsaved state for a notebook (an open text session or an active gesture):
/// apply then defers instead of writing under it (RFC: defer if unsaved edits exist).
public protocol LibretaDirtyEditorProbe: AnyObject {
    func hasUnsavedEdits(notebookId: String) -> Bool
}

/// What one applied revision changed, posted as `LibretaSyncApplier.didApply` (userInfo key "change") after the
/// write returns: `PRAGMA data_version` does not move for writes on the same connection, so the app's editor and
/// library models listen to this instead.
public struct LibretaSyncChange: Equatable, Sendable {
    public var notebooks: [String]
    public var folders: [String]
}

/// Validated apply of received Libreta revisions (M12). Kotlin twin: `LibretaSyncApplier` in dev.libreta:sync.
public final class LibretaSyncApplier {
    public static let didApply = Notification.Name("LibretaSyncDidApply")

    public let exporter: LibretaSyncExporter
    public weak var probe: LibretaDirtyEditorProbe?
    public var store: LibretaStore { exporter.store }
    private var ids: LibretaSyncIDMap { exporter.ids }

    public init(exporter: LibretaSyncExporter, probe: LibretaDirtyEditorProbe? = nil) {
        self.exporter = exporter
        self.probe = probe
    }

    // MARK: Decoding

    struct Decoded {
        var kind: SyncDocumentKind
        /// Folder: (title, parent logical).
        var folder: (title: String, parent: WireUUID?)?
        var notebookJSON: JSONValue?
        var pages: [(WireUUID, JSONValue)] = []
        var elements: [(WireUUID, WireUUID, JSONValue)] = []
        var assets: [SyncAssetRef] = []
    }

    private func fail(_ path: String) -> SyncAdapterError { SyncAdapterError(.invalidObject, path) }

    /// Decodes every staged record and checks references, ownership and asset coverage. Throws `SyncAdapterError`.
    func decode(_ revision: SyncStagedRevision) throws -> Decoded {
        let m = revision.manifest
        guard m.app == LibretaSyncExporter.app, let rootID = m.root else { throw fail("manifest.root") }
        var byID: [WireUUID: (SyncRecordDescriptor, JSONValue)] = [:]
        for (i, d) in m.records.enumerated() {
            guard revision.staging.contains(d.hash) else { throw fail("records[\(i)].hash") }
            let bytes = try revision.staging.data(d.hash)
            guard bytes.count == d.bytes, SHA256Hex.digest(of: bytes) == d.hash else { throw fail("records[\(i)].hash") }
            guard let json = try? JSONValue.parse(bytes), json["id"]?.stringValue == d.id.string else { throw fail("records[\(i)]") }
            byID[d.id] = (d, json)
        }
        guard let (rootDesc, rootJSON) = byID[rootID] else { throw fail("manifest.root") }
        func logicalField(_ j: JSONValue, _ key: String, _ path: String) throws -> WireUUID? {
            guard let v = j[key] else { throw fail(path) }
            if v.isNull { return nil }
            guard let s = v.stringValue, let u = WireUUID(s) else { throw fail(path) }
            return u
        }
        switch rootDesc.type {
        case SyncStructure.folder.syncTypeID:
            guard m.records.count == 1, let o = rootJSON.objectValue, Set(o.keys) == ["id", "title", "parentId"],
                  let title = rootJSON["title"]?.stringValue else { throw fail("records") }
            return Decoded(kind: .folder, folder: (title, try logicalField(rootJSON, "parentId", "records.parentId")))
        case SyncStructure.notebook.syncTypeID:
            var d = Decoded(kind: .notebook, notebookJSON: rootJSON)
            _ = try logicalField(rootJSON, "folderId", "records.folderId")
            if let a = rootJSON["cover"]?["imageAssetId"]?.stringValue,
               !rootDesc.assets.contains(where: { $0.hash.string == a }) { throw fail("records.cover") }
            var pdfs: [WireUUID: String] = [:]
            for (i, desc) in m.records.enumerated() where desc.type == SyncStructure.pdf.syncTypeID {
                let j = byID[desc.id]!.1
                guard let o = j.objectValue, Set(o.keys) == ["id", "assetHash"], let h = j["assetHash"]?.stringValue,
                      desc.assets.contains(where: { $0.hash.string == h && $0.mime == "application/pdf" }) else { throw fail("records[\(i)]") }
                pdfs[desc.id] = h
            }
            var pageIDs = Set<WireUUID>()
            for (i, desc) in m.records.enumerated() {
                let j = byID[desc.id]!.1
                switch desc.type {
                case SyncStructure.notebook.syncTypeID:
                    guard desc.id == rootID else { throw fail("records[\(i)].type") }
                case SyncStructure.pdf.syncTypeID:
                    continue
                case SyncStructure.page.syncTypeID:
                    guard try logicalField(j, "notebookId", "records[\(i)].notebookId") == rootID, desc.refs.contains(rootID) else {
                        throw fail("records[\(i)].notebookId")
                    }
                    let bg = j["background"]
                    if bg?["kind"]?.stringValue == "pdf" {
                        guard let h = bg?["assetId"]?.stringValue,
                              desc.refs.contains(where: { pdfs[$0] == h }) else { throw fail("records[\(i)].background") }
                    } else if bg?["kind"]?.stringValue == "image" {
                        guard let h = bg?["assetId"]?.stringValue, desc.assets.contains(where: { $0.hash.string == h }) else {
                            throw fail("records[\(i)].background")
                        }
                    }
                    pageIDs.insert(desc.id)
                    d.pages.append((desc.id, j))
                default:
                    guard ElementKind.fromSyncTypeID(desc.type) != nil, j["kind"].flatMap(\.stringValue).flatMap(ElementKind.init(rawValue:))?
                        .syncTypeID == desc.type else { throw SyncAdapterError(.unsupportedType, "records[\(i)].type") }
                    guard let page = try logicalField(j, "pageId", "records[\(i)].pageId"), desc.refs.contains(page) else {
                        throw fail("records[\(i)].pageId")
                    }
                    if let a = j["data"]?["assetId"]?.stringValue, !desc.assets.contains(where: { $0.hash.string == a }) {
                        throw fail("records[\(i)].assets")
                    }
                    d.elements.append((desc.id, page, j))
                }
            }
            for (_, page, _) in d.elements where !pageIDs.contains(page) { throw fail("records.pageId") }
            var seen = Set<SHA256Hex>()
            d.assets = m.records.flatMap(\.assets).filter { seen.insert($0.hash).inserted }
            for (i, a) in d.assets.enumerated() {
                guard store.syncHasAsset(a.hash.string) || revision.staging.contains(a.hash) else { throw fail("assets[\(i)]") }
            }
            return d
        default:
            throw fail("manifest.root")
        }
    }

    public func validate(_ revision: SyncStagedRevision) throws {
        switch revision.manifest.kind {
        case .delete, .exit: return
        case .update, .restore, .move: _ = try decode(revision)
        }
    }

    // MARK: Apply

    private func native(_ kind: String, _ logical: WireUUID) throws -> String {
        if let l = try ids.localID(kind: kind, logical: logical) { return l }
        let n = IDGenerator.make()
        try ids.map(kind: kind, local: n, logical: logical)
        return n
    }

    /// A folder the revision names but that has not arrived yet: created as a placeholder at the root, so its own
    /// revision later fills in the title and parent.
    private func folderNative(_ logical: WireUUID) throws -> String {
        if let l = try ids.localID(kind: LibretaSyncKind.folder, logical: logical), try store.folder(l) != nil { return l }
        let n = try native(LibretaSyncKind.folder, logical)
        try store.syncApplyFolder(id: n, title: "", parentId: nil)
        return n
    }

    private static func translated(_ j: JSONValue, _ fields: [String: String]) -> JSONValue {
        guard var o = j.objectValue else { return j }
        for (k, v) in fields { o[k] = .string(v) }
        return .object(o)
    }

    /// Writes the revision in one store write that joins the caller's transaction (engine mappings, history and
    /// receipt commit with it). Invalid content throws `SyncAdapterError` and writes nothing.
    public func apply(_ revision: SyncStagedRevision) throws -> SyncApplyOutcome {
        let m = revision.manifest
        if let (kind, local) = try exporter.native(doc: m.doc), kind == .notebook, probe?.hasUnsavedEdits(notebookId: local) ?? false {
            return .deferred
        }
        var change = LibretaSyncChange(notebooks: [], folders: [])
        let decoded: Decoded? = m.kind == .delete || m.kind == .exit ? nil : try decode(revision)
        do {
            try store.write {
                switch m.kind {
                case .delete, .exit:
                    guard let (kind, local) = try exporter.native(doc: m.doc) else { return }
                    switch kind {
                    case .folder:
                        if let f = try store.folder(local), f.deletedAt == nil { try store.trashFolder(local); change.folders.append(local) }
                    case .notebook:
                        if let n = try store.notebook(local), n.deletedAt == nil { try store.trashNotebook(local); change.notebooks.append(local) }
                    }
                case .update, .restore, .move:
                    let d = decoded!
                    switch d.kind {
                    case .folder:
                        let id = try native(LibretaSyncKind.folder, m.doc)
                        let parent = try d.folder!.parent.map { try folderNative($0) }
                        try store.syncApplyFolder(id: id, title: d.folder!.title, parentId: parent)
                        change.folders.append(id)
                    case .notebook:
                        let nbID = try native(LibretaSyncKind.notebook, m.doc)
                        var fields = ["id": nbID]
                        var nbJSON = d.notebookJSON!
                        if let f = nbJSON["folderId"]?.stringValue.flatMap(WireUUID.init) {
                            fields["folderId"] = try folderNative(f)
                        } else if let keep = try store.notebook(nbID)?.folderId {
                            // A null folder is a parent redacted outside the peer's visibility (WIRE.md «Libreta
                            // documents»): the local placement stays.
                            fields["folderId"] = keep
                        }
                        nbJSON = Self.translated(nbJSON, fields)
                        var pageNative: [WireUUID: String] = [:]
                        let pages = try d.pages.map { l, j -> JSONValue in
                            let n = try native(LibretaSyncKind.page, l)
                            pageNative[l] = n
                            return Self.translated(j, ["id": n, "notebookId": nbID])
                        }
                        let elements = try d.elements.map { l, page, j -> JSONValue in
                            Self.translated(j, ["id": try native(LibretaSyncKind.element, l), "pageId": pageNative[page]!])
                        }
                        let incoming = try d.assets.filter { !store.syncHasAsset($0.hash.string) }.map {
                            SyncIncomingAsset(id: $0.hash.string, mime: $0.mime, file: try revision.staging.fileURL($0.hash))
                        }
                        try store.syncStoreIncomingAssets(incoming)
                        try store.syncApplyNotebook(try SyncNotebookImage.decode(notebook: nbJSON, pages: pages, elements: elements))
                        change.notebooks.append(nbID)
                    }
                }
            }
        } catch let e as SyncAdapterError {
            throw e
        } catch let e as LibretaError {
            throw SyncAdapterError(.invalidObject, e.code == .invalid ? "content" : "store")
        }
        if !change.notebooks.isEmpty || !change.folders.isEmpty {
            NotificationCenter.default.post(name: Self.didApply, object: store, userInfo: ["change": change])
        }
        return .applied
    }
}
