package dev.lienzo.core

/** A recoverable deletion (schema v2 `trash`; twin of Trash.swift). */
data class TrashEntry(
    val id: String,
    val entity: Entity,
    val entityId: String,
    val boardId: String,
    val parentId: String?,
    val cardId: String?,
    val title: String,
    val batchId: String,
    val actor: String,
    val deletedAt: Double,
    val restoredAt: Double?,
    val purgedAt: Double?,
) {
    enum class Entity(val raw: String) { BOARD("board"), ITEM("item"), FOLDER("folder") }
}

private fun Writer.connectionRow(id: String): Connection? =
    db.queryOne("SELECT $CONNECTION_COLUMNS FROM connections WHERE id = ?", id)?.let(::connectionFromRow)

/** Groups this write's deletions into trash entries (see Trash.swift). */
internal fun Writer.recordTrash() {
    if (deletedInWrite.isEmpty()) return
    val deleted = deletedInWrite.toList()
    deletedInWrite.clear()
    val boards = ArrayList<Board>()
    val items = ArrayList<Item>()
    val connections = ArrayList<Connection>()
    val folders = ArrayList<Folder>()
    for ((entity, id) in deleted) {
        when (entity) {
            EntityType.FOLDER -> store.folder(id, includeDeleted = true)?.takeIf { it.deleted }?.let(folders::add)
            EntityType.BOARD -> store.board(id, includeDeleted = true)?.takeIf { it.deleted }?.let(boards::add)
            EntityType.ITEM -> store.item(id, includeDeleted = true)?.takeIf { it.deleted }?.let(items::add)
            EntityType.CONNECTION -> connectionRow(id)?.takeIf { it.deleted }?.let(connections::add)
        }
    }
    val deletedBoards = boards.map { it.id }.toSet()
    fun topBoard(id: String): String? {
        if (id !in deletedBoards) return null
        var current = id
        val seen = hashSetOf(id)
        while (true) {
            val p = boards.firstOrNull { it.id == current }?.parentId ?: break
            if (p !in deletedBoards || !seen.add(p)) break
            current = p
        }
        return current
    }
    val deletedFolders = folders.map { it.id }.toSet()
    fun topFolder(id: String): String? {
        if (id !in deletedFolders) return null
        var current = id
        val seen = hashSetOf(id)
        while (true) {
            val p = folders.firstOrNull { it.id == current }?.parentId ?: break
            if (p !in deletedFolders || !seen.add(p)) break
            current = p
        }
        return current
    }
    class Entry(val id: String, val entity: TrashEntry.Entity, val entityId: String, val boardId: String, val parentId: String?, val cardId: String?, val title: String)
    val entries = ArrayList<Entry>()
    val members = LinkedHashMap<String, MutableList<Pair<EntityType, String>>>()
    val entryOfRoot = HashMap<String, String>()
    // A folder deleted with its parent folder belongs to the parent's entry; so does a top-level board in it.
    val entryOfFolder = HashMap<String, String>()
    for (f in folders) {
        if (topFolder(f.id) != f.id) continue
        val tid = IdGenerator.make()
        entries.add(Entry(tid, TrashEntry.Entity.FOLDER, f.id, f.id, f.parentId, null, f.title))
        entryOfFolder[f.id] = tid
    }
    for (f in folders) topFolder(f.id)?.let { entryOfFolder[it] }?.let { members.getOrPut(it) { ArrayList() }.add(EntityType.FOLDER to f.id) }
    for (b in boards) {
        if (topBoard(b.id) != b.id) continue
        val inFolder = b.folderId?.takeIf { b.parentId == null }?.let { topFolder(it) }?.let { entryOfFolder[it] }
        if (inFolder != null) {
            entryOfRoot[b.id] = inFolder
            continue
        }
        val tid = IdGenerator.make()
        val card = items.firstOrNull { it.kind == ItemKind.BOARD && it.content.linkedBoardId == b.id && it.boardId == b.parentId }
        entries.add(Entry(tid, TrashEntry.Entity.BOARD, b.id, b.id, b.parentId, card?.id, b.title))
        entryOfRoot[b.id] = tid
    }
    val entryOfItem = HashMap<String, String>()
    for (i in items) {
        val viaBoard = topBoard(i.boardId)?.let { entryOfRoot[it] }
            ?: if (i.kind == ItemKind.BOARD) i.content.linkedBoardId?.let { entryOfRoot[it] } else null
        if (viaBoard != null) {
            members.getOrPut(viaBoard) { ArrayList() }.add(EntityType.ITEM to i.id)
            entryOfItem[i.id] = viaBoard
            continue
        }
        val tid = IdGenerator.make()
        entries.add(Entry(tid, TrashEntry.Entity.ITEM, i.id, i.boardId, i.parentItemId, null, trashTitle(i)))
        members.getOrPut(tid) { ArrayList() }.add(EntityType.ITEM to i.id)
        entryOfItem[i.id] = tid
    }
    for (b in boards) topBoard(b.id)?.let { entryOfRoot[it] }?.let { members.getOrPut(it) { ArrayList() }.add(EntityType.BOARD to b.id) }
    for (c in connections) {
        val tid = topBoard(c.boardId)?.let { entryOfRoot[it] } ?: entryOfItem[c.fromId] ?: entryOfItem[c.toId] ?: continue
        members.getOrPut(tid) { ArrayList() }.add(EntityType.CONNECTION to c.id)
    }
    val now = LienzoClock.now()
    for (e in entries) {
        db.run(
            "INSERT INTO trash (id, entity, entity_id, board_id, parent_id, card_id, title, batch_id, actor, deleted_at)\nVALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            e.id, e.entity.raw, e.entityId, e.boardId, e.parentId, e.cardId, e.title, batchId, actor, now,
        )
        for ((entity, id) in members[e.id].orEmpty()) {
            db.run("INSERT OR IGNORE INTO trash_members (trash_id, entity, entity_id) VALUES (?, ?, ?)", e.id, entity.raw, id)
        }
    }
}

