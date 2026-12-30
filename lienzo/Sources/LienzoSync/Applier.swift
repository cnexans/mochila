import Foundation
import LienzoCore
import MochilaSyncCore

/// Validates and applies a received board document (RFC «Adapter obligations», Lienzo; WIRE.md «Lienzo records»).
/// Validation runs entirely before any write; the apply is one `LienzoStore.write` batch under the `sync:<peer>` actor,
/// joining the engine's transaction when one is open, so data, mappings, history and receipt commit together.
public struct LienzoSyncApplier {
    public let store: LienzoStore
    public let ids: LienzoSyncIDs
    public var isEditing: (String) -> Bool
    /// Documents agreed with the sending peer (its active grants), or nil for no restriction. A received board card
    /// adopts a detached root board here only when that board is in this scope or an earlier apply from the same peer
    /// detached it; a received card or connection moves here from another board only out of such a board. Otherwise a
    /// peer that learned the logical ID of a board shared only with another peer (or no longer shared) could pull it
    /// into its recursive scope, and this device would export it (RFC «Adapter obligations», Lienzo).
    public var pairScope: Set<WireUUID>?

    public init(store: LienzoStore, ids: LienzoSyncIDs, isEditing: @escaping (String) -> Bool = { _ in false },
                pairScope: Set<WireUUID>? = nil) {
        self.store = store
        self.ids = ids
        self.isEditing = isEditing
        self.pairScope = pairScope
    }

    /// The decoded, validated content of one revision.
    public struct Decoded {
        public var manifest: SyncManifest
        public var root: LienzoSyncCodec.Root?
        public var items: [LienzoSyncCodec.ItemRecord]
        public var connections: [LienzoSyncCodec.ConnectionRecord]
        public var assets: [SHA256Hex: SyncAssetRef]
    }

    /// Decodes every staged record and checks types, references, column structure, connection endpoints and the asset
    /// closure. Throws `SyncAdapterError` (UNSUPPORTED_TYPE or INVALID_OBJECT) with a path of fields and indexes only.
    public func decode(_ revision: SyncStagedRevision) throws -> Decoded {
        let m = revision.manifest
        guard m.app == LienzoSyncAdapter.appID else { throw SyncAdapterError(.incompatible, "manifest.app") }
        var decoded = Decoded(manifest: m, root: nil, items: [], connections: [], assets: [:])
        switch m.kind {
        case .delete, .exit:
            return decoded
        case .update, .restore, .move:
            break
        }
        // Type admission first: one unsupported record blocks only this document.
        for (k, d) in m.records.enumerated() where !LienzoSyncAdapter.supportedTypes.contains(d.type) {
            throw SyncAdapterError(.unsupportedType, "manifest.records[\(k)].type")
        }
        var kinds: [WireUUID: String] = [:]
        for (k, d) in m.records.enumerated() {
            let path = "manifest.records[\(k)]"
            let held = revision.staging.contains(d.hash) ? try revision.staging.data(d.hash) : try ids.object(d.hash)
            guard let data = held else { throw SyncAdapterError(.invalidObject, path + ".hash") }
            guard SHA256Hex.digest(of: data) == d.hash, data.count == d.bytes else { throw SyncAdapterError(.invalidObject, path + ".hash") }
            let record = try LienzoSyncCodec.decode(data, type: d.type, path: path)
            var refs: [WireUUID] = []
            var contentAssets: [String] = []
            switch record {
            case .root(let r):
                guard r.id == d.id, r.id == m.doc, m.root == m.doc, decoded.root == nil else { throw SyncAdapterError(.invalidObject, path + ".id") }
                decoded.root = r
            case .item(let i):
                guard i.id == d.id else { throw SyncAdapterError(.invalidObject, path + ".id") }
                if let p = i.parentItemId { refs.append(p) }
                contentAssets = LienzoSyncCodec.assetContentKeys.compactMap { if case .string(let s)? = i.content[$0] { return s } else { return nil } }
                if i.kind == .board || i.kind == .ref {
                    guard case .string? = i.content["linkedBoardId"] else { throw SyncAdapterError(.invalidObject, path + ".content.linkedBoardId") }
                }
                if i.kind == .board, case .string(let t)? = i.content["linkedBoardId"], t == m.doc.string {
                    throw SyncAdapterError(.invalidObject, path + ".content.linkedBoardId")
                }
                decoded.items.append(i)
                kinds[i.id] = i.kind == .column ? "column" : "card"
            case .connection(let c):
                guard c.id == d.id, c.fromId != c.toId else { throw SyncAdapterError(.invalidObject, path + ".id") }
                refs = [c.fromId, c.toId]
                decoded.connections.append(c)
                kinds[c.id] = "connection"
            }
            guard Array(Set(refs)).sorted() == d.refs else { throw SyncAdapterError(.invalidObject, path + ".refs") }
            guard Set(contentAssets) == Set(d.assets.map(\.hash.string)) else { throw SyncAdapterError(.invalidObject, path + ".assets") }
            for a in d.assets {
                let local = try store.asset(a.hash.string)
                guard revision.staging.contains(a.hash) || local != nil else {
                    throw SyncAdapterError(.invalidObject, path + ".assets")
                }
                decoded.assets[a.hash] = a
            }
        }
        guard decoded.root != nil else { throw SyncAdapterError(.invalidObject, "manifest.root") }
        // Column parents and connection endpoints exist in the manifest (WIRE: they must exist locally in it).
        for (k, i) in decoded.items.enumerated() {
            if let p = i.parentItemId, kinds[p] != "column" || i.kind == .column {
                throw SyncAdapterError(.invalidObject, "items[\(k)].parentItemId")
            }
        }
        for (k, c) in decoded.connections.enumerated() {
            guard let f = kinds[c.fromId], let t = kinds[c.toId], f != "connection", t != "connection" else {
                throw SyncAdapterError(.invalidObject, "connections[\(k)]")
            }
        }
        return decoded
    }

