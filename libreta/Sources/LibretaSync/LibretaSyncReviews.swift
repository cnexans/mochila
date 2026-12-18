import Foundation
@_spi(Sync) import LibretaCore
import MochilaSyncCore

/// Durable review, trash and duplicate links for folders and notebooks (RFC «Durable review», «Deletion and restore»;
/// WIRE.md «Libreta review and trash»). The engine's `SyncReviewLedger` and `SyncTrashLedger` own reviews, revisions,
/// receipts and markers; this is the document side the Libreta `SyncAdapter` delegates to, in the same transaction:
///
/// - `storeInput` keeps the received snapshot (canonical manifest and record payloads in `libreta_sync_reviews` /
///   `libreta_sync_review_objects`, assets stored in the library) and pins the assets of both inputs against
///   `collectGarbage` (reason `review:<id>`), without touching the notebook.
/// - `resolve` keeps this device's version, applies the received one (a deletion trashes it), or keeps both: the received
///   notebook (or folder) becomes a new document `fork` with fresh page and element IDs beside the original.
/// - `restore` and `purge` act on the Papelera; `relink` gives a document the remote logical ID after a confirmed
///   duplicate link.
///
/// Tables are created idempotently on first use (never by a migration). Kotlin twin: `LibretaSyncReviews`.
public final class LibretaSyncReviews {
    public let applier: LibretaSyncApplier
    public var exporter: LibretaSyncExporter { applier.exporter }
    public var store: LibretaStore { applier.store }
    let sql: LibretaSyncSQL

    public init(applier: LibretaSyncApplier) {
        self.applier = applier
        self.sql = LibretaSyncSQL(store: applier.store)
    }

    public static let schema = [
        """
        CREATE TABLE IF NOT EXISTS libreta_sync_reviews (
            review TEXT PRIMARY KEY,
            doc TEXT NOT NULL,
            remote_head TEXT NOT NULL,
            manifest BLOB NOT NULL
        )
        """,
        """
        CREATE TABLE IF NOT EXISTS libreta_sync_review_objects (
            review TEXT NOT NULL,
            hash TEXT NOT NULL,
            data BLOB NOT NULL,
            PRIMARY KEY (review, hash)
        )
        """,
    ]

    public func enable() throws {
        try sql.transaction { for s in Self.schema { try sql.execute(s, []) } }
        try store.syncCreateAdapterTables()
    }

    static func pinReason(_ review: WireUUID) -> String { "review:" + review.string }

    // MARK: Store

    public func storeInput(_ revision: SyncStagedRevision, review: SyncReviewRecord) throws {
        try enable()
        try applier.validate(revision)
        let m = revision.manifest
        let manifestBytes = revision.staging.contains(revision.digest)
            ? try revision.staging.data(revision.digest) : try SyncManifestCodec.encode(m)
        guard SHA256Hex.digest(of: manifestBytes) == revision.digest else { throw SyncAdapterError(.invalidObject, "manifest") }
        try sql.transaction {
            var seen = Set<SHA256Hex>()
            let assets = m.records.flatMap(\.assets).filter { seen.insert($0.hash).inserted }
            let incoming = try assets.filter { !store.syncHasAsset($0.hash.string) }.map {
                SyncIncomingAsset(id: $0.hash.string, mime: $0.mime, file: try revision.staging.fileURL($0.hash))
            }
            do { try store.syncStoreIncomingAssets(incoming) } catch is LibretaError { throw SyncAdapterError(.invalidObject, "assets") }
            try sql.execute("INSERT OR REPLACE INTO libreta_sync_reviews (review, doc, remote_head, manifest) VALUES (?, ?, ?, ?)",
                            [.text(review.id.string), .text(review.doc.string), .text(review.remoteHead.string), .blob(manifestBytes)])
            for r in m.records {
                try sql.execute("INSERT OR REPLACE INTO libreta_sync_review_objects (review, hash, data) VALUES (?, ?, ?)",
                                [.text(review.id.string), .text(r.hash.string), .blob(try revision.staging.data(r.hash))])
            }
            // Pins: the received assets and those of this device's current version.
            var pins = Set(assets.map(\.hash.string))
            if try exporter.native(doc: review.doc) != nil {
                let local = try exporter.export(doc: review.doc, rev: review.localHead, parents: [], author: review.localHead, visibility: nil)
                pins.formUnion(local.manifest.records.flatMap(\.assets).map(\.hash.string))
            }
            try store.syncPinAssets(pins.sorted(), reason: Self.pinReason(review.id))
        }
    }

