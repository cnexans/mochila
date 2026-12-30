package dev.lienzo.core

/**
 * An explicitly given value for a patch field whose new value may itself be null (Swift `T??`):
 * a `Some<T?>?` field that is null means "unchanged"; `Some(null)` means "clear".
 */
data class Some<out T>(val value: T)

/**
 * The write context of one batch (port of LienzoCore's `Writer`). Obtained from [LienzoStore.write]; every
 * entity change goes through the `commit` primitives, which bump versions, record the change log, check
 * agent permissions and keep the links/FTS indexes current.
 */
class Writer internal constructor(val store: LienzoStore, val actor: String, var intent: String?, continuing: String? = null) {
    val batchId: String = continuing ?: IdGenerator.make()

    /** Existing batch this write records into ([LienzoStore.write] `continuing`). */
    internal var continuedBatch: Batch? = null
    internal val db get() = store.db
    internal val isAgent: Boolean = Actor.isAgent(actor)
    internal var changeCount = 0
        private set
    internal val touchedBoards = LinkedHashSet<String>()
    /**
     * Boards (sync documents) whose synced rows this write changed: recorded in `sync_dirty` by [finish] while sync
     * tracking is on. Column-child x/y ([layoutColumn]) and the derived indexes never add to it.
     */
    internal val syncDirtyBoards = java.util.TreeSet<String>()
    /**
     * False for a sync apply (`dev.lienzo.sync`): what it writes is the received revision or implied by it (a child
     * adopted or released by ownership cards, the parent card a received deletion removes), never a local edit, so no
     * board is marked dirty. Marks already present stay (twin of Writer.swift).
     */
    var tracksSyncChanges = true
    /** Entities this write soft-deleted, in order: `finish` groups them into trash entries (`recordTrash`). */
    internal val deletedInWrite = ArrayList<Pair<EntityType, String>>()
    /**
     * While > 0, deletions are bookkeeping, not the user's (the board card a board move takes off its old parent):
     * they never reach the trash.
     */
    private var untrashedDepth = 0
    private var pendingByPermission = false
    internal var undoOf: String? = null
    internal var modifiedOtherRows = false
    internal var storedBatch: Batch? = null
        private set
    private val permissionCache = HashMap<String, BoardPermission>()
    /** [titleKey]s (old and new) of boards/cards created, renamed, deleted or moved in this write. */
    private val changedTitles = LinkedHashSet<String>()
    /** Ids of boards/cards created, deleted or moved in this write (deep links mentioning them are re-resolved). */
    private val changedIds = LinkedHashSet<String>()
    /** Set when a board was reparented: path-based wiki links (`[[/A/B]]`) of every note are re-resolved. */
    private var refreshAllWikiLinks = false
    /** While > 0, derived bookkeeping writes skip permission checks. */
    private var maintenanceDepth = 0
    /** While > 0, the writer is reverting a `pending` batch: those restores do not make this batch pending. */
    private var revertingPendingDepth = 0
    /**
     * Columns this write placed automatically (no explicit x/y), with their placement and the position it gave.
     * Cards added to such a column in the same write grow it downward, so it is re-placed whenever it would
     * overlap other cards ([reflowAutoPlacedColumn]).
     */
    internal val autoPlacedColumns = HashMap<String, AutoPlacedColumn>()

    internal data class AutoPlacedColumn(val placement: Placement, val x: Double, val y: Double)

    /** True when this write will be stored as `pending` (agent touching a `confirm` board). */
    val isPending: Boolean get() = pendingByPermission

    /** Number of changes recorded so far in this write. */
    val recordedChangeCount: Int get() = changeCount

    internal val didModify: Boolean get() = changeCount > 0 || modifiedOtherRows

    // MARK: - Permissions

    internal fun permission(boardId: String): BoardPermission =
        permissionCache.getOrPut(boardId) { store.board(boardId, includeDeleted = true)?.permission ?: BoardPermission.FREE }

