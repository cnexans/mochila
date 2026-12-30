package dev.lienzo.sync

import dev.lienzo.core.Board
import dev.lienzo.core.Connection
import dev.lienzo.core.IdGenerator
import dev.lienzo.core.Item
import dev.lienzo.core.ItemContent
import dev.lienzo.core.ItemKind
import dev.lienzo.core.LienzoStore
import dev.lienzo.core.SyncedBoard
import dev.lienzo.core.TextScale
import dev.lienzo.core.applySynced
import dev.lienzo.core.deleteBoard
import dev.lienzo.core.moveBoard
import dev.lienzo.core.syncPendingBoards
import dev.mochila.sync.Sha256Hex
import dev.mochila.sync.SyncAdapterException
import dev.mochila.sync.SyncApplyOutcome
import dev.mochila.sync.SyncAssetRef
import dev.mochila.sync.SyncErrorCode
import dev.mochila.sync.SyncHeadKind
import dev.mochila.sync.SyncJson
import dev.mochila.sync.SyncManifest
import dev.mochila.sync.SyncStagedRevision
import dev.mochila.sync.SyncStaging
import dev.mochila.sync.WireUuid
import dev.mochila.sync.digest
import java.io.File

/** Validates and applies a received board document (twin of Applier.swift). */
/**
 * [pairScope]: documents agreed with the sending peer (its active grants), or null for no restriction. A received board
 * card adopts a detached root board here only when that board is in this scope or an earlier apply from the same peer
 * detached it; a received card or connection moves here from another board only out of such a board (twin of
 * Applier.swift).
 */