    /// The stored remote input: manifest, digest and a staging over the stored payloads and library assets.
    public func remoteInput(review: WireUUID) throws -> SyncStagedRevision? {
        try enable()
        guard let row = try sql.query("SELECT manifest FROM libreta_sync_reviews WHERE review = ?", [.text(review.string)]).first,
              case .blob(let bytes)? = row.values.first else { return nil }
        var objects: [SHA256Hex: Data] = [:]
        for r in try sql.query("SELECT hash, data FROM libreta_sync_review_objects WHERE review = ?", [.text(review.string)]) {
            if case .text(let h)? = r.values.first, case .blob(let d)? = r.values.last, let hash = SHA256Hex(h) { objects[hash] = d }
        }
        return SyncStagedRevision(manifest: try SyncManifestCodec.decode(bytes, expecting: nil), digest: SHA256Hex.digest(of: bytes),
                                  peer: SHA256Hex(String(repeating: "0", count: 64))!,
                                  staging: LibretaHeldStaging(store: store, objects: objects))
    }

    // MARK: Preview

    public func preview(_ review: SyncReviewRecord) throws -> SyncReviewPreview {
        var title = try title(doc: review.doc)
        var localSummary = "Eliminado en este dispositivo"
        var localEditedAt: Date?, remoteEditedAt: Date?
        if let native = try exporter.native(doc: review.doc), try isLive(native) {
            let local = try exporter.export(doc: review.doc, rev: review.localHead, parents: [], author: review.localHead, visibility: nil)
            localSummary = Self.summary(local.manifest) { local.records[$0] }
            localEditedAt = Self.editedAt(local.manifest) { local.records[$0] }
        }
        let remoteSummary: String
        if let input = try remoteInput(review: review.id) {
            let m = input.manifest
            if m.kind == .exit {
                // A scope exit keeps the document on both devices (RFC «Preserve detached local content»).
                remoteSummary = "Ya no se comparte desde el otro dispositivo"
            } else if m.kind == .delete {
                remoteSummary = "Eliminado en el otro dispositivo"
            } else {
                remoteSummary = Self.summary(m) { try? input.staging.data($0) }
                remoteEditedAt = Self.editedAt(m) { try? input.staging.data($0) }
                if title == nil, let root = m.root, let d = m.records.first(where: { $0.id == root }),
                   let j = try? JSONValue.parse(try input.staging.data(d.hash)) {
                    title = j["title"]?.stringValue
                }
            }
        } else {
            remoteSummary = "Esperando la otra versión"
        }
        return SyncReviewPreview(title: title ?? "Cuaderno", localSummary: localSummary, remoteSummary: remoteSummary,
                                 localEditedAt: localEditedAt, remoteEditedAt: remoteEditedAt)
    }

    /// The latest `updatedAt` (ms) of the version's folder, notebook and page records: the edit time each preview card
    /// shows («Hoy, 14:32»), so the two versions can be told apart. Kotlin twin: `LibretaSyncReviews.editedAt`.
    static func editedAt(_ m: SyncManifest, data: (SHA256Hex) -> Data?) -> Date? {
        let types: Set<String> = [SyncStructure.notebook.syncTypeID, SyncStructure.page.syncTypeID]
        let latest = m.records.filter { types.contains($0.type) }.compactMap { d -> Int64? in
            data(d.hash).flatMap { try? JSONValue.parse($0) }?["updatedAt"]?.int64Value
        }.max()
        return latest.map { Date(timeIntervalSince1970: Double($0) / 1000) }
    }

    /// «3 páginas, 7 elementos · «Teorema 1: ida y vuelta»»: counts plus an excerpt of the latest edited text, so two
    /// versions with the same page count can be told apart (review fix 3; like Lienzo's «2 tarjetas, 0 conexiones ·
    /// «…»»). Kotlin twin: `LibretaSyncReviews.summary`.
    static func summary(_ m: SyncManifest, data: (SHA256Hex) -> Data?) -> String {
        if m.records.contains(where: { $0.type == SyncStructure.folder.syncTypeID }) { return "Carpeta" }
        let pages = m.records.filter { $0.type == SyncStructure.page.syncTypeID }.count
        let elements = m.records.filter { ElementKind.fromSyncTypeID($0.type) != nil }
        var out = "\(pages) \(pages == 1 ? "página" : "páginas"), \(elements.count) \(elements.count == 1 ? "elemento" : "elementos")"
        let texts = elements.filter { $0.type == ElementKind.text.syncTypeID }.compactMap { d -> (Int64, String, String)? in
            guard let j = data(d.hash).flatMap({ try? JSONValue.parse($0) }), let md = j["data"]?["markdown"]?.stringValue else { return nil }
            return (j["updatedAt"]?.int64Value ?? 0, d.id.string, md)
        }
        if let latest = texts.max(by: { ($0.0, $0.1) < ($1.0, $1.1) }), let e = excerpt(latest.2) { out += " · «\(e)»" }
        return out
    }