    /** Throws `readonly` when an agent writes to a read-only board; marks the batch pending for `confirm` boards. */
    internal fun checkWritable(boardId: String) {
        if (!isAgent || maintenanceDepth != 0) return
        when (permission(boardId)) {
            BoardPermission.FREE -> {}
            BoardPermission.CONFIRM -> if (revertingPendingDepth == 0) pendingByPermission = true
            BoardPermission.READONLY -> {
                val title = store.board(boardId, includeDeleted = true)?.title ?: boardId
                throw LienzoException(
                    LienzoErrorCode.READONLY, "board '$title' ($boardId) is read-only for agents",
                    hint = "ask the user to change it in the Lienzo app (Actividad ▸ Permisos)",
                )
            }
        }
    }

    /**
     * Agents may only make a live board stricter (free → confirm → readonly). Every board write checks it, not
     * only `setPermission`: an agent undoing (or discarding) a batch that made the board stricter would otherwise
     * switch the user's confirmation off. Throws `readonly`.
     */
    internal fun checkPermissionChange(before: Board, after: Board) {
        if (!isAgent || maintenanceDepth != 0 || before.deleted || after.deleted) return
        if (after.permission.strictness >= before.permission.strictness) return
        throw LienzoException(
            LienzoErrorCode.READONLY,
            "only the user can relax the permission of board '${before.title}' (${before.permission.raw} → ${after.permission.raw})",
            hint = "ask the user to change it in the Lienzo app (Actividad ▸ Permisos)",
        )
    }

    internal fun <T> maintenance(body: () -> T): T {
        maintenanceDepth++
        try {
            return body()
        } finally {
            maintenanceDepth--
        }
    }

    /** Runs deletions that are bookkeeping of another change (see [untrashedDepth]). */
    internal fun <T> untrashed(body: () -> T): T {
        untrashedDepth++
        try {
            return body()
        } finally {
            untrashedDepth--
        }
    }

    internal fun <T> revertingPending(body: () -> T): T {
        revertingPendingDepth++
        try {
            return body()
        } finally {
            revertingPendingDepth--
        }
    }

    // MARK: - Commit primitives

    private fun op(beforeDeleted: Boolean?, afterDeleted: Boolean): ChangeOp = when {
        beforeDeleted == null -> ChangeOp.CREATE
        !beforeDeleted && afterDeleted -> ChangeOp.DELETE
        beforeDeleted && !afterDeleted -> ChangeOp.CREATE
        else -> ChangeOp.UPDATE
    }

    private fun record(entity: EntityType, id: String, boardId: String?, op: ChangeOp, before: JsonEncodable?, after: JsonEncodable) {
        db.run(
            "INSERT INTO changes (batch_id, board_id, entity, entity_id, op, actor, \"before\", \"after\", at)\nVALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
            batchId, boardId, entity.raw, id, op.raw, actor, before?.let { Json.encode(it.toJson()) }, Json.encode(after.toJson()),
            LienzoClock.now(),
        )
        changeCount++
        // Undo and discard of pending work revert creations: those are not user deletions and never reach the trash.
        if (op == ChangeOp.DELETE && undoOf == null && revertingPendingDepth == 0 && untrashedDepth == 0) deletedInWrite.add(entity to id)
    }

