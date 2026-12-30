package dev.lienzo.sync

import dev.lienzo.core.LienzoStore
import dev.lienzo.core.SyncStructuralType
import dev.lienzo.core.syncApprovedState
import dev.lienzo.core.syncTransaction
import dev.lienzo.core.syncTypeID
import dev.mochila.sync.SyncAdapterException
import dev.mochila.sync.SyncAssetRef
import dev.mochila.sync.SyncErrorCode
import dev.mochila.sync.SyncExportedRevision
import dev.mochila.sync.SyncHeadKind
import dev.mochila.sync.SyncJson
import dev.mochila.sync.SyncManifest
import dev.mochila.sync.SyncManifestCodec
import dev.mochila.sync.SyncRecordDescriptor
import dev.mochila.sync.SyncVisibility
import dev.mochila.sync.SyncWire
import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.WireUuid
import dev.mochila.sync.digest

/** Exports one board document (twin of Exporter.swift). */
class LienzoSyncExporter(val store: LienzoStore, val ids: LienzoSyncIds) {
    fun export(doc: WireUuid, rev: WireUuid, parents: List<WireUuid>, author: WireUuid, visibility: SyncVisibility): SyncExportedRevision {
        val boardId = ids.local(LienzoSyncIds.Kind.BOARD, doc) ?: throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "doc")
        return store.syncTransaction {
            val state = store.syncApprovedState(boardId)
            val board = state.board
            if (board == null || board.deleted) {
                val manifest = SyncManifest(
                    app = LienzoSyncAdapter.APP_ID, doc = doc, rev = rev, author = author, parents = parents,
                    kind = SyncHeadKind.DELETE, root = null, records = emptyList(), affected = listOf(doc), group = null,
                )
                return@syncTransaction SyncExportedRevision(manifest, SyncManifestCodec.encode(manifest), emptyMap())
            }
            val records = ArrayList<SyncRecordDescriptor>()
            val payloads = LinkedHashMap<Sha256Hex, ByteArray>()

            fun add(id: WireUuid, type: String, payload: ByteArray, refs: List<WireUuid>, assets: List<SyncAssetRef>) {
                val hash = Sha256Hex.digest(payload)
                payloads[hash] = payload
                ids.saveObject(hash, payload)
                records.add(SyncRecordDescriptor(id, type, hash, payload.size.toLong(), refs.toSortedSet().toList(), assets.distinctBy { it.hash }.sortedBy { it.hash }))
            }

            // A target received from a peer but not here yet keeps its mapped logical ID (forwarding never cuts a link).
            fun boardTarget(local: String): WireUuid {
                val mapped = ids.logical(LienzoSyncIds.Kind.BOARD, local)
                if (mapped == null && store.board(local, includeDeleted = true) == null) return LienzoSyncCodec.UNAVAILABLE
                val logical = mapped ?: ids.logicalOrCreate(LienzoSyncIds.Kind.BOARD, local)
                return if (logical == doc || logical in visibility) logical else LienzoSyncCodec.UNAVAILABLE
            }
            fun itemTarget(local: String, board: WireUuid): WireUuid? {
                if (board == LienzoSyncCodec.UNAVAILABLE) return null
                ids.logical(LienzoSyncIds.Kind.ITEM, local)?.let { return it }
                if (store.item(local, includeDeleted = true) == null) return null
                return ids.logicalOrCreate(LienzoSyncIds.Kind.ITEM, local)
            }

            // A received board still waiting for its parent exports the parent it declared (no echoed detachment).
            val parent = (board.parentId ?: ids.declaredParent(boardId))?.let { p -> boardTarget(p).takeIf { it != LienzoSyncCodec.UNAVAILABLE } }
            add(doc, SyncStructuralType.ROOT.syncTypeID, LienzoSyncCodec.rootPayload(doc, board.title, parent, board.createdAt), emptyList(), emptyList())

            val live = state.items.map { it.id }.toSet()
            for (item in state.items) {
                val id = ids.logicalOrCreate(LienzoSyncIds.Kind.ITEM, item.id)
                val parentItem = item.parentItemId?.takeIf { it in live }?.let { ids.logicalOrCreate(LienzoSyncIds.Kind.ITEM, it) }
                val content = ArrayList<Pair<String, SyncJson>>()
                val assets = ArrayList<SyncAssetRef>()
                val c = item.content
                fun s(k: String, v: String?) {
                    if (v != null) content.add(k to SyncJson.Str(v))
                }
                fun asset(k: String, v: String?) {
                    if (v == null) return
                    val hash = Sha256Hex.parse(v) ?: return
                    // Never export the card without an asset it names (the peer would drop its copy); the change feed
                    // defers such a board until the file is back (twin of Exporter.swift).
                    val a = store.asset(v)?.takeIf { store.assetFile(v).isFile }
                        ?: throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "asset")
                    content.add(k to SyncJson.Str(v))
                    assets.add(SyncAssetRef(hash, a.size.toLong(), if (SyncWire.isMime(a.mime)) a.mime else "application/octet-stream"))
                }
                asset("assetId", c.assetId)
                s("channel", c.channel)
                s("contentType", c.contentType)
                asset("iconAssetId", c.iconAssetId)
                asset("imageAssetId", c.imageAssetId)
                s("imageURL", c.imageURL)
                c.linkedBoardId?.let { lb ->
                    val target = boardTarget(lb)
                    content.add("linkedBoardId" to SyncJson.Str(target.value))
                    c.linkedItemId?.let { li -> itemTarget(li, target)?.let { content.add("linkedItemId" to SyncJson.Str(it.value)) } }
                }
                c.look?.let {
                    s("look", it)
                    s("icon", c.icon)
                    c.fontSize?.let { size -> content.add("fontSize" to SyncJson.Str(LienzoSyncCodec.hex(size))) }
                }
                s("siteName", c.siteName)
                s("summary", c.summary)
                c.text?.let { text ->
                    val rewritten = LienzoSyncCodec.rewriteDeepLinks(text) { b, i ->
                        val target = boardTarget(b)
                        target.value to i?.let { itemTarget(it, target) }?.value
                    }
                    content.add("text" to SyncJson.Str(rewritten))
                }
                s("title", c.title)
                c.titleEdited?.let { content.add("titleEdited" to SyncJson.Bool(it)) }
                s("url", c.url)
                s("videoId", c.videoId)
                add(id, item.syncTypeID, LienzoSyncCodec.itemPayload(id, item, parentItem, content), listOfNotNull(parentItem), assets)
            }

            for (c in state.connections) {
                val id = ids.logicalOrCreate(LienzoSyncIds.Kind.CONNECTION, c.id)
                val from = ids.logicalOrCreate(LienzoSyncIds.Kind.ITEM, c.fromId)
                val to = ids.logicalOrCreate(LienzoSyncIds.Kind.ITEM, c.toId)
                add(id, SyncStructuralType.CONNECTION.syncTypeID, LienzoSyncCodec.connectionPayload(id, c, from, to), listOf(from, to).filter { it != id }, emptyList())
            }

            records.sortBy { it.id }
            val manifest = SyncManifest(
                app = LienzoSyncAdapter.APP_ID, doc = doc, rev = rev, author = author, parents = parents,
                kind = SyncHeadKind.UPDATE, root = doc, records = records, affected = emptyList(), group = null,
            )
            SyncExportedRevision(manifest, SyncManifestCodec.encode(manifest), payloads)
        }
    }
}