    /// One line of at most 40 characters, without Markdown marks; nil when nothing is left.
    static func excerpt(_ markdown: String) -> String? {
        let marks: Set<Character> = ["*", "_", "#", "`", ">", "~", "[", "]"]
        let words = String(markdown.filter { !marks.contains($0) }).split(whereSeparator: { $0.isWhitespace || $0.isNewline })
        let line = words.joined(separator: " ")
        guard !line.isEmpty else { return nil }
        return line.count > 40 ? String(line.prefix(39)) + "…" : line
    }

    func title(doc: WireUUID) throws -> String? {
        guard let (kind, local) = try exporter.native(doc: doc) else { return nil }
        switch kind {
        case .folder: return try store.folder(local)?.title
        case .notebook: return try store.notebook(local)?.title
        }
    }

    func isLive(_ native: (SyncDocumentKind, String)) throws -> Bool {
        switch native.0 {
        case .folder: return try store.folder(native.1)?.deletedAt == nil && store.folder(native.1) != nil
        case .notebook: return try store.notebook(native.1)?.deletedAt == nil && store.notebook(native.1) != nil
        }
    }

    // MARK: Resolve

    public func resolve(_ review: SyncReviewRecord, choice: SyncReviewChoice, fork: WireUUID?) throws {
        guard let input = try remoteInput(review: review.id) else { throw SyncAdapterError(.invalidObject, "review") }
        switch choice {
        case .keepLocal:
            break
        case .keepRemote:
            guard try applier.apply(input) == .applied else { throw SyncAdapterError(.staleBase, "review.editing") }
        case .keepBoth:
            guard let fork else { throw SyncAdapterError(.invalidObject, "review.fork") }
            guard input.manifest.kind != .delete, input.manifest.kind != .exit else {
                throw SyncAdapterError(.invalidObject, "review.choice")
            }
            if try exporter.native(doc: fork) == nil {
                // Placed beside the original (WIRE «Review storage» 2): trusted, not checked against the sender's scope.
                guard try applier.apply(try forked(input, fork: fork), unrestricted: true) == .applied else {
                    throw SyncAdapterError(.staleBase, "review.editing")
                }
            }
        }
        try store.syncUnpinAssets(reason: Self.pinReason(review.id))
    }

    /// The received document rewritten as a new document `fork`: page and element IDs derived from the fork ID (a retry
    /// names them alike), PDF record IDs recomputed for the new notebook, every reference remapped.
    func forked(_ input: SyncStagedRevision, fork: WireUUID) throws -> SyncStagedRevision {
        let m = input.manifest
        func derived(_ kind: String, _ id: WireUUID) -> WireUUID { SyncDerivedID.uuid("fork-\(kind):\(fork.string):\(id.string)") }
        var json: [WireUUID: [String: JSONValue]] = [:]
        var newID: [WireUUID: WireUUID] = [:]
        for d in m.records {
            guard let o = try JSONValue.parse(try input.staging.data(d.hash)).objectValue else { throw SyncAdapterError(.invalidObject, "records") }
            json[d.id] = o
            switch d.type {
            case SyncStructure.folder.syncTypeID, SyncStructure.notebook.syncTypeID: newID[d.id] = fork
            case SyncStructure.pdf.syncTypeID:
                guard let h = o["assetHash"]?.stringValue else { throw SyncAdapterError(.invalidObject, "records") }
                newID[d.id] = LibretaSyncExporter.pdfRecordID(notebook: fork, hash: h)
            case SyncStructure.page.syncTypeID: newID[d.id] = derived("page", d.id)
            default: newID[d.id] = derived("element", d.id)
            }
        }
        // WIRE «Review storage» 2: the copy goes in the same folder as the original here, not where the received
        // record placed it (often redacted to null).
        let placement = try originalParent(m.doc)
        var records: [LibretaSyncRecord] = []
        for d in m.records {
            var o = json[d.id]!
            o["id"] = .string(newID[d.id]!.string)
            if let placement, d.id == m.root {
                if d.type == SyncStructure.notebook.syncTypeID { o["folderId"] = .string(placement.string) }
                if d.type == SyncStructure.folder.syncTypeID { o["parentId"] = .string(placement.string) }
            }
            if d.type == SyncStructure.page.syncTypeID { o["notebookId"] = .string(fork.string) }
            if let p = o["pageId"]?.stringValue.flatMap(WireUUID.init), let n = newID[p] { o["pageId"] = .string(n.string) }
            records.append(LibretaSyncRecord(id: newID[d.id]!, type: d.type, payload: LibretaSyncExporter.payload(.object(o)),
                                             refs: d.refs.map { newID[$0] ?? $0 }, assets: d.assets))
        }
        let staging = LibretaHeldStaging(store: store, objects: [:])
        for r in records { staging.objects[SHA256Hex.digest(of: r.payload)] = r.payload }
        let manifest = SyncManifest(app: LibretaSyncExporter.app, doc: fork, rev: derived("rev", m.rev), author: m.author, parents: [],
                                    kind: .update, root: fork, records: records.sorted { $0.id < $1.id }.map(\.descriptor),
                                    affected: [], group: nil)
        let bytes = try SyncManifestCodec.encode(manifest)
        return SyncStagedRevision(manifest: manifest, digest: SHA256Hex.digest(of: bytes), peer: input.peer, staging: staging)
    }