    internal fun commit(board: Board, before: Board?): Board {
        // A board inside another board is never in a folder (Board.folderId).
        val new = if (board.parentId != null && board.folderId != null) board.copy(folderId = null) else board
        if (before != null) {
            checkWritable(before.id)
            checkPermissionChange(before, new)
            val cmp = new.copy(version = before.version, updatedAt = before.updatedAt, updatedBy = before.updatedBy)
            if (cmp == before) return before
        }
        val b = new.copy(version = (before?.version ?: 0) + 1, updatedAt = LienzoClock.now(), updatedBy = actor)
        db.run(
            """
            INSERT INTO boards ($BOARD_COLUMNS) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET title = excluded.title, parent_id = excluded.parent_id,
              permission = excluded.permission, created_at = excluded.created_at, updated_at = excluded.updated_at,
              updated_by = excluded.updated_by, version = excluded.version, deleted = excluded.deleted,
              folder_id = excluded.folder_id
            """.trimIndent(),
            b.id, b.title, b.parentId, b.permission.raw, b.createdAt, b.updatedAt, b.updatedBy, b.version, b.deleted, b.folderId,
        )
        record(EntityType.BOARD, b.id, b.id, op(before?.deleted, b.deleted), before, b)
        permissionCache[b.id] = b.permission
        touchedBoards.add(b.id)
        // The folder is local organization (not in sync documents): a change of folder alone marks nothing dirty.
        val synced = b.copy(
            folderId = before?.folderId, version = before?.version ?: 0, updatedAt = before?.updatedAt ?: b.updatedAt,
            updatedBy = before?.updatedBy ?: b.updatedBy,
        )
        if (synced != before) syncDirtyBoards.add(b.id)
        b.parentId?.let { touchedBoards.add(it) }
        before?.parentId?.let { touchedBoards.add(it) }
        if (before == null || before.title != b.title || before.deleted != b.deleted) {
            before?.title?.let { changedTitles.add(titleKey(it)) }
            changedTitles.add(titleKey(b.title))
            changedIds.add(b.id)
        }
        if (before != null && before.parentId != b.parentId) refreshAllWikiLinks = true
        reindex(b)
        if (before?.title != b.title || before?.deleted != b.deleted) {
            // Board/ref cards display the target board title.
            for (card in cardsLinking(b.id)) reindexSearch(card)
        }
        return b
    }

    /**
     * Writes a folder row (insert or update), bumping version and recording the change (entity `folder`, no board).
     * [before] must be the current row (null for a new folder). Folders have no permission: any actor may write them.
     */
    internal fun commit(folder: Folder, before: Folder?): Folder {
        if (before != null) {
            val cmp = folder.copy(version = before.version, updatedAt = before.updatedAt, updatedBy = before.updatedBy)
            if (cmp == before) return before
        }
        val f = folder.copy(version = (before?.version ?: 0) + 1, updatedAt = LienzoClock.now(), updatedBy = actor)
        db.run(
            """
            INSERT INTO folders ($FOLDER_COLUMNS) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET title = excluded.title, parent_id = excluded.parent_id,
              created_at = excluded.created_at, updated_at = excluded.updated_at, updated_by = excluded.updated_by,
              version = excluded.version, deleted = excluded.deleted
            """.trimIndent(),
            f.id, f.title, f.parentId, f.createdAt, f.updatedAt, f.updatedBy, f.version, f.deleted,
        )
        record(EntityType.FOLDER, f.id, null, op(before?.deleted, f.deleted), before, f)
        return f
    }