    /// Every asset a card references (`assetId`, `imageAssetId`, `iconAssetId`) is an image. A received one goes through
    /// the same checks as Lienzo's own image imports (RFC «Enforce disk, decoded size, schema and reference limits»):
    /// image bytes and at most `AssetInspector.maxImagePixels` declared pixels, so a peer cannot install an image bomb
    /// that the renderer then decodes. The declared MIME must name an image too. Anything else is INVALID_OBJECT.
    static func importImage(_ store: LienzoStore, _ url: URL, declared: SyncAssetRef) throws -> Asset {
        guard declared.mime.hasPrefix("image/") else { throw SyncAdapterError(.invalidObject, "assets.mime") }
        do {
            return try store.importAsset(fileURL: url, requireImage: true)
        } catch let e as LienzoError where e.code == .invalid {
            throw SyncAdapterError(.invalidObject, "assets")
        }
    }

    /// Applies a validated revision over the local board (or creates it). Assets are imported from staging first
    /// (content-addressed, so an interrupted apply leaves only unreferenced files). Unsaved editor state defers.
    public func apply(_ revision: SyncStagedRevision) throws -> SyncApplyOutcome {
        let d = try decode(revision)
        let m = d.manifest
        let actor = "sync:" + String(revision.peer.string.prefix(12))
        if m.kind == .delete || m.kind == .exit {
            guard let local = try ids.local(.board, m.doc), try store.board(local) != nil else { return .applied }
            if try isBusy(local) { return .deferred }
            try store.write(actor: actor, intent: "sincronizar") { w in
                w.tracksSyncChanges = false
                if m.kind == .delete {
                    // RFC «Deletion and restore»: only this board. Its live child boards are detached to the root
                    // first, so a child with concurrent local work, or one the sender never had, is not deleted with
                    // it. Each child the sender deleted arrives as its own `delete`, which the engine checks against
                    // this device's head (a concurrent edit becomes a review instead).
                    let children = try store.children(of: local).map(\.id)
                    for child in children { _ = try w.moveBoard(child, toParent: nil) }
                    _ = try w.deleteBoard(local)
                    try self.ids.markDetached(children, by: revision.peer)
                } else {
                    // Scope exit: the board stays here, detached to the local root (never a deletion).
                    _ = try w.moveBoard(local, toParent: nil)
                    try self.ids.markDetached([local], by: revision.peer)
                }
            }
            return .applied
        }
        let boardLocal = try ids.local(.board, m.doc) ?? allocate(.board, m.doc)
        if try isBusy(boardLocal) { return .deferred }
        let reachable = try self.reachable(peer: revision.peer)
        try checkReachable(d, boardLocal: boardLocal, reachable: reachable)

        for (hash, ref) in d.assets.sorted(by: { $0.key < $1.key }) where try store.asset(hash.string) == nil {
            let asset = try Self.importImage(store, try revision.staging.fileURL(hash), declared: ref)
            guard asset.id == hash.string else { throw SyncAdapterError(.invalidObject, "assets") }
        }

        try store.write(actor: actor, intent: "sincronizar") { w in
            // Untracked: the received revision and what it implies (adopting or releasing children) are no local edit.
            w.tracksSyncChanges = false
            var synced = try self.native(d, boardLocal: boardLocal)
            synced.reachable = reachable
            let children = try store.children(of: boardLocal).map(\.id)
            try w.applySynced(synced)
            // Boards this apply left detached (released by a removed ownership card, or the board itself waiting for
            // a parent that has not arrived) wait for this peer's card; anything placed since no longer waits.
            var detached = try children.filter { try store.board($0)?.parentId == nil }
            if d.root?.parentId != nil, try store.board(boardLocal)?.parentId == nil { detached.append(boardLocal) }
            try self.ids.markDetached(detached, by: revision.peer)
            try self.ids.forgetPlacedDetached()
            try self.ids.setDeclaredParent(board: boardLocal, parent: synced.board.parentId)
            // Children waiting for this board's ownership card that it no longer has are not its children.
            try self.ids.releaseDeclaredChildren(of: boardLocal,
                                                 keeping: Set(synced.items.filter { $0.kind == .board }.compactMap(\.content.linkedBoardId)))
            // Payloads become held objects: a repeat transfers nothing and this device can forward them unchanged.
            for r in m.records { try self.ids.saveObject(r.hash, try revision.staging.contains(r.hash) ? revision.staging.data(r.hash) : self.ids.object(r.hash)!) }
        }
        return .applied
    }

