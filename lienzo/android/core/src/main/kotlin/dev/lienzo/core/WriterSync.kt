package dev.lienzo.core

/**
 * One board document as sync received it, already translated to local IDs by the `sync` module (twin of
 * Writer+Sync.swift): the board row and the complete live set of its cards and connections.
 */
data class SyncedBoard(
    val board: Board,
    val items: List<Item>,
    val connections: List<Connection>,
    /**
     * Boards (local IDs) the sending peer may reach through this apply: a board card adopts a detached root board only
     * when it is in this set, and a card or connection that lives on another board here moves onto this board only from
     * a board in it. null: unrestricted. Twin of Writer+Sync.swift.
     */
    val reachable: Set<String>? = null,
) {
    internal fun reaches(board: String, target: String): Boolean = board == target || reachable?.contains(board) ?: true
}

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

    // A parent that is missing here or would make a cycle detaches the board to the root. A null parent is also what a
    // peer that cannot see the parent sends (a child-only grant redacts it), so it keeps the local placement while that
    // parent is live and still holds an ownership card for the board. Twin of Writer+Sync.swift.
    val beforeBoard = store.board(boardId, includeDeleted = true)
    val descendants = store.descendantIds(boardId)
    var parent: String? = null
    val received = synced.board.parentId
    if (received != null) {
        if (received != boardId && store.board(received) != null && received !in descendants) parent = received
    } else {
        val local = beforeBoard?.parentId
        if (local != null && local != boardId && store.board(local) != null && local !in descendants &&
            store.items(local).any { it.kind == ItemKind.BOARD && it.content.linkedBoardId == boardId }
        ) parent = local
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
        if (before != null && !before.deleted && !synced.reaches(before.boardId, boardId)) throw invalid("card of a board outside the scope")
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
        if (before != null && !before.deleted && !synced.reaches(before.boardId, boardId)) throw invalid("connection of a board outside the scope")
        var n = c.copy(deleted = false)
        if (before != null) n = n.copy(version = before.version, updatedAt = before.updatedAt, updatedBy = before.updatedBy)
        commit(n, before)
    }

    for (column in synced.items) if (column.kind == ItemKind.COLUMN) layoutColumn(column.id)
    // A board card owns its target: an orphaned target is adopted here, but only a board the peer can reach.
    for (card in synced.items) {
        if (card.kind != ItemKind.BOARD) continue
        val target = card.content.linkedBoardId ?: continue
        val child = store.board(target) ?: continue
        if (child.parentId == null && synced.reachable?.contains(target) != false && boardId !in store.descendantIds(target)) {
            commit(child.copy(parentId = boardId), child)
        }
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