class LienzoSyncApplier(
    val store: LienzoStore,
    val ids: LienzoSyncIds,
    val isEditing: (String) -> Boolean = { false },
    val pairScope: Set<WireUuid>? = null,
) {
    companion object {
        /**
         * Every asset a card references (`assetId`, `imageAssetId`, `iconAssetId`) is an image. A received one goes
         * through the same checks as Lienzo's own image imports (RFC «Enforce disk, decoded size, schema and reference
         * limits»): image bytes and at most `AssetInspector.MAX_IMAGE_PIXELS` declared pixels, so a peer cannot install an
         * image bomb that the renderer then decodes. The declared MIME must name an image too. Otherwise INVALID_OBJECT.
         */
        fun importImage(store: LienzoStore, file: File, declared: SyncAssetRef): dev.lienzo.core.Asset {
            if (!declared.mime.startsWith("image/")) throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "assets.mime")
            return try {
                store.importAsset(file, requireImage = true)
            } catch (e: dev.lienzo.core.LienzoException) {
                if (e.code != dev.lienzo.core.LienzoErrorCode.INVALID) throw e
                throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "assets")
            }
        }
    }

    class Decoded(
        val manifest: SyncManifest,
        val root: LienzoSyncCodec.Root?,
        val items: List<LienzoSyncCodec.ItemRecord>,
        val connections: List<LienzoSyncCodec.ConnectionRecord>,
        val assets: Map<Sha256Hex, SyncAssetRef>,
    )

    private fun err(code: SyncErrorCode, path: String) = SyncAdapterException(code, path)

    fun decode(revision: SyncStagedRevision): Decoded {
        val m = revision.manifest
        if (m.app != LienzoSyncAdapter.APP_ID) throw err(SyncErrorCode.INCOMPATIBLE, "manifest.app")
        if (m.kind == SyncHeadKind.DELETE || m.kind == SyncHeadKind.EXIT) return Decoded(m, null, emptyList(), emptyList(), emptyMap())
        m.records.forEachIndexed { k, d ->
            if (d.type !in LienzoSyncAdapter.SUPPORTED_TYPES) throw err(SyncErrorCode.UNSUPPORTED_TYPE, "manifest.records[$k].type")
        }
        var root: LienzoSyncCodec.Root? = null
        val items = ArrayList<LienzoSyncCodec.ItemRecord>()
        val connections = ArrayList<LienzoSyncCodec.ConnectionRecord>()
        val assets = LinkedHashMap<Sha256Hex, SyncAssetRef>()
        val kinds = HashMap<WireUuid, String>()
        m.records.forEachIndexed { k, d ->
            val path = "manifest.records[$k]"
            val data = (if (revision.staging.contains(d.hash)) revision.staging.data(d.hash) else ids.obj(d.hash))
                ?: throw err(SyncErrorCode.INVALID_OBJECT, "$path.hash")
            if (Sha256Hex.digest(data) != d.hash || data.size.toLong() != d.bytes) throw err(SyncErrorCode.INVALID_OBJECT, "$path.hash")
            var refs: List<WireUuid> = emptyList()
            var contentAssets: List<String> = emptyList()
            when (val record = LienzoSyncCodec.decode(data, d.type, path)) {
                is LienzoSyncCodec.Root -> {
                    if (record.id != d.id || record.id != m.doc || m.root != m.doc || root != null) throw err(SyncErrorCode.INVALID_OBJECT, "$path.id")
                    root = record
                }
                is LienzoSyncCodec.ItemRecord -> {
                    if (record.id != d.id) throw err(SyncErrorCode.INVALID_OBJECT, "$path.id")
                    refs = listOfNotNull(record.parentItemId)
                    contentAssets = LienzoSyncCodec.ASSET_CONTENT_KEYS.mapNotNull { (record.content[it] as? SyncJson.Str)?.value }
                    if (record.kind == ItemKind.BOARD || record.kind == ItemKind.REF) {
                        if (record.content["linkedBoardId"] !is SyncJson.Str) throw err(SyncErrorCode.INVALID_OBJECT, "$path.content.linkedBoardId")
                    }
                    if (record.kind == ItemKind.BOARD && (record.content["linkedBoardId"] as? SyncJson.Str)?.value == m.doc.value) {
                        throw err(SyncErrorCode.INVALID_OBJECT, "$path.content.linkedBoardId")
                    }
                    items.add(record)
                    kinds[record.id] = if (record.kind == ItemKind.COLUMN) "column" else "card"
                }
                is LienzoSyncCodec.ConnectionRecord -> {
                    if (record.id != d.id || record.fromId == record.toId) throw err(SyncErrorCode.INVALID_OBJECT, "$path.id")
                    refs = listOf(record.fromId, record.toId)
                    connections.add(record)
                    kinds[record.id] = "connection"
                }
            }
            if (refs.toSortedSet().toList() != d.refs) throw err(SyncErrorCode.INVALID_OBJECT, "$path.refs")
            if (contentAssets.toSet() != d.assets.map { it.hash.value }.toSet()) throw err(SyncErrorCode.INVALID_OBJECT, "$path.assets")
            for (a in d.assets) {
                if (!revision.staging.contains(a.hash) && store.asset(a.hash.value) == null) throw err(SyncErrorCode.INVALID_OBJECT, "$path.assets")
                assets[a.hash] = a
            }
        }
        if (root == null) throw err(SyncErrorCode.INVALID_OBJECT, "manifest.root")
        items.forEachIndexed { k, i ->
            val p = i.parentItemId
            if (p != null && (kinds[p] != "column" || i.kind == ItemKind.COLUMN)) throw err(SyncErrorCode.INVALID_OBJECT, "items[$k].parentItemId")
        }
        connections.forEachIndexed { k, c ->
            val f = kinds[c.fromId]
            val t = kinds[c.toId]
            if (f == null || t == null || f == "connection" || t == "connection") throw err(SyncErrorCode.INVALID_OBJECT, "connections[$k]")
        }
        return Decoded(m, root, items, connections, assets)
    }

    fun apply(revision: SyncStagedRevision): SyncApplyOutcome {
        val d = decode(revision)
        val m = d.manifest
        val actor = "sync:" + revision.peer.value.take(12)
        if (m.kind == SyncHeadKind.DELETE || m.kind == SyncHeadKind.EXIT) {
            val local = ids.local(LienzoSyncIds.Kind.BOARD, m.doc)?.takeIf { store.board(it) != null } ?: return SyncApplyOutcome.APPLIED
            if (isBusy(local)) return SyncApplyOutcome.DEFERRED
            store.write(actor, "sincronizar") { w ->
                w.tracksSyncChanges = false
                if (m.kind == SyncHeadKind.DELETE) {
                    // RFC «Deletion and restore»: only this board. Its live child boards are detached to the root
                    // first, so a child with concurrent local work, or one the sender never had, is not deleted with
                    // it. Each child the sender deleted arrives as its own `delete`, checked against this device's head.
                    val children = store.children(local).map { it.id }
                    for (child in children) w.moveBoard(child, null)
                    w.deleteBoard(local)
                    ids.markDetached(children, revision.peer)
                } else {
                    w.moveBoard(local, null)
                    ids.markDetached(listOf(local), revision.peer)
                }
            }
            return SyncApplyOutcome.APPLIED
        }
        val boardLocal = ids.local(LienzoSyncIds.Kind.BOARD, m.doc) ?: allocate(LienzoSyncIds.Kind.BOARD, m.doc)
        if (isBusy(boardLocal)) return SyncApplyOutcome.DEFERRED
        val reachable = reachable(revision.peer)
        checkReachable(d, boardLocal, reachable)
        for (hash in d.assets.keys.sorted()) {
            if (store.asset(hash.value) != null) continue
            val asset = importImage(store, revision.staging.file(hash), d.assets.getValue(hash))
            if (asset.id != hash.value) throw err(SyncErrorCode.INVALID_OBJECT, "assets")
        }
        store.write(actor, "sincronizar") { w ->
            // Untracked: the received revision and what it implies (adopting or releasing children) are no local edit.
            w.tracksSyncChanges = false
            val synced = native(d, boardLocal).copy(reachable = reachable)
            val children = store.children(boardLocal).map { it.id }
            w.applySynced(synced)
            // Boards this apply left detached (released by a removed ownership card, or the board itself waiting for a
            // parent that has not arrived) wait for this peer's card; anything placed since no longer waits.
            val detached = children.filter { store.board(it)?.parentId == null }.toMutableList()
            if (d.root?.parentId != null && store.board(boardLocal)?.parentId == null) detached += boardLocal
            ids.markDetached(detached, revision.peer)
            ids.forgetPlacedDetached()
            ids.setDeclaredParent(boardLocal, synced.board.parentId)
            // Children waiting for this board's ownership card that it no longer has are not its children.
            ids.releaseDeclaredChildren(boardLocal, synced.items.filter { it.kind == ItemKind.BOARD }.mapNotNull { it.content.linkedBoardId }.toSet())
            for (r in m.records) ids.saveObject(r.hash, if (revision.staging.contains(r.hash)) revision.staging.data(r.hash) else ids.obj(r.hash)!!)
        }
        return SyncApplyOutcome.APPLIED
    }

    /**
     * Unsaved editor state, or a pending agent batch touching the board (RFC: exclude unapproved agent batches and defer
     * dependent edits): the apply would delete the batch's live cards and overwrite the ones it changed, so it waits
     * until the user accepts or discards the batch.
     */
    private fun isBusy(boardLocal: String): Boolean = isEditing(boardLocal) || boardLocal in store.syncPendingBoards()

    /** Local boards the sending peer can reach: its scope plus the boards its own earlier applies detached. */
    private fun reachable(peer: Sha256Hex): Set<String>? {
        val scope = pairScope ?: return null
        return scope.mapNotNull { ids.local(LienzoSyncIds.Kind.BOARD, it) }.toSet() + ids.detached(peer)
    }

    /**
     * A received card or connection whose logical ID names a live record of another board here that the peer cannot
     * reach is INVALID_OBJECT (applying it would move that record onto this board and overwrite it).
     */
    private fun checkReachable(d: Decoded, boardLocal: String, reachable: Set<String>?) {
        if (reachable == null) return
        d.items.forEachIndexed { k, r ->
            val before = ids.local(LienzoSyncIds.Kind.ITEM, r.id)?.let { store.item(it) }
            if (before != null && before.boardId != boardLocal && before.boardId !in reachable) throw err(SyncErrorCode.INVALID_OBJECT, "items[$k].id")
        }
        d.connections.forEachIndexed { k, r ->
            val before = ids.local(LienzoSyncIds.Kind.CONNECTION, r.id)?.let { store.connection(it) }
            if (before != null && before.boardId != boardLocal && before.boardId !in reachable) {
                throw err(SyncErrorCode.INVALID_OBJECT, "connections[$k].id")
            }
        }
    }

    private fun allocate(kind: LienzoSyncIds.Kind, logical: WireUuid): String =
        ids.local(kind, logical) ?: IdGenerator.make().also { ids.map(kind, it, logical) }

    private fun boardTarget(s: String): String {
        val u = WireUuid.parse(s)
        if (u == null || u == LienzoSyncCodec.UNAVAILABLE) return LienzoSyncCodec.UNAVAILABLE.value
        return allocate(LienzoSyncIds.Kind.BOARD, u)
    }

    internal fun native(d: Decoded, boardLocal: String): SyncedBoard {
        val root = d.root!!
        val board = Board(id = boardLocal, title = root.title, parentId = root.parentId?.let { allocate(LienzoSyncIds.Kind.BOARD, it) }, createdAt = root.createdAt)
        val items = d.items.map { r ->
            fun s(k: String) = (r.content[k] as? SyncJson.Str)?.value
            var linkedBoard: String? = null
            var linkedItem: String? = null
            s("linkedBoardId")?.let { lb ->
                linkedBoard = boardTarget(lb)
                s("linkedItemId")?.let { li -> WireUuid.parse(li)?.let { linkedItem = allocate(LienzoSyncIds.Kind.ITEM, it) } }
            }
            val content = ItemContent(
                text = s("text")?.let { text ->
                    LienzoSyncCodec.rewriteDeepLinks(text) { b, i ->
                        boardTarget(b) to i?.let { WireUuid.parse(it) }?.let { allocate(LienzoSyncIds.Kind.ITEM, it) }
                    }
                },
                url = s("url"), title = s("title"), summary = s("summary"), imageURL = s("imageURL"), siteName = s("siteName"),
                assetId = s("assetId"), videoId = s("videoId"), linkedBoardId = linkedBoard, linkedItemId = linkedItem,
                imageAssetId = s("imageAssetId"), iconAssetId = s("iconAssetId"), contentType = s("contentType"), channel = s("channel"),
                titleEdited = (r.content["titleEdited"] as? SyncJson.Bool)?.value, look = s("look"), icon = s("icon"),
                fontSize = TextScale.sanitized(s("fontSize")?.let(LienzoSyncCodec::real), s("look")),
            )
            Item(
                id = allocate(LienzoSyncIds.Kind.ITEM, r.id), boardId = boardLocal, kind = r.kind, x = r.x ?: 0.0, y = r.y ?: 0.0,
                w = r.w, h = r.h, z = r.z, color = r.color, parentItemId = r.parentItemId?.let { allocate(LienzoSyncIds.Kind.ITEM, it) },
                sortIndex = r.sortIndex, content = content, createdAt = r.createdAt,
            )
        }
        val connections = d.connections.map { r ->
            Connection(
                id = allocate(LienzoSyncIds.Kind.CONNECTION, r.id), boardId = boardLocal, fromId = allocate(LienzoSyncIds.Kind.ITEM, r.fromId),
                toId = allocate(LienzoSyncIds.Kind.ITEM, r.toId), label = r.label, color = r.color, style = r.style,
                shape = r.shape, points = r.points, createdAt = r.createdAt,
            )
        }
        return SyncedBoard(board, items, connections)
    }
}

/** Staging held in memory with asset files under [directory] (twin of LienzoMemoryStaging). */
class LienzoMemoryStaging(val directory: File) : SyncStaging {
    private val objects = LinkedHashMap<Sha256Hex, ByteArray>()

    fun add(data: ByteArray): Sha256Hex = Sha256Hex.digest(data).also { objects[it] = data }
    fun remove(hash: Sha256Hex) {
        objects.remove(hash)
    }

    override fun contains(hash: Sha256Hex) = objects.containsKey(hash)
    override fun data(hash: Sha256Hex): ByteArray = objects[hash] ?: throw SyncAdapterException(SyncErrorCode.INVALID_OBJECT, "staging")
    override fun file(hash: Sha256Hex): File {
        val d = data(hash)
        directory.mkdirs()
        return File(directory, hash.value).also { it.writeBytes(d) }
    }
}
