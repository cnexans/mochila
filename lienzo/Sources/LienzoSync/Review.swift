import Foundation
import LienzoCore
import MochilaSyncCore

/// Durable review for boards (RFC «Durable review»; WIRE.md «Lienzo review»). The engine's `SyncReviewLedger` owns the
/// review rows, revisions and receipts; this keeps the board side in the same transaction:
///
/// - `storeInput` keeps the remote snapshot (canonical manifest, record payloads as held objects, assets imported into
///   the library) and pins the hashes of both inputs, without touching the board.
/// - `resolve` applies the choice: keep this device's board, take the received one (applied like a sync apply), or keep
///   both, forking the received branch into a new board with fresh card and connection IDs next to the original (with
///   a fresh ownership card in its parent). Child-board cards in a fork become reference cards, so no board gains a
///   second owner.
/// - `relink` gives a board the remote logical ID after a confirmed duplicate link.
public struct LienzoSyncReviews {
    public let store: LienzoStore
    public let ids: LienzoSyncIDs
    public var isEditing: (String) -> Bool
    /// The documents agreed with a peer (`LienzoSyncAdapter.pairScope`): taking a received board applies it under the
    /// same limits as a sync apply from that peer. Returns nil for no restriction.
    public var pairScope: (SHA256Hex) throws -> Set<WireUUID>? = { _ in nil }

    public init(store: LienzoStore, ids: LienzoSyncIDs, isEditing: @escaping (String) -> Bool = { _ in false }) {
        self.store = store
        self.ids = ids
        self.isEditing = isEditing
    }

    public static let schema = [
        """
        CREATE TABLE IF NOT EXISTS lienzo_sync_reviews (
            review TEXT PRIMARY KEY,
            doc TEXT NOT NULL,
            remote_head TEXT NOT NULL,
            manifest BLOB NOT NULL
        )
        """,
        """
        CREATE TABLE IF NOT EXISTS lienzo_sync_pins (
            review TEXT NOT NULL,
            hash TEXT NOT NULL,
            PRIMARY KEY (review, hash)
        )
        """,
    ]

    /// Creates the review tables (idempotent; run by `LienzoSyncAdapter.enable`, never by a migration).
    public func enable() throws {
        try store.syncTransaction { for sql in Self.schema { try store.syncExecute(sql) } }
    }

    // MARK: Store

    public func storeInput(_ revision: SyncStagedRevision, review: SyncReviewRecord) throws {
        try enable()
        let applier = LienzoSyncApplier(store: store, ids: ids)
        let d = try applier.decode(revision)
        let manifestBytes = revision.staging.contains(revision.digest)
            ? try revision.staging.data(revision.digest) : try SyncManifestCodec.encode(revision.manifest)
        guard SHA256Hex.digest(of: manifestBytes) == revision.digest else {
            throw SyncAdapterError(.invalidObject, "manifest")
        }
        // Assets first (content-addressed: an interrupted store leaves only unreferenced files).
        for hash in d.assets.keys.sorted() where try store.asset(hash.string) == nil {
            let asset = try LienzoSyncApplier.importImage(store, try revision.staging.fileURL(hash), declared: d.assets[hash]!)
            guard asset.id == hash.string else { throw SyncAdapterError(.invalidObject, "assets") }
        }
        var pins = Set<String>()
        for r in revision.manifest.records {
            let data = revision.staging.contains(r.hash) ? try revision.staging.data(r.hash) : try ids.object(r.hash)
            guard let data else { throw SyncAdapterError(.invalidObject, "records") }
            try ids.saveObject(r.hash, data)
            pins.insert(r.hash.string)
            for a in r.assets { pins.insert(a.hash.string) }
        }
        // The local input: the board as it stands (its records are held objects once exported) and its assets.
        if let local = try ids.local(.board, review.doc) {
            for i in try store.items(in: local) { pins.formUnion(i.content.assetIds) }
        }
        try store.syncExecute("INSERT OR REPLACE INTO lienzo_sync_reviews (review, doc, remote_head, manifest) VALUES (?, ?, ?, ?)",
                              [.text(review.id.string), .text(review.doc.string), .text(review.remoteHead.string), .blob(manifestBytes)])
        for p in pins.sorted() {
            try store.syncExecute("INSERT OR IGNORE INTO lienzo_sync_pins (review, hash) VALUES (?, ?)", [.text(review.id.string), .text(p)])
        }
    }