    internal fun commit(item: Item, before: Item?): Item {
        checkWritable(item.boardId)
        if (before != null) {
            if (before.boardId != item.boardId) checkWritable(before.boardId)
            val cmp = item.copy(version = before.version, updatedAt = before.updatedAt, updatedBy = before.updatedBy)
            if (cmp == before) return before
        }
        val i = item.copy(version = (before?.version ?: 0) + 1, updatedAt = LienzoClock.now(), updatedBy = actor)
        val content = Json.encode(i.content.toJson())
        db.run(
            """
            INSERT INTO items ($ITEM_COLUMNS) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET board_id = excluded.board_id, kind = excluded.kind, x = excluded.x,
              y = excluded.y, w = excluded.w, h = excluded.h, z = excluded.z, color = excluded.color,
              parent_item_id = excluded.parent_item_id, sort_index = excluded.sort_index, content = excluded.content,
              created_at = excluded.created_at, updated_at = excluded.updated_at, updated_by = excluded.updated_by,
              version = excluded.version, deleted = excluded.deleted
            """.trimIndent(),
            i.id, i.boardId, i.kind.raw, i.x, i.y, i.w, i.h, i.z, i.color?.raw, i.parentItemId, i.sortIndex, content,
            i.createdAt, i.updatedAt, i.updatedBy, i.version, i.deleted,
        )
        // Cards in a column sit where the column stacks them: keep their stored x/y in step (see `layoutColumn`).
        val columns = ArrayList<String>()
        if (i.kind == ItemKind.COLUMN) columns.add(i.id)
        i.parentItemId?.let { columns.add(it) }
        before?.parentItemId?.let { if (it != i.parentItemId) columns.add(it) }
        for (columnId in columns) layoutColumn(columnId)
        i.parentItemId?.let { p -> if (!i.deleted && autoPlacedColumns.containsKey(p)) reflowAutoPlacedColumn(p) }
        if (i.parentItemId != null && !i.deleted) {
            db.queryOne("SELECT x, y FROM items WHERE id = ?", i.id)?.let { row ->
                i.x = row.double("x") ?: i.x
                i.y = row.double("y") ?: i.y
            }
        }
        record(EntityType.ITEM, i.id, i.boardId, op(before?.deleted, i.deleted), before, i)
        touchedBoards.add(i.boardId)
        before?.boardId?.let { touchedBoards.add(it) }
        syncDirtyBoards.add(i.boardId)
        before?.boardId?.let { syncDirtyBoards.add(it) }
        val oldTitle = before?.let { store.displayTitle(it) }
        val newTitle = store.displayTitle(i)
        if (before == null || oldTitle != newTitle || before.deleted != i.deleted || before.boardId != i.boardId) {
            oldTitle?.let { changedTitles.add(titleKey(it)) }
            changedTitles.add(titleKey(newTitle))
            changedIds.add(i.id)
        }
        reindex(i, oldTitle)
        if (oldTitle != null && oldTitle != newTitle) {
            // Ref cards pointing at this card display its title.
            for (ref in db.query("SELECT $ITEM_COLUMNS FROM items WHERE deleted = 0 AND kind = 'ref' AND json_extract(content, '$.linkedItemId') = ?", i.id)) {
                reindexSearch(itemFromRow(ref))
            }
        }
        if (before != null && before.kind == ItemKind.BOARD) {
            val old = before.content.linkedBoardId
            if (old != null && old != i.content.linkedBoardId) reindexChildLink(old)
        }
        if (before != null && before.boardId != i.boardId && !i.deleted) retargetRefs(i)
        return i
    }

    /**
     * Stores the stacked positions ([Geometry.columnChildPositions]) of the cards of a live column, so reads and
     * exports report where they are drawn after the column moves, resizes or its cards change. Derived values
     * (like the links index): updated in place without a version bump or change record, so moving a column never
     * turns the undo of an earlier batch that added its cards into a conflict.
     */
    internal fun layoutColumn(columnId: String) {
        val column = store.item(columnId) ?: return
        if (column.kind != ItemKind.COLUMN) return
        val children = store.columnChildren(columnId)
        for (p in Geometry.columnChildPositions(column, children)) {
            val child = children.firstOrNull { it.id == p.id } ?: continue
            if (child.x == p.x && child.y == p.y) continue
            db.run("UPDATE items SET x = ?, y = ? WHERE id = ?", p.x, p.y, child.id)
        }
    }

    /**
     * Re-places a column this write auto-placed once its cards make it overlap other cards: auto placement sized it
     * by its height when it was created (empty = 120), and the cards added to it since grow it downward. It keeps
     * its slot while it still fits; a column moved explicitly in this write is left alone. Mirrors Swift.
     */
    internal fun reflowAutoPlacedColumn(columnId: String) {
        val placed = autoPlacedColumns[columnId] ?: return
        val column = store.item(columnId)
        if (column == null || column.kind != ItemKind.COLUMN || column.parentItemId != null ||
            column.x != placed.x || column.y != placed.y
        ) {
            autoPlacedColumns.remove(columnId)
            return
        }
        val h = Geometry.columnHeight(column, store.columnChildren(column.id))
        val occupied = Geometry.frames(store.items(column.boardId)).filterKeys { it != column.id }.values.toList()
        if (Geometry.overlaps(Rect(column.x, column.y, column.w, h), occupied) == null) return
        var placement = placed.placement
        if (placement is Placement.Near && store.item(placement.itemId)?.boardId != column.boardId) placement = Placement.Auto
        val pos = position(column.w, h, column.boardId, placement, setOf(column.id))
        autoPlacedColumns[columnId] = AutoPlacedColumn(placed.placement, pos.x, pos.y)
        commit(column.copy(x = pos.x, y = pos.y), column)
    }

