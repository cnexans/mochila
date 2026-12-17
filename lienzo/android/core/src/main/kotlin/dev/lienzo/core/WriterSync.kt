package dev.lienzo.core

/**
 * One board document as sync received it, already translated to local IDs by the `sync` module (twin of
 * Writer+Sync.swift): the board row and the complete live set of its cards and connections.
 */
data class SyncedBoard(val board: Board, val items: List<Item>, val connections: List<Connection>)

/**
 * Sync apply (internal API for the `sync` module): makes the board hold exactly the given cards and connections,
 * preserving every ID and never converting kinds, in this write's batch, skipping permission checks like maintenance.
 * Throws `invalid` on a structural violation; the caller's write then rolls back and nothing is published.
 */
fun Writer.applySynced(synced: SyncedBoard) {
    maintenance { applySyncedBoard(synced) }
}

private fun Writer.applySyncedBoard(synced: SyncedBoard) {
    val boardId = synced.board.id
    fun invalid(what: String) = LienzoException.invalid("synced board: $what")
    val byId = LinkedHashMap<String, Item>()
    for (i in synced.items) {
        if (i.boardId != boardId) throw invalid("card of another board")
        if (byId.put(i.id, i) != null) throw invalid("repeated card id")
    }
    for (i in synced.items) {
        i.parentItemId?.let { p ->
            val column = byId[p]
            if (p == i.id || column == null || column.kind != ItemKind.COLUMN || i.kind == ItemKind.COLUMN || column.parentItemId != null) {
                throw invalid("column parent")
            }
        }
        if (i.kind == ItemKind.BOARD || i.kind == ItemKind.REF) {
            val target = i.content.linkedBoardId ?: throw invalid("card without target")
            if (i.kind == ItemKind.BOARD && target == boardId) throw invalid("board card owning its own board")
        }
    }
    val connectionIds = HashSet<String>()
    for (c in synced.connections) {
        if (c.boardId != boardId || !connectionIds.add(c.id)) throw invalid("connection")
        if (c.fromId == c.toId || byId[c.fromId] == null || byId[c.toId] == null) throw invalid("connection endpoint")
    }

    val beforeBoard = store.board(boardId, includeDeleted = true)
    var parent: String? = null
    synced.board.parentId?.let { p ->
        if (p != boardId && store.board(p) != null && p !in store.descendantIds(boardId)) parent = p
    }
    val board = (beforeBoard ?: synced.board).copy(
        title = sanitizeBoardTitle(synced.board.title), createdAt = synced.board.createdAt, deleted = false, parentId = parent,
    )
    commit(board, beforeBoard)

    for (c in store.connections(boardId)) if (c.id !in connectionIds) commit(c.copy(deleted = true), c)
    val unowned = HashSet<String>()
    for (i in store.items(boardId)) {
        if (byId.containsKey(i.id)) continue
        if (i.kind == ItemKind.BOARD) i.content.linkedBoardId?.let { unowned += it }
        for (c in store.connectionsOf(i.id)) commit(c.copy(deleted = true), c)
        commit(i.copy(deleted = true), i)
    }

    val maxZ = Geometry.MAX_INTEGER_FIELD.toInt()
    for (i in synced.items.sortedWith(compareBy<Item>({ if (it.kind == ItemKind.COLUMN) 0 else 1 }, { it.id }))) {
        val before = store.item(i.id, includeDeleted = true)
        var n = i.copy(
            x = clampCoordinate(i.x), y = clampCoordinate(i.y), z = i.z.coerceIn(-maxZ, maxZ),
            w = if (i.w.isFinite() && i.w > 0) minOf(i.w, Geometry.MAX_SIZE) else i.kind.defaultWidth,
            h = i.h?.let { h -> if (h.isFinite() && h > 0) minOf(h, Geometry.MAX_SIZE) else null },
            deleted = false,
        )
        if (before != null) {
            n = n.copy(version = before.version, updatedAt = before.updatedAt, updatedBy = before.updatedBy)
            if (n.parentItemId != null) n = n.copy(x = before.x, y = before.y)
        }
        commit(n, before)
    }

    for (c in synced.connections.sortedBy { it.id }) {
        val before = db.queryOne("SELECT $CONNECTION_COLUMNS FROM connections WHERE id = ?", c.id)?.let(::connectionFromRow)
        var n = c.copy(deleted = false)
        if (before != null) n = n.copy(version = before.version, updatedAt = before.updatedAt, updatedBy = before.updatedBy)
        commit(n, before)
    }

    for (column in synced.items) if (column.kind == ItemKind.COLUMN) layoutColumn(column.id)
    for (card in synced.items) {
        if (card.kind != ItemKind.BOARD) continue
        val target = card.content.linkedBoardId ?: continue
        val child = store.board(target) ?: continue
        if (child.parentId == null && boardId !in store.descendantIds(target)) commit(child.copy(parentId = boardId), child)
        reindexChildLink(target)
    }
    // A removed ownership card releases its child (RFC «Lienzo moves across grants»: a child moved out of the shared
    // subtree is detached to the root, never left with a parent that has no card for it). Twin of Writer+Sync.swift.
    val owned = synced.items.filter { it.kind == ItemKind.BOARD }.mapNotNull { it.content.linkedBoardId }.toSet()
    for (t in (unowned - owned).sorted()) {
        val child = store.board(t) ?: continue
        if (child.parentId != boardId) continue
        commit(child.copy(parentId = null), child)
        reindexChildLink(t)
    }
    reindexChildLink(boardId)
}