    /// The stored remote input of a review, if this device holds it.
    public func remoteInput(review: WireUUID) throws -> (manifest: SyncManifest, digest: SHA256Hex)? {
        try enable()
        guard let row = try store.syncQuery("SELECT manifest FROM lienzo_sync_reviews WHERE review = ?", [.text(review.string)]).first,
              case .blob(let bytes)? = row.values.first else { return nil }
        return (try SyncManifestCodec.decode(bytes, expecting: nil), SHA256Hex.digest(of: bytes))
    }

    /// Hashes pinned by unresolved reviews (exempt from cleanup).
    public func pinnedHashes() throws -> Set<String> {
        try enable()
        return Set(try store.syncQuery("SELECT hash FROM lienzo_sync_pins", []).compactMap { row in
            if case .text(let s)? = row.values.first { return s } else { return nil }
        })
    }

    // MARK: Preview

    public func preview(_ review: SyncReviewRecord) throws -> SyncReviewPreview {
        let local = try ids.local(.board, review.doc)
        let board = try local.flatMap { try store.board($0, includeDeleted: true) }
        var localSummary: String
        var localEditedAt: Date?
        var localTexts: [String] = []
        if let local, let board, !board.deleted {
            let items = try store.items(in: local), connections = try store.connections(in: local)
            localTexts = items.compactMap { $0.content.text ?? $0.content.title }
            localSummary = Self.summary(cards: items.count, connections: connections.count)
            // The board's latest local edit (fix round 2). The peer's version has no edit time: `updatedAt` is
            // per-device and stays off the wire (WIRE.md «Lienzo boards»), so its card reads «Hora desconocida».
            localEditedAt = ([board.updatedAt] + items.map(\.updatedAt) + connections.map(\.updatedAt)).max()
        } else {
            localSummary = "Eliminado en este dispositivo"
        }
        var title = board?.title ?? "Tablero"
        let remoteSummary: String
        if let input = try remoteInput(review: review.id) {
            let m = input.manifest
            if m.kind == .delete || m.kind == .exit {
                remoteSummary = "Eliminado en el otro dispositivo"
            } else {
                let connections = m.records.filter { $0.type == SyncStructuralType.connection.syncTypeID }.count
                let cards = m.records.count - connections - 1
                let remoteTexts = m.records.filter { $0.type != SyncStructuralType.root.syncTypeID
                    && $0.type != SyncStructuralType.connection.syncTypeID }.compactMap { d -> String? in
                    guard let data = try? ids.object(d.hash),
                          case .item(let r)? = try? LienzoSyncCodec.decode(data, type: d.type, path: "item") else { return nil }
                    if case .string(let t)? = r.content["text"] { return t }
                    if case .string(let t)? = r.content["title"] { return t }
                    return nil
                }
                remoteSummary = Self.summary(cards: cards, connections: connections)
                    + Self.excerpt(remoteTexts.first { !localTexts.contains($0) })
                if localEditedAt != nil { localSummary += Self.excerpt(localTexts.first { !remoteTexts.contains($0) }) }
                if board == nil, let root = m.records.first(where: { $0.type == SyncStructuralType.root.syncTypeID }),
                   let data = try ids.object(root.hash),
                   case .root(let r) = try LienzoSyncCodec.decode(data, type: root.type, path: "root") {
                    title = r.title
                }
            }
        } else {
            remoteSummary = "Esperando la otra versión"
        }
        return SyncReviewPreview(title: title, localSummary: localSummary, remoteSummary: remoteSummary,
                                 localEditedAt: localEditedAt)
    }

    /// « · «solo B»»: a card text only this version has, so two versions with the same counts can be told apart
    /// (fix round 2). Kotlin twin: `LienzoSyncReviews.excerpt`.
    static func excerpt(_ text: String?) -> String {
        guard let t = text?.split(whereSeparator: \.isNewline).first.map(String.init)?
            .trimmingCharacters(in: .whitespaces), !t.isEmpty else { return "" }
        return " · «" + (t.count > 40 ? String(t.prefix(39)) + "…" : t) + "»"
    }

    static func summary(cards: Int, connections: Int) -> String {
        "\(cards) \(cards == 1 ? "tarjeta" : "tarjetas"), \(connections) \(connections == 1 ? "conexión" : "conexiones")"
    }

    // MARK: Resolve