    /// The logical parent of the original document here (the library ID at the root), nil when it is not held.
    func originalParent(_ doc: WireUUID) throws -> WireUUID? {
        let parent: String?
        switch try exporter.native(doc: doc) {
        case (.notebook, let local)?:
            guard let n = try store.notebook(local) else { return nil }
            parent = n.folderId
        case (.folder, let local)?:
            guard let f = try store.folder(local) else { return nil }
            parent = f.parentId
        case nil:
            return nil
        }
        return try parent.map { try exporter.logical(LibretaSyncKind.folder, $0) } ?? LibretaSyncExporter.libraryID
    }

    // MARK: Trash (M27)

    /// Restores a trashed folder or notebook (with what was trashed with it). A live document needs nothing.
    public func restore(doc: WireUUID) throws {
        guard let (kind, local) = try exporter.native(doc: doc) else { throw SyncAdapterError(.invalidObject, "restore.doc") }
        switch kind {
        case .folder:
            guard let f = try store.folder(local) else { throw SyncAdapterError(.invalidObject, "restore.doc") }
            if f.deletedAt != nil { try store.restoreFolder(local) }
        case .notebook:
            guard let n = try store.notebook(local) else { throw SyncAdapterError(.invalidObject, "restore.doc") }
            if n.deletedAt != nil { try store.restoreNotebook(local) }
        }
    }

    /// Deletes a trashed document for good after the retention. Gone or restored documents need nothing.
    public func purge(doc: WireUUID) throws {
        guard let (kind, local) = try exporter.native(doc: doc) else { return }
        switch kind {
        case .folder:
            if let f = try store.folder(local), f.deletedAt != nil { try store.deleteFolderForever(local) }
        case .notebook:
            if let n = try store.notebook(local), n.deletedAt != nil { try store.deleteNotebookForever(local) }
        }
    }

    // MARK: Duplicate link

    public func relink(doc: WireUUID, to remote: WireUUID) throws {
        guard let (kind, local) = try exporter.native(doc: doc) else { throw SyncAdapterError(.invalidObject, "relink.doc") }
        guard try exporter.native(doc: remote) == nil else { throw SyncAdapterError(.invalidObject, "relink.remote") }
        let namespace = kind == .folder ? LibretaSyncKind.folder : LibretaSyncKind.notebook
        if let mapped = exporter.ids as? SyncStoreIDMap {
            try mapped.store.sql.execute("UPDATE mochila_sync_mappings SET logical = ? WHERE namespace = ? AND local_id = ?",
                                         [.text(remote.string), .text(namespace), .text(local)])
        } else {
            try exporter.ids.map(kind: namespace, local: local, logical: remote)
        }
    }
}

/// Staging over stored review payloads and the library's assets (`fileURL` serves assets already stored).
public final class LibretaHeldStaging: SyncStaging {
    let store: LibretaStore
    var objects: [SHA256Hex: Data]

    init(store: LibretaStore, objects: [SHA256Hex: Data]) {
        self.store = store
        self.objects = objects
    }

    public func contains(_ hash: SHA256Hex) -> Bool { objects[hash] != nil || store.syncHasAsset(hash.string) }

    public func data(_ hash: SHA256Hex) throws -> Data {
        if let d = objects[hash] { return d }
        guard store.syncHasAsset(hash.string) else { throw SyncAdapterError(.invalidObject, "held") }
        return try store.assetData(hash.string)
    }

    public func fileURL(_ hash: SHA256Hex) throws -> URL {
        guard store.syncHasAsset(hash.string) else { throw SyncAdapterError(.invalidObject, "held") }
        return store.assetURL(hash.string)
    }
}