    /// Unsaved editor state, or a pending agent batch touching the board (RFC: exclude unapproved agent batches and
    /// defer dependent edits): the apply would delete the batch's live cards and overwrite the ones it changed, so it
    /// waits until the user accepts or discards the batch.
    func isBusy(_ boardLocal: String) throws -> Bool {
        if isEditing(boardLocal) { return true }
        return try store.syncPendingBoards().contains(boardLocal)
    }

    /// Local boards the sending peer can reach (`SyncedBoard.reachable`): its scope plus the boards its own earlier
    /// applies detached. nil without a pair scope (no restriction).
    func reachable(peer: SHA256Hex) throws -> Set<String>? {
        guard let pairScope else { return nil }
        var out = Set(try pairScope.compactMap { try ids.local(.board, $0) })
        out.formUnion(try ids.detached(by: peer))
        return out
    }

    /// A received card or connection whose logical ID names a live record of another board here that the peer cannot
    /// reach is INVALID_OBJECT (applying it would move that record onto this board and overwrite it). Runs before the
    /// write, so the error keeps its code.
    func checkReachable(_ d: Decoded, boardLocal: String, reachable: Set<String>?) throws {
        guard let reachable else { return }
        for (k, r) in d.items.enumerated() {
            if let local = try ids.local(.item, r.id), let before = try store.item(local), before.boardId != boardLocal,
               !reachable.contains(before.boardId) {
                throw SyncAdapterError(.invalidObject, "items[\(k)].id")
            }
        }
        for (k, r) in d.connections.enumerated() {
            if let local = try ids.local(.connection, r.id), let before = try store.connection(local), before.boardId != boardLocal,
               !reachable.contains(before.boardId) {
                throw SyncAdapterError(.invalidObject, "connections[\(k)].id")
            }
        }
    }

