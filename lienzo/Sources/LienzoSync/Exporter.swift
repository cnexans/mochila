import Foundation
import LienzoCore
import MochilaSyncCore

/// Exports one board document (WIRE.md «Manifest and records», Lienzo): the `lienzo.root.v1` board row plus its live
/// cards and connections in their approved state (pending agent batches excluded), with logical IDs, redacted targets
/// outside `visibility` and asset references by SHA-256.
public struct LienzoSyncExporter {
    public let store: LienzoStore
    public let ids: LienzoSyncIDs

    public init(store: LienzoStore, ids: LienzoSyncIDs) {
        self.store = store
        self.ids = ids
    }

    public func export(doc: WireUUID, rev: WireUUID, parents: [WireUUID], author: WireUUID,
                       visibility: SyncVisibility) throws -> SyncExportedRevision {
        guard let boardId = try ids.local(.board, doc) else { throw SyncAdapterError(.invalidObject, "doc") }
        return try store.syncTransaction {
            let state = try store.syncApprovedState(boardId: boardId)
            guard let board = state.board, !board.deleted else {
                let manifest = SyncManifest(app: LienzoSyncAdapter.appID, doc: doc, rev: rev, author: author, parents: parents,
                                            kind: .delete, root: nil, records: [], affected: [doc], group: nil)
                return SyncExportedRevision(manifest: manifest, manifestBytes: try SyncManifestCodec.encode(manifest), records: [:])
            }
            var records: [SyncRecordDescriptor] = []
            var payloads: [SHA256Hex: Data] = [:]

            func add(id: WireUUID, type: String, payload: Data, refs: [WireUUID], assets: [SyncAssetRef]) throws {
                let hash = SHA256Hex.digest(of: payload)
                payloads[hash] = payload
                try ids.saveObject(hash, payload)
                let sortedRefs = Array(Set(refs)).sorted()
                var seen = Set<SHA256Hex>()
                let sortedAssets = assets.filter { seen.insert($0.hash).inserted }.sorted { $0.hash < $1.hash }
                records.append(SyncRecordDescriptor(id: id, type: type, hash: hash, bytes: payload.count, refs: sortedRefs, assets: sortedAssets))
            }

            /// Logical ID of a board target, or the unavailable target when the receiver may not see it.
            /// A target received from a peer but not here yet keeps its mapped logical ID, so forwarding a board never
            /// cuts a link this device merely has not received.
            func boardTarget(_ local: String) throws -> WireUUID {
                let logical: WireUUID
                if let mapped = try ids.logical(.board, local) {
                    logical = mapped
                } else {
                    guard try store.board(local, includeDeleted: true) != nil else { return LienzoSyncCodec.unavailable }
                    logical = try ids.logicalOrCreate(.board, local)
                }
                return logical == doc || visibility.contains(logical) ? logical : LienzoSyncCodec.unavailable
            }
            func itemTarget(_ local: String, board: WireUUID) throws -> WireUUID? {
                guard board != LienzoSyncCodec.unavailable else { return nil }
                if let mapped = try ids.logical(.item, local) { return mapped }
                guard try store.item(local, includeDeleted: true) != nil else { return nil }
                return try ids.logicalOrCreate(.item, local)
            }

            // Root.
            // A received board still waiting for its parent exports the parent it declared, so this device never
            // echoes a detachment it did not make.
            let parent: WireUUID? = try (board.parentId ?? ids.declaredParent(of: boardId)).flatMap { p -> WireUUID? in
                let t = try boardTarget(p)
                return t == LienzoSyncCodec.unavailable ? nil : t
            }
            try add(id: doc, type: SyncStructuralType.root.syncTypeID,
                    payload: LienzoSyncCodec.rootPayload(id: doc, title: board.title, parentId: parent,
                                                         createdAt: board.createdAt.timeIntervalSince1970),
                    refs: [], assets: [])

            // Cards.
            let live = Set(state.items.map(\.id))
            for item in state.items {
                let id = try ids.logicalOrCreate(.item, item.id)
                let parentItem: WireUUID? = try item.parentItemId.flatMap { p in live.contains(p) ? try ids.logicalOrCreate(.item, p) : nil }
                var content: [(String, SyncJSON)] = []
                var assets: [SyncAssetRef] = []
                let c = item.content
                func s(_ k: String, _ v: String?) { if let v { content.append((k, .string(v))) } }
                func asset(_ k: String, _ v: String?) throws {
                    guard let v, let hash = SHA256Hex(v) else { return }
                    // Never export the card without an asset it names: a peer applying that would drop an image it
                    // holds. The change feed defers such a board (`LienzoSyncAdapter.changes`) until the file is back.
                    guard let a = try store.asset(v), FileManager.default.fileExists(atPath: store.assetURL(v).path) else {
                        throw SyncAdapterError(.invalidObject, "asset")
                    }
                    content.append((k, .string(v)))
                    assets.append(SyncAssetRef(hash: hash, bytes: a.size, mime: SyncWire.isMIME(a.mime) ? a.mime : "application/octet-stream"))
                }
                try asset("assetId", c.assetId)
                s("channel", c.channel)
                s("contentType", c.contentType)
                try asset("iconAssetId", c.iconAssetId)
                try asset("imageAssetId", c.imageAssetId)
                s("imageURL", c.imageURL)
                if let lb = c.linkedBoardId {
                    let target = try boardTarget(lb)
                    content.append(("linkedBoardId", .string(target.string)))
                    if let li = c.linkedItemId, let t = try itemTarget(li, board: target) {
                        content.append(("linkedItemId", .string(t.string)))
                    }
                }
                if let look = c.look {
                    s("look", look)
                    s("icon", c.icon)
                    if let size = c.fontSize { content.append(("fontSize", .string(LienzoSyncCodec.hex(size)))) }
                }
                s("siteName", c.siteName)
                s("summary", c.summary)
                if let text = c.text {
                    let rewritten = try LienzoSyncCodec.rewriteDeepLinks(text) { b, i in
                        let target = try boardTarget(b)
                        let item = try i.flatMap { try itemTarget($0, board: target) }
                        return (target.string, item?.string)
                    }
                    content.append(("text", .string(rewritten)))
                }
                s("title", c.title)
                if let e = c.titleEdited { content.append(("titleEdited", .bool(e))) }
                s("url", c.url)
                s("videoId", c.videoId)
                content.sort { SyncWire.precedes($0.0, $1.0) }
                try add(id: id, type: item.syncTypeID,
                        payload: LienzoSyncCodec.itemPayload(id: id, item: item, parentItemId: parentItem, content: content),
                        refs: parentItem.map { [$0] } ?? [], assets: assets)
            }

            // Connections.
            for c in state.connections {
                let id = try ids.logicalOrCreate(.connection, c.id)
                let from = try ids.logicalOrCreate(.item, c.fromId), to = try ids.logicalOrCreate(.item, c.toId)
                try add(id: id, type: SyncStructuralType.connection.syncTypeID,
                        payload: LienzoSyncCodec.connectionPayload(id: id, connection: c, from: from, to: to),
                        refs: [from, to].filter { $0 != id }, assets: [])
            }

            records.sort { $0.id < $1.id }
            let manifest = SyncManifest(app: LienzoSyncAdapter.appID, doc: doc, rev: rev, author: author, parents: parents,
                                        kind: .update, root: doc, records: records, affected: [], group: nil)
            return SyncExportedRevision(manifest: manifest, manifestBytes: try SyncManifestCodec.encode(manifest), records: payloads)
        }
    }
}