internal fun trashTitle(i: Item): String {
    i.content.title?.takeIf { it.isNotEmpty() }?.let { return it }
    i.content.text?.let { text ->
        val line = text.lineSequence().firstOrNull()?.trim().orEmpty()
        if (line.isNotEmpty()) return line.take(80)
    }
    return i.content.url ?: i.kind.raw
}

/**
 * Restores a trash entry (see Trash.swift): a board returns under its old parent with its `board` card when that parent
 * is live, else at the root; a card needs its board live. Throws `not_found` for an unknown, restored or purged entry.
 */
fun Writer.restoreTrash(trashId: String): TrashEntry {
    val entry = store.trashEntry(trashId)?.takeIf { it.restoredAt == null && it.purgedAt == null }
        ?: throw LienzoException(LienzoErrorCode.NOT_FOUND, "trash entry $trashId not found or no longer restorable")
    val memberIds = db.query("SELECT entity, entity_id FROM trash_members WHERE trash_id = ?", trashId).mapNotNull { r ->
        val e = EntityType.from(r.string("entity")) ?: return@mapNotNull null
        val id = r.string("entity_id") ?: return@mapNotNull null
        e to id
    }
    maintenance {
        when (entry.entity) {
            TrashEntry.Entity.FOLDER -> {
                val parentLive = entry.parentId?.let { store.folder(it) } != null
                val all = memberIds.filter { it.first == EntityType.FOLDER }.mapNotNull { store.folder(it.second, includeDeleted = true) }
                for (f in all.filter { it.id == entry.entityId } + all.filter { it.id != entry.entityId }) {
                    if (!f.deleted) continue
                    var n = f.copy(deleted = false)
                    if (f.id == entry.entityId) n = n.copy(parentId = if (parentLive) entry.parentId else null)
                    commit(n, f)
                }
                val boardRows = memberIds.filter { it.first == EntityType.BOARD }.mapNotNull { store.board(it.second, includeDeleted = true) }
                // Top-level boards first, then the boards inside them.
                val boards = boardRows.filter { it.parentId == null } + boardRows.filter { it.parentId != null }
                for (b in boards) {
                    if (!b.deleted) continue
                    var n = b.copy(deleted = false)
                    n.parentId?.let { p -> if (store.board(p) == null) n = n.copy(parentId = null) }
                    val f = n.folderId
                    if (n.parentId == null && f != null && store.folder(f) == null) n = n.copy(folderId = null)
                    commit(n, b)
                }
                restoreItems(memberIds, emptySet())
                for (b in boards) reindexChildLink(b.id)
            }
            TrashEntry.Entity.BOARD -> {
                val parentLive = entry.parentId?.let { store.board(it) } != null
                val all = memberIds.filter { it.first == EntityType.BOARD }.mapNotNull { store.board(it.second, includeDeleted = true) }
                val boards = all.filter { it.id == entry.entityId } + all.filter { it.id != entry.entityId }
                for (b in boards) {
                    if (!b.deleted) continue
                    var n = b.copy(deleted = false)
                    if (b.id == entry.entityId) {
                        n = n.copy(parentId = if (parentLive) entry.parentId else null)
                        // Back in its folder when that folder is live, else at the root.
                        val f = n.folderId
                        if (n.parentId == null && f != null && store.folder(f) == null) n = n.copy(folderId = null)
                    }
                    commit(n, b)
                }
                restoreItems(memberIds, if (parentLive) emptySet() else setOfNotNull(entry.cardId))
                val parent = entry.parentId
                if (parentLive && parent != null && cardsLinking(entry.entityId).none { it.kind == ItemKind.BOARD && it.boardId == parent }) {
                    addBoardCard(entry.entityId, parent, Placement.Auto, null)
                }
                for (b in boards) reindexChildLink(b.id)
            }
            TrashEntry.Entity.ITEM -> {
                if (store.board(entry.boardId) == null) {
                    throw LienzoException(LienzoErrorCode.NOT_FOUND, "the board of trash entry $trashId is deleted; restore it first")
                }
                restoreItems(memberIds, emptySet())
            }
        }
    }
    db.run("UPDATE trash SET restored_at = ? WHERE id = ?", LienzoClock.now(), trashId)
    return store.trashEntry(trashId)!!
}