    public func resolve(_ review: SyncReviewRecord, choice: SyncReviewChoice, fork: WireUUID?) throws {
        guard let input = try remoteInput(review: review.id) else { throw SyncAdapterError(.invalidObject, "review") }
        let staged = SyncStagedRevision(manifest: input.manifest, digest: input.digest, peer: review.peer,
                                        staging: LienzoHeldStaging(store: store, ids: ids))
        switch choice {
        case .keepLocal:
            break
        case .keepRemote:
            let outcome = try LienzoSyncApplier(store: store, ids: ids, isEditing: isEditing,
                                                pairScope: try pairScope(review.peer)).apply(staged)
            guard outcome == .applied else { throw SyncAdapterError(.staleBase, "review.editing") }
        case .keepBoth:
            guard let fork else { throw SyncAdapterError(.invalidObject, "review.fork") }
            guard input.manifest.kind != .delete, input.manifest.kind != .exit else {
                // Nothing to fork: the received side is a deletion. Keep this device's board or take the deletion.
                throw SyncAdapterError(.invalidObject, "review.choice")
            }
            try forkBoard(staged, doc: review.doc, fork: fork)
        }
        try store.syncExecute("DELETE FROM lienzo_sync_pins WHERE review = ?", [.text(review.id.string)])
    }

    /// Writes the received branch as a new board `fork` next to the original: fresh logical (derived from the fork ID,
    /// so a retry names them alike) and native IDs for cards and connections, a fresh ownership card in the parent.
    func forkBoard(_ staged: SyncStagedRevision, doc: WireUUID, fork: WireUUID) throws {
        if let existing = try ids.local(.board, fork), try store.board(existing) != nil { return }
        let applier = LienzoSyncApplier(store: store, ids: ids)
        var d = try applier.decode(staged)
        func derived(_ kind: String, _ id: WireUUID) -> WireUUID { SyncDerivedID.uuid("fork-\(kind):\(fork.string):\(id.string)") }
        d.root?.id = fork
        d.items = d.items.map { r in
            var n = r
            n.id = derived("item", r.id)
            n.parentItemId = r.parentItemId.map { derived("item", $0) }
            if n.kind == .board { n.kind = .ref }
            return n
        }
        d.connections = d.connections.map { c in
            var n = c
            n.id = derived("connection", c.id)
            n.fromId = derived("item", c.fromId)
            n.toId = derived("item", c.toId)
            return n
        }
        // Next to the original board when it is live here, else under the received parent, else at the root.
        var parent: String?
        if let local = try ids.local(.board, doc), let original = try store.board(local, includeDeleted: true) {
            parent = original.parentId
        }
        if parent == nil, let p = d.root?.parentId { parent = try ids.local(.board, p) }
        if let p = parent, try store.board(p) == nil { parent = nil }
        let title = d.root?.title ?? "Tablero"
        try store.write(actor: Actor.user, intent: "conservar ambas versiones") { w in
            let creation = try w.createBoard(title: title, parentId: parent)
            try ids.map(.board, local: creation.board.id, logical: fork)
            var synced = try applier.native(d, boardLocal: creation.board.id)
            synced.board.parentId = parent
            try w.applySynced(synced)
        }
    }

    // MARK: Duplicate link

    public func relink(doc: WireUUID, to remote: WireUUID) throws {
        guard let local = try ids.local(.board, doc) else { throw SyncAdapterError(.invalidObject, "relink.doc") }
        guard try ids.local(.board, remote) == nil else { throw SyncAdapterError(.invalidObject, "relink.remote") }
        try store.syncExecute("UPDATE lienzo_sync_ids SET logical = ? WHERE kind = ? AND local = ?",
                              [.text(remote.string), .text(LienzoSyncIDs.Kind.board.rawValue), .text(local)])
    }
}

/// Staging over what this library already holds (held record payloads and imported assets): resolves a stored review
/// input after the transfer staging is gone.
public final class LienzoHeldStaging: SyncStaging {
    let store: LienzoStore
    let ids: LienzoSyncIDs

    public init(store: LienzoStore, ids: LienzoSyncIDs) {
        self.store = store
        self.ids = ids
    }

    public func contains(_ hash: SHA256Hex) -> Bool {
        ((try? ids.object(hash)) ?? nil) != nil || ((try? store.asset(hash.string)) ?? nil) != nil
    }

    public func data(_ hash: SHA256Hex) throws -> Data {
        if let d = try ids.object(hash) { return d }
        if try store.asset(hash.string) != nil { return try store.assetData(hash.string) }
        throw SyncAdapterError(.invalidObject, "held")
    }

    public func fileURL(_ hash: SHA256Hex) throws -> URL {
        guard try store.asset(hash.string) != nil else { throw SyncAdapterError(.invalidObject, "held") }
        return store.assetURL(hash.string)
    }
}