    /** Ref cards pointing at a card that changed board follow it (maintenance write). */
    private fun retargetRefs(card: Item) {
        val refs = db.query(
            "SELECT $ITEM_COLUMNS FROM items WHERE deleted = 0 AND kind = 'ref'\n  AND json_extract(content, '$.linkedItemId') = ?", card.id,
        ).map(::itemFromRow)
        for (ref in refs) {
            if (ref.content.linkedBoardId == card.boardId) continue
            val n = ref.copy(content = ref.content.copy(linkedBoardId = card.boardId))
            maintenance { commit(n, ref) }
        }
    }

    internal fun commit(new: Connection, before: Connection?): Connection {
        checkWritable(new.boardId)
        val connection = new.copy(points = ConnectionPoint.normalized(new.points))
        if (before != null) {
            val cmp = connection.copy(version = before.version, updatedAt = before.updatedAt, updatedBy = before.updatedBy)
            if (cmp == before) return before
        }
        val c = connection.copy(version = (before?.version ?: 0) + 1, updatedAt = LienzoClock.now(), updatedBy = actor)
        db.run(
            """
            INSERT INTO connections ($CONNECTION_COLUMNS) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET board_id = excluded.board_id, from_id = excluded.from_id, to_id = excluded.to_id,
              label = excluded.label, color = excluded.color, style = excluded.style, shape = excluded.shape,
              points = excluded.points, created_at = excluded.created_at,
              updated_at = excluded.updated_at, updated_by = excluded.updated_by, version = excluded.version,
              deleted = excluded.deleted
            """.trimIndent(),
            c.id, c.boardId, c.fromId, c.toId, c.label, c.color?.raw, c.style?.raw, c.shape?.raw,
            c.points?.let { Json.encode(toJsonValue(it)!!) }, c.createdAt, c.updatedAt, c.updatedBy, c.version, c.deleted,
        )
        record(EntityType.CONNECTION, c.id, c.boardId, op(before?.deleted, c.deleted), before, c)
        touchedBoards.add(c.boardId)
        syncDirtyBoards.add(c.boardId)
        before?.boardId?.let { syncDirtyBoards.add(it) }
        reindexConnections(c.fromId)
        if (before != null && before.fromId != c.fromId) reindexConnections(before.fromId)
        return c
    }

    internal fun setStatus(status: BatchStatus, batchId: String) {
        db.run("UPDATE batches SET status = ? WHERE id = ?", status.raw, batchId)
        modifiedOtherRows = true
        // Accepting (or discarding) a pending batch changes the approved state sync exports for its boards.
        for (row in db.query(
            "SELECT board_id AS b FROM changes WHERE batch_id = ? AND board_id IS NOT NULL\n" +
                "UNION SELECT json_extract(\"before\", '$.boardId') FROM changes WHERE batch_id = ? AND entity != 'board'",
            batchId, batchId,
        )) {
            row.string("b")?.let { syncDirtyBoards.add(it) }
        }
    }

