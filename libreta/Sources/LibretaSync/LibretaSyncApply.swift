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
    /// The documents a received placement may name for the revision's sender (`LibretaSyncAdapter.pairScope`): a
    /// received `parentId`/`folderId` outside it is ignored like a redacted one, so a peer can never move a shared
    /// document into a folder it was not given (where it would silently leave the selection). Nil (the applier alone,
    /// in tests): every live folder is accepted.
    public var scope: ((SHA256Hex) throws -> Set<WireUUID>)?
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
    /// A logical document keeps its kind: a root whose type differs from how this library already maps the document (a
    /// folder here received as a notebook, or the reverse) is refused, so one ID never maps in both namespaces.
    func decode(_ revision: SyncStagedRevision) throws -> Decoded {
        let d = try decodeRecords(revision)
        if let (kind, _) = try exporter.native(doc: revision.manifest.doc), kind != d.kind { throw fail("manifest.root") }
        return d
    }

    private func decodeRecords(_ revision: SyncStagedRevision) throws -> Decoded {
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
        /// The record's type must be the one its paper template travels with; a template this build does not know asks
        /// for an update.
        func checkPaper(_ s: SyncStructure, _ desc: SyncRecordDescriptor, _ paper: JSONValue?, _ path: String) throws {
            guard let raw = paper?["template"]?.stringValue else { throw fail(path) }
            guard let t = PaperTemplate(rawValue: raw) else { throw SyncAdapterError(.unsupportedType, path) }
            guard s.syncTypeID(paper: t) == desc.type else { throw fail(path) }
        }
        switch SyncStructure.fromSyncTypeID(rootDesc.type) {
        case .folder:
            guard m.records.count == 1, let o = rootJSON.objectValue, Set(o.keys) == ["id", "title", "parentId"],
                  let title = rootJSON["title"]?.stringValue else { throw fail("records") }
            return Decoded(kind: .folder, folder: (title, try logicalField(rootJSON, "parentId", "records.parentId")))
        case .notebook:
            var d = Decoded(kind: .notebook, notebookJSON: rootJSON)
            try checkPaper(.notebook, rootDesc, rootJSON["defaultPaper"], "records.defaultPaper")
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
                switch SyncStructure.fromSyncTypeID(desc.type) {
                case .notebook:
                    guard desc.id == rootID else { throw fail("records[\(i)].type") }
                case .pdf:
                    continue
                case .page:
                    try checkPaper(.page, desc, j["paper"], "records[\(i)].paper")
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
                case .folder, nil:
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
        case .page, .pdf, nil:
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

    private var sql: LibretaSyncSQL { exporter.sql }

    /// The native parent for a received `parentId`/`folderId` (WIRE.md «Libreta documents»): null is a parent redacted
    /// outside the sender's grants, so the local placement stays; the library ID is the root; a live folder this
    /// library holds is used as is. A folder that has not arrived yet is never created as a placeholder (it would be
    /// captured as a local document and fork the peer's history): the child keeps its placement and waits in
    /// `libreta_sync_pending_parents` until that folder's own revision arrives.
    ///
    /// The applied document is live, so it never stays in a folder that is missing or in the local trash (the trash
    /// purge would hard-delete it with that folder): like `restoreNotebook`/`restoreFolder`, it goes to the root and
    /// waits for that folder in `libreta_sync_pending_parents`, so a later revival of the folder by a peer adopts it.
    private func parent(_ received: WireUUID?, current: String?, kind: SyncDocumentKind, child: String,
                        allowed: Set<WireUUID>?) throws -> String? {
        try clearWaiting(kind, child)
        if received == LibretaSyncExporter.libraryID { return nil }
        // A folder this pair does not share is ignored like a redacted parent: the current placement stays.
        var wire = received
        if let w = wire, let allowed, !allowed.contains(w), try ids.localID(kind: LibretaSyncKind.folder, logical: w) != nil { wire = nil }
        if let wire, let l = try ids.localID(kind: LibretaSyncKind.folder, logical: wire), let f = try store.folder(l), f.deletedAt == nil {
            // F-095: concurrent folder moves that would form a cycle (A moved X under Y while B moved Y under X). The
            // received move loses here and the current placement stays, re-exported as a new local revision
            // (`markDirty`); the peer does the same with this device's move, so both converge on the placements they
            // had before the two moves, instead of refusing the revision in every round.
            if kind == .folder, try l == child || isInside(l, folder: child) {
                try markDirty(kind, child)
                return current
            }
            return l
        }
        // Redacted (null) or not live here: the current placement stays when that folder is live; otherwise the root.
        let live = try current.flatMap { try store.folder($0) }.map { $0.deletedAt == nil } ?? false
        let waiting = try wire ?? (live ? nil : current.flatMap { try ids.logicalID(kind: LibretaSyncKind.folder, local: $0) })
        if let waiting {
            try sql.execute("INSERT INTO libreta_sync_pending_parents (kind, native_id, parent) VALUES (?, ?, ?)",
                            [.text(kind.rawValue), .text(child), .text(waiting.string)])
        }
        return live ? current : nil
    }

    private func clearWaiting(_ kind: SyncDocumentKind, _ child: String) throws {
        // On every call, not cached: DDL is transactional, so a table created by an apply that rolled back is gone.
        try sql.execute(LibretaSyncExporter.pendingSchema, [])
        try sql.execute("DELETE FROM libreta_sync_pending_parents WHERE kind = ? AND native_id = ?", [.text(kind.rawValue), .text(child)])
    }

    /// True when the live folder `id` is `folder` or lies below it.
    private func isInside(_ id: String, folder: String) throws -> Bool {
        var current: String? = id, steps = 0
        while let c = current, steps < 4096 {
            if c == folder { return true }
            current = try store.folder(c)?.parentId
            steps += 1
        }
        return false
    }

    /// Marks a document changed outside the untracked apply, so the next capture exports its local state as a new
    /// revision (the same mark `LibretaSyncAdapter.markScopeChange` writes).
    private func markDirty(_ kind: SyncDocumentKind, _ local: String) throws {
        try sql.execute("""
            INSERT INTO sync_dirty (doc_kind, native_id, generation) VALUES (?, ?, (SELECT value FROM sync_generation) + 1)
            ON CONFLICT (doc_kind, native_id) DO UPDATE SET generation = excluded.generation
            """, [.text(kind.rawValue), .text(local)])
    }

    /// A received scope exit (RFC «Send a scope exit … Preserve detached local content»): the document stays here and
    /// is never trashed. When it still sits inside the sender's selection (its parent is shared with that peer), it is
    /// detached to the library root, so it leaves the selection here too and later edits on either side stay local; a
    /// document whose parent already left (the children of an exited folder) keeps its place.
    private func detach(_ doc: WireUUID, allowed: Set<WireUUID>?, change: inout LibretaSyncChange) throws {
        guard let (kind, local) = try exporter.native(doc: doc) else { return }
        try clearWaiting(kind, local)
        func shared(_ parent: String) throws -> Bool {
            guard let allowed else { return true }
            return try ids.logicalID(kind: LibretaSyncKind.folder, local: parent).map(allowed.contains) ?? false
        }
        switch kind {
        case .notebook:
            guard let n = try store.notebook(local), n.deletedAt == nil, let f = n.folderId, try shared(f) else { return }
            try place(notebook: local, in: nil)
            change.notebooks.append(local)
        case .folder:
            guard let f = try store.folder(local), f.deletedAt == nil, let p = f.parentId, try shared(p) else { return }
            _ = try store.moveFolder(local, to: nil)
            change.folders.append(local)
        }
    }

    /// Moves the children that were waiting for the folder `logical` (now live as `folder`) under it.
    /// Runs after `parent(…)` in the same apply, so the table exists.
    private func adoptWaiting(_ logical: WireUUID, folder: String, change: inout LibretaSyncChange) throws {
        let rows = try sql.query("SELECT kind, native_id FROM libreta_sync_pending_parents WHERE parent = ?", [.text(logical.string)])
        try sql.execute("DELETE FROM libreta_sync_pending_parents WHERE parent = ?", [.text(logical.string)])
        for r in rows {
            guard let id = r.text("native_id") else { continue }
            switch SyncDocumentKind(rawValue: r.text("kind") ?? "") {
            case .notebook:
                if let n = try store.notebook(id), n.deletedAt == nil {
                    try place(notebook: id, in: folder)
                    change.notebooks.append(id)
                }
            case .folder:
                guard let f = try store.folder(id), f.deletedAt == nil else { continue }
                do {
                    try store.moveFolder(id, to: folder)
                    change.folders.append(id)
                } catch let e as LibretaError where e.code == .invalid {
                    // It would make a cycle: the child keeps its placement.
                }
            case nil:
                break
            }
        }
    }

    /// Sets only the notebook's folder: its sort key and `updatedAt` are the received ones, so the notebook's export
    /// still matches the revision it came from and the placement is not captured as a local edit.
    private func place(notebook id: String, in folder: String?) throws {
        try sql.execute("UPDATE notebooks SET folder_id = ? WHERE id = ?", [folder.map(SyncSQLValue.text) ?? .null, .text(id)])
    }

    /// A remote folder delete trashes that folder only (RFC «Deletion and restore»): its live children move to its
    /// parent (or the root) first, so notebooks and subfolders with concurrent local work, or never shared with the
    /// sender, are not trashed with it. Each child the sender deleted arrives as its own `delete` revision, which the
    /// engine checks against this device's head (a concurrent edit becomes a review instead).
    private func trashFolderAlone(_ id: String, change: inout LibretaSyncChange) throws {
        guard let f = try store.folder(id), f.deletedAt == nil else { return }
        var target = f.parentId
        if let p = target, try store.folder(p)?.deletedAt != nil { target = nil }
        let (folders, notebooks) = try store.syncLiveDocuments()
        for n in notebooks where n.folderId == id {
            try place(notebook: n.id, in: target)
            change.notebooks.append(n.id)
        }
        for c in folders where c.parentId == id {
            try store.moveFolder(c.id, to: target)
            change.folders.append(c.id)
        }
        try store.trashFolder(id)
        change.folders.append(id)
    }

    private static func translated(_ j: JSONValue, _ fields: [String: String]) -> JSONValue {
        guard var o = j.objectValue else { return j }
        for (k, v) in fields { o[k] = .string(v) }
        return .object(o)
    }

    /// Writes the revision in one store write that joins the caller's transaction (engine mappings, history and
    /// receipt commit with it). Invalid content throws `SyncAdapterError` and writes nothing.
    public func apply(_ revision: SyncStagedRevision) throws -> SyncApplyOutcome { try apply(revision, unrestricted: false) }

    /// `unrestricted`: a placement this device chose itself (a «Conservar ambas» copy), not checked against `scope`.
    func apply(_ revision: SyncStagedRevision, unrestricted: Bool) throws -> SyncApplyOutcome {
        let m = revision.manifest
        if let (kind, local) = try exporter.native(doc: m.doc), kind == .notebook, probe?.hasUnsavedEdits(notebookId: local) ?? false {
            return .deferred
        }
        var change = LibretaSyncChange(notebooks: [], folders: [])
        let decoded: Decoded? = m.kind == .delete || m.kind == .exit ? nil : try decode(revision)
        let allowed = unrestricted ? nil : try scope?(revision.peer)
        do {
            // Untracked: everything written here is the received revision or implied by it (adopting a waiting
            // notebook, detaching a deleted folder's children), never a local edit. The engine rechecks the generation
            // before each apply, so tracked derived writes became local revisions that held later plans of the same
            // round (STALE_BASE). Marks already present stay, so concurrent local work is still captured.
            try store.syncUntracked {
                switch m.kind {
                case .exit:
                    try detach(m.doc, allowed: allowed, change: &change)
                case .delete:
                    guard let (kind, local) = try exporter.native(doc: m.doc) else { return }
                    switch kind {
                    case .folder:
                        try trashFolderAlone(local, change: &change)
                    case .notebook:
                        if let n = try store.notebook(local), n.deletedAt == nil { try store.trashNotebook(local); change.notebooks.append(local) }
                    }
                case .update, .restore, .move:
                    let d = decoded!
                    switch d.kind {
                    case .folder:
                        let id = try native(LibretaSyncKind.folder, m.doc)
                        let parent = try parent(d.folder!.parent, current: try store.folder(id)?.parentId, kind: .folder, child: id,
                                                allowed: allowed)
                        try store.syncApplyFolder(id: id, title: d.folder!.title, parentId: parent)
                        change.folders.append(id)
                        try adoptWaiting(m.doc, folder: id, change: &change)
                    case .notebook:
                        let nbID = try native(LibretaSyncKind.notebook, m.doc)
                        var nbJSON = Self.translated(d.notebookJSON!, ["id": nbID])
                        let folder = try parent(d.notebookJSON!["folderId"]?.stringValue.flatMap(WireUUID.init),
                                                current: try store.notebook(nbID)?.folderId, kind: .notebook, child: nbID,
                                                allowed: allowed)
                        if var o = nbJSON.objectValue {
                            o["folderId"] = folder.map(JSONValue.string) ?? .null
                            nbJSON = .object(o)
                        }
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