    func allocate(_ kind: LienzoSyncIDs.Kind, _ logical: WireUUID) throws -> String {
        if let existing = try ids.local(kind, logical) { return existing }
        let local = IDGenerator.make()
        try ids.map(kind, local: local, logical: logical)
        return local
    }

    /// Local board ID for a logical target; the unavailable target stays the nil UUID (never a board here).
    func boardTarget(_ s: String) throws -> String {
        guard let u = WireUUID(s), u != LienzoSyncCodec.unavailable else { return LienzoSyncCodec.unavailable.string }
        return try allocate(.board, u)
    }

    func native(_ d: Decoded, boardLocal: String) throws -> SyncedBoard {
        let root = d.root!
        let board = Board(id: boardLocal, title: root.title, parentId: try root.parentId.map { try allocate(.board, $0) },
                          createdAt: Date(timeIntervalSince1970: root.createdAt))
        var items: [Item] = []
        for r in d.items {
            var c = ItemContent()
            func s(_ k: String) -> String? { if case .string(let v)? = r.content[k] { return v } else { return nil } }
            c.text = try s("text").map { text in
                try LienzoSyncCodec.rewriteDeepLinks(text) { b, i in
                    let board = try boardTarget(b)
                    let item = try i.flatMap { WireUUID($0) }.map { try allocate(.item, $0) }
                    return (board, item)
                }
            }
            c.url = s("url"); c.title = s("title"); c.summary = s("summary"); c.imageURL = s("imageURL")
            c.siteName = s("siteName"); c.assetId = s("assetId"); c.videoId = s("videoId")
            c.imageAssetId = s("imageAssetId"); c.iconAssetId = s("iconAssetId"); c.contentType = s("contentType"); c.channel = s("channel")
            c.look = s("look"); c.icon = s("icon")
            c.fontSize = TextScale.sanitized(s("fontSize").flatMap(LienzoSyncCodec.real), look: c.look)
            if case .bool(let e)? = r.content["titleEdited"] { c.titleEdited = e }
            if let lb = s("linkedBoardId") {
                c.linkedBoardId = try boardTarget(lb)
                if let li = s("linkedItemId"), let u = WireUUID(li) { c.linkedItemId = try allocate(.item, u) }
            }
            items.append(Item(id: try allocate(.item, r.id), boardId: boardLocal, kind: r.kind, x: r.x ?? 0, y: r.y ?? 0, w: r.w, h: r.h,
                              z: r.z, color: r.color, parentItemId: try r.parentItemId.map { try allocate(.item, $0) },
                              sortIndex: r.sortIndex, content: c, createdAt: Date(timeIntervalSince1970: r.createdAt)))
        }
        var connections: [Connection] = []
        for r in d.connections {
            connections.append(Connection(id: try allocate(.connection, r.id), boardId: boardLocal, fromId: try allocate(.item, r.fromId),
                                          toId: try allocate(.item, r.toId), label: r.label, color: r.color, style: r.style,
                                          shape: r.shape, points: r.points, createdAt: Date(timeIntervalSince1970: r.createdAt)))
        }
        return SyncedBoard(board: board, items: items, connections: connections)
    }
}

/// Staging held in memory (records) with asset files written under a private directory: used by `lienzo sync
/// apply-doc` and the tests. The engine's own file staging (track T2) implements the same protocol.
public final class LienzoMemoryStaging: SyncStaging {
    public private(set) var objects: [SHA256Hex: Data] = [:]
    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    /// Adds an object after verifying its digest (staging holds verified objects only).
    public func add(_ data: Data) -> SHA256Hex {
        let hash = SHA256Hex.digest(of: data)
        objects[hash] = data
        return hash
    }

    public func remove(_ hash: SHA256Hex) { objects[hash] = nil }

    public func contains(_ hash: SHA256Hex) -> Bool { objects[hash] != nil }

    public func data(_ hash: SHA256Hex) throws -> Data {
        guard let d = objects[hash] else { throw SyncAdapterError(.invalidObject, "staging") }
        return d
    }

    public func fileURL(_ hash: SHA256Hex) throws -> URL {
        let d = try data(hash)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(hash.string)
        try d.write(to: url, options: .atomic)
        return url
    }
}