    /**
     * Records this write's dirty boards under one new generation (`sync_generation`), only while sync tracking is
     * enabled: stores that never enable sync keep the v2 tables empty.
     */
    private fun recordSyncDirty() {
        if (syncDirtyBoards.isEmpty()) return
        try {
            if (!tracksSyncChanges) return
            if (db.scalarInt("SELECT enabled FROM sync_tracking WHERE id = 1") == 0) return
            db.run("UPDATE sync_generation SET generation = generation + 1 WHERE id = 1")
            val generation = db.queryOne("SELECT generation FROM sync_generation WHERE id = 1")?.long("generation") ?: 0L
            for (board in syncDirtyBoards) {
                db.run(
                    "INSERT INTO sync_dirty (board_id, generation) VALUES (?, ?)\n" +
                        "ON CONFLICT(board_id) DO UPDATE SET generation = excluded.generation",
                    board, generation,
                )
            }
        } finally {
            syncDirtyBoards.clear()
        }
    }

    internal fun finish() {
        refreshWikiLinks()
        recordTrash()
        recordSyncDirty()
        if (changeCount == 0) return
        val status = if (pendingByPermission) BatchStatus.PENDING else BatchStatus.APPLIED
        continuedBatch?.let { continued ->
            var b = continued
            if (status == BatchStatus.PENDING && continued.status == BatchStatus.APPLIED) {
                db.run("UPDATE batches SET status = ? WHERE id = ?", BatchStatus.PENDING.raw, continued.id)
                b = continued.copy(status = BatchStatus.PENDING)
            }
            storedBatch = b
            return
        }
        val batch = Batch(batchId, actor, intent, status, LienzoClock.now(), undoOf)
        db.run(
            "INSERT INTO batches (id, actor, intent, status, created_at, undo_of) VALUES (?, ?, ?, ?, ?, ?)",
            batch.id, batch.actor, batch.intent, batch.status.raw, batch.createdAt, batch.undoOf,
        )
        storedBatch = batch
    }

    // MARK: - Indexing (links + FTS)

    internal fun cardsLinking(boardId: String): List<Item> = db.query(
        "SELECT $ITEM_COLUMNS FROM items WHERE deleted = 0 AND kind IN ('board', 'ref')\n  AND json_extract(content, '$.linkedBoardId') = ?",
        boardId,
    ).map(::itemFromRow)

    internal fun reindex(b: Board) {
        reindexChildLink(b.id)
        db.run("DELETE FROM boards_fts WHERE board_id = ?", b.id)
        if (!b.deleted) db.run("INSERT INTO boards_fts (board_id, title) VALUES (?, ?)", b.id, b.title)
    }

    internal fun reindexChildLink(boardId: String) {
        db.run("DELETE FROM links WHERE kind = 'child' AND target_board_id = ?", boardId)
        val b = store.board(boardId) ?: return
        val parent = b.parentId ?: return
        if (store.board(parent) == null) return
        val card = db.queryOne(
            "SELECT id FROM items WHERE board_id = ? AND kind = 'board' AND deleted = 0\n  AND json_extract(content, '$.linkedBoardId') = ? ORDER BY created_at LIMIT 1",
            parent, boardId,
        )?.string("id")
        insert(Link(parent, card, boardId, null, LinkKind.CHILD))
    }

    private fun insert(l: Link) {
        db.run(
            "INSERT INTO links (source_board_id, source_item_id, target_board_id, target_item_id, kind) VALUES (?, ?, ?, ?, ?)",
            l.sourceBoardId, l.sourceItemId, l.targetBoardId, l.targetItemId, l.kind.raw,
        )
    }

    internal fun reindex(i: Item, previousTitle: String?) {
        reindexLinks(i)
        reindexSearch(i)
        if (i.kind == ItemKind.BOARD) i.content.linkedBoardId?.let { reindexChildLink(it) }
        if (i.deleted) db.run("DELETE FROM links WHERE kind = 'connection' AND source_item_id = ?", i.id)
    }

    internal fun reindexLinks(i: Item) {
        // Boards the note links to now: tie-breakers so an existing link keeps resolving when another
        // board with the same title appears (see `LienzoStore.resolveWikiBoard`).
        val previousTargets = if (i.kind == ItemKind.NOTE) store.currentWikiTargetBoards(i.id) else emptySet()
        db.run("DELETE FROM links WHERE source_item_id = ? AND kind IN ('ref', 'wiki')", i.id)
        if (i.deleted) return
        when (i.kind) {
            ItemKind.REF -> i.content.linkedBoardId?.let { target ->
                insert(Link(i.boardId, i.id, target, i.content.linkedItemId, LinkKind.REF))
            }
            ItemKind.NOTE -> for (l in wikiTargets(i, previousTargets)) insert(l)
            else -> {}
        }
    }