private fun Writer.restoreItems(memberIds: List<Pair<EntityType, String>>, skipping: Set<String>) {
    val items = memberIds.filter { it.first == EntityType.ITEM && it.second !in skipping }
        .mapNotNull { store.item(it.second, includeDeleted = true) }
        .sortedBy { if (it.kind == ItemKind.COLUMN) 0 else 1 }
    val columns = java.util.TreeSet<String>()
    for (i in items) {
        if (!i.deleted || store.board(i.boardId) == null) continue
        var n = i.copy(deleted = false)
        i.parentItemId?.let { p ->
            val column = store.item(p)
            if (column != null && column.kind == ItemKind.COLUMN && column.boardId == i.boardId) columns.add(p) else n = n.copy(parentItemId = null)
        }
        commit(n, i)
        if (i.kind == ItemKind.COLUMN) columns.add(i.id)
    }
    for ((entity, id) in memberIds) {
        if (entity != EntityType.CONNECTION) continue
        val c = connectionRow(id)?.takeIf { it.deleted } ?: continue
        val from = store.item(c.fromId) ?: continue
        val to = store.item(c.toId) ?: continue
        if (from.boardId != c.boardId || to.boardId != c.boardId) continue
        commit(c.copy(deleted = false), c)
    }
    for (column in columns) layoutColumn(column)
}

/** Ends a trash entry's restorability (retention): rows stay soft-deleted as markers. */
fun Writer.purgeTrash(trashId: String) {
    db.run("UPDATE trash SET purged_at = ? WHERE id = ? AND purged_at IS NULL", LienzoClock.now(), trashId)
    modifiedOtherRows = true
}

private const val TRASH_COLUMNS = "id, entity, entity_id, board_id, parent_id, card_id, title, batch_id, actor, deleted_at, restored_at, purged_at"

private fun trashEntryFromRow(r: SqlRow) = TrashEntry(
    id = r.string("id").orEmpty(),
    entity = when (r.string("entity")) {
        "board" -> TrashEntry.Entity.BOARD
        "folder" -> TrashEntry.Entity.FOLDER
        else -> TrashEntry.Entity.ITEM
    },
    entityId = r.string("entity_id").orEmpty(), boardId = r.string("board_id").orEmpty(), parentId = r.string("parent_id"),
    cardId = r.string("card_id"), title = r.string("title").orEmpty(), batchId = r.string("batch_id").orEmpty(),
    actor = r.string("actor").orEmpty(), deletedAt = r.double("deleted_at") ?: 0.0, restoredAt = r.double("restored_at"),
    purgedAt = r.double("purged_at"),
)

/** Restorable entries, newest first (see Trash.swift). */
fun LienzoStore.trashList(): List<TrashEntry> = db.query(
    """
    SELECT $TRASH_COLUMNS FROM trash t
    WHERE restored_at IS NULL AND purged_at IS NULL
      AND ((entity = 'board' AND EXISTS (SELECT 1 FROM boards b WHERE b.id = t.entity_id AND b.deleted = 1))
        OR (entity = 'item' AND EXISTS (SELECT 1 FROM items i WHERE i.id = t.entity_id AND i.deleted = 1))
        OR (entity = 'folder' AND EXISTS (SELECT 1 FROM folders f WHERE f.id = t.entity_id AND f.deleted = 1)))
    ORDER BY deleted_at DESC, rowid DESC
    """.trimIndent(),
).map(::trashEntryFromRow)

fun LienzoStore.trashEntry(id: String): TrashEntry? =
    db.queryOne("SELECT $TRASH_COLUMNS FROM trash WHERE id = ?", id)?.let(::trashEntryFromRow)

fun LienzoStore.trashEntryForEntity(entityId: String): TrashEntry? = trashList().firstOrNull { it.entityId == entityId }