    internal fun wikiTargets(note: Item, preferredBoardIds: Set<String> = emptySet()): List<Link> {
        val text = note.content.text ?: ""
        val seen = HashSet<String>()
        val result = ArrayList<Link>()
        fun add(board: String, item: String?) {
            if (!seen.add(board + "#" + (item ?: ""))) return
            result.add(Link(note.boardId, note.id, board, item, LinkKind.WIKI))
        }
        for (w in MarkdownText.wikiLinks(text)) {
            val r = store.resolveWikiLink(w.board, w.card, note.boardId, preferredBoardIds)
            if (r is WikiLinkResolution.Resolved) add(r.boardId, r.itemId)
        }
        for (d in MarkdownText.deepLinks(text)) {
            if (store.board(d.boardId) == null) continue
            if (d.itemId != null) {
                val it = store.item(d.itemId)
                if (it == null || it.boardId != d.boardId) continue
            }
            add(d.boardId, d.itemId)
        }
        return result
    }

    internal fun reindexSearch(i: Item) {
        db.run("DELETE FROM items_fts WHERE item_id = ?", i.id)
        if (i.deleted) return
        val title = store.displayTitle(i)
        val body = ArrayList<String>()
        when (i.kind) {
            ItemKind.NOTE -> body.add(i.content.text ?: "")
            ItemKind.LINK, ItemKind.VIDEO -> listOfNotNull(i.content.url, i.content.summary, i.content.siteName).forEach { body.add(it) }
            ItemKind.IMAGE -> i.content.assetId?.let { store.asset(it)?.originalName }?.let { body.add(it) }
            ItemKind.COLUMN, ItemKind.BOARD, ItemKind.REF -> {}
        }
        db.run(
            "INSERT INTO items_fts (item_id, board_id, kind, title, body) VALUES (?, ?, ?, ?, ?)",
            i.id, i.boardId, i.kind.raw, title, body.joinToString("\n"),
        )
    }

    internal fun reindexConnections(itemId: String) {
        db.run("DELETE FROM links WHERE kind = 'connection' AND source_item_id = ?", itemId)
        for (row in db.query("SELECT board_id, to_id FROM connections WHERE from_id = ? AND deleted = 0", itemId)) {
            val b = row.string("board_id") ?: continue
            val to = row.string("to_id") ?: continue
            insert(Link(b, itemId, b, to, LinkKind.CONNECTION))
        }
    }

    /** Re-resolves wiki/deep links of notes that may mention a board/card changed in this write. */
    private fun refreshWikiLinks() {
        if (!refreshAllWikiLinks && changedTitles.isEmpty() && changedIds.isEmpty()) return
        val all = refreshAllWikiLinks
        val titles = changedTitles.filter { it.isNotEmpty() }
        val ids = changedIds.toList()
        changedTitles.clear()
        changedIds.clear()
        refreshAllWikiLinks = false
        val notes = db.query(
            "SELECT $ITEM_COLUMNS FROM items WHERE kind = 'note' AND deleted = 0\n  AND (content LIKE '%[[%' OR content LIKE '%lienzo://%')",
        ).map(::itemFromRow)
        for (n in notes) {
            val raw = n.content.text ?: ""
            val text = titleKey(raw)
            if (all || titles.any { text.contains(it) } || ids.any { raw.contains(it) }) reindexLinks(n)
        }
    }

    // MARK: - Helpers

    internal fun nextZ(boardId: String): Int =
        db.scalarInt("SELECT COALESCE(MAX(z), 0) FROM items WHERE board_id = ? AND deleted = 0", boardId) + 1
}
