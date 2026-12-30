package dev.lienzo.core

/** An entity undo could not restore. */
data class UndoConflict(
    val entity: EntityType,
    val entityId: String,
    val expectedVersion: Int,
    val currentVersion: Int?,
    val currentUpdatedBy: String?,
    val reason: String,
) : JsonEncodable {
    override fun toJson() = jsonObject(
        "entity" to entity, "entityId" to entityId, "expectedVersion" to expectedVersion, "currentVersion" to currentVersion,
        "currentUpdatedBy" to currentUpdatedBy, "reason" to reason,
    )
}

/** Outcome of undoing (or discarding) a batch. */
data class UndoReport(
    val undoneBatchId: String,
    val undoBatchId: String?,
    val restored: List<EntityRef>,
    val conflicts: List<UndoConflict>,
    val cascaded: List<EntityRef>,
    var status: BatchStatus,
) : JsonEncodable {
    override fun toJson() = jsonObject(
        "undoneBatchId" to undoneBatchId, "undoBatchId" to undoBatchId, "restored" to restored, "conflicts" to conflicts,
        "cascaded" to cascaded, "status" to status,
    )
}

/** A batch with its changes, for activity feeds. */
data class BatchActivity(
    val batch: Batch,
    val changes: List<Change>,
    val boardIds: List<String>,
    val counts: Map<String, Int>,
    val firstSeq: Int,
    val lastSeq: Int,
) : JsonEncodable {
    override fun toJson() = jsonObject(
        "batch" to batch, "changes" to changes, "boardIds" to boardIds, "counts" to counts, "firstSeq" to firstSeq, "lastSeq" to lastSeq,
    )
}

private sealed class UndoStep {
    data class BoardStep(val current: Board, val target: Board?) : UndoStep()
    data class ItemStep(val current: Item, val target: Item?) : UndoStep()
    data class ConnectionStep(val current: Connection, val target: Connection?) : UndoStep()
    data class FolderStep(val current: Folder, val target: Folder?) : UndoStep()

    val key: EntityRef
        get() = when (this) {
            is BoardStep -> EntityRef(EntityType.BOARD, current.id)
            is ItemStep -> EntityRef(EntityType.ITEM, current.id)
            is ConnectionStep -> EntityRef(EntityType.CONNECTION, current.id)
            is FolderStep -> EntityRef(EntityType.FOLDER, current.id)
        }

    val removes: Boolean
        get() = when (this) {
            is BoardStep -> target == null || target.deleted
            is ItemStep -> target == null || target.deleted
            is ConnectionStep -> target == null || target.deleted
            is FolderStep -> target == null || target.deleted
        }

    /** Folder id when this step removes a live folder. */
    val removesFolder: String? get() = if (this is FolderStep && !current.deleted && removes) current.id else null

    val removesBoard: String? get() = if (this is BoardStep && !current.deleted && removes) current.id else null
    val removesItem: String? get() = if (this is ItemStep && !current.deleted && removes) current.id else null

    /** Order within restores / removals (see `applyOrder`). */
    val phaseRank: Int
        get() = when (this) {
            is FolderStep -> if (removes) 4 else -1
            is BoardStep -> if (removes) 3 else 0
            is ItemStep -> if (removes) (if (current.kind == ItemKind.COLUMN) 2 else 1) else (if (current.kind == ItemKind.COLUMN) 1 else 2)
            is ConnectionStep -> if (removes) 0 else 3
        }
}

// MARK: - Reads

fun LienzoStore.batch(id: String): Batch? = db.queryOne("SELECT * FROM batches WHERE id = ?", id)?.let(::batchFromRow)

/** Batches, newest first. Filters: status, actor, board (batches with a change on it). */
fun LienzoStore.batches(status: BatchStatus? = null, actor: String? = null, boardId: String? = null, limit: Int = 50): List<Batch> {
    var sql = "SELECT * FROM batches WHERE 1 = 1"
    val args = ArrayList<Any?>()
    if (status != null) { sql += " AND status = ?"; args.add(status.raw) }
    if (actor != null) { sql += " AND actor = ?"; args.add(actor) }
    if (boardId != null) { sql += " AND id IN (SELECT batch_id FROM changes WHERE board_id = ?)"; args.add(boardId) }
    sql += " ORDER BY created_at DESC, rowid DESC LIMIT ?"
    args.add(maxOf(1, limit))
    return db.queryList(sql, args).map(::batchFromRow)
}

fun LienzoStore.changesInBatch(batchId: String): List<Change> =
    db.query("SELECT * FROM changes WHERE batch_id = ? ORDER BY seq", batchId).map(::changeFromRow)

/** Change log after `since` (optionally only rows of one board). */
fun LienzoStore.changes(since: Int = 0, boardId: String? = null, limit: Int = 1000): List<Change> {
    if (boardId != null) {
        return db.query("SELECT * FROM changes WHERE seq > ? AND board_id = ? ORDER BY seq LIMIT ?", since, boardId, maxOf(1, limit)).map(::changeFromRow)
    }
    return db.query("SELECT * FROM changes WHERE seq > ? ORDER BY seq LIMIT ?", since, maxOf(1, limit)).map(::changeFromRow)
}

/** Batches with changes after `since`, most recent first. */
fun LienzoStore.activity(boardId: String? = null, since: Int = 0, limit: Int = 20): List<BatchActivity> = read {
    var sql = "SELECT batch_id, MAX(seq) AS last FROM changes WHERE seq > ?"
    val args = arrayListOf<Any?>(since)
    if (boardId != null) { sql += " AND board_id = ?"; args.add(boardId) }
    sql += " GROUP BY batch_id ORDER BY last DESC LIMIT ?"
    args.add(maxOf(1, limit))
    val result = ArrayList<BatchActivity>()
    for (row in db.queryList(sql, args)) {
        val id = row.string("batch_id") ?: continue
        val b = batch(id) ?: continue
        result.add(summarizeBatch(b, changesInBatch(id).filter { it.seq > since }))
    }
    result
}

/**
 * Most recent batch by an agent (optionally within the last `withinSeconds`). Same rule as [Actor.isAgent]: user and
 * synced (`sync:…`) batches are never agent presence.
 */
fun LienzoStore.lastAgentBatch(withinSeconds: Double? = null): Batch? {
    var sql = "SELECT * FROM batches WHERE actor != 'user' AND actor NOT LIKE 'user:%' AND actor NOT LIKE 'sync:%'"
    val args = ArrayList<Any?>()
    if (withinSeconds != null) { sql += " AND created_at >= ?"; args.add(System.currentTimeMillis() / 1000.0 - withinSeconds) }
    sql += " ORDER BY created_at DESC, rowid DESC LIMIT 1"
    return db.queryList(sql, args).firstOrNull()?.let(::batchFromRow)
}

fun LienzoStore.batchActivity(batchId: String): BatchActivity {
    val b = batch(batchId) ?: throw LienzoException.notFound("batch", batchId)
    return summarizeBatch(b, changesInBatch(batchId))
}

internal fun summarizeBatch(b: Batch, changes: List<Change>): BatchActivity {
    val counts = LinkedHashMap<String, Int>()
    val boards = ArrayList<String>()
    for (c in changes) {
        val k = "${c.entity.raw}.${c.op.raw}"
        counts[k] = (counts[k] ?: 0) + 1
        for (id in c.affectedBoardIds.sorted()) if (id !in boards) boards.add(id)
    }
    return BatchActivity(b, changes, boards, counts, changes.firstOrNull()?.seq ?: 0, changes.lastOrNull()?.seq ?: 0)
}

// MARK: - Undo / accept / discard

/**
 * Undoes a batch: every entity it touched goes back to its state before the batch, unless it was modified
 * later (version conflict), it would remove a board that holds later work, or its container is gone.
 * Undoing a `pending` batch needs no confirmation (the undo batch is stored as `applied`).
 */
fun Writer.undoBatch(batchId: String): UndoReport {
    val target = store.batch(batchId) ?: throw LienzoException.notFound("batch", batchId)
    if (target.status != BatchStatus.APPLIED && target.status != BatchStatus.PENDING) {
        throw LienzoException.invalid("batch $batchId is already ${target.status.raw}")
    }
    if (target.id == this.batchId) throw LienzoException.invalid("a batch cannot undo itself")
    if (target.status == BatchStatus.PENDING) return revertingPending { undo(target) }
    return undo(target)
}

private fun <T> decodeOrNull(v: JsonValue?, f: (JsonValue) -> T): T? = v?.let { runCatching { f(it) }.getOrNull() }

private fun Writer.undo(target: Batch): UndoReport {
    undoOf = target.id
    val changes = store.changesInBatch(target.id)
    // Collapse per entity: earliest `before`, latest `after`.
    val order = ArrayList<EntityRef>()
    val first = HashMap<EntityRef, Change>()
    val last = HashMap<EntityRef, Change>()
    for (c in changes) {
        val key = EntityRef(c.entity, c.entityId)
        if (key !in first) { first[key] = c; order.add(key) }
        last[key] = c
    }
    // Restore in reverse order of each entity's last change.
    order.sortWith(compareByDescending { last[it]?.seq ?: 0 })

    // Pass 1: version conflicts; collect what each entity goes back to.
    val steps = ArrayList<UndoStep>()
    val conflicts = ArrayList<UndoConflict>()
    for (key in order) {
        val lastChange = last[key] ?: continue
        val firstChange = first[key] ?: continue
        val expected = lastChange.afterVersion ?: 0
        val step: UndoStep?
        when (key.entity) {
            EntityType.BOARD -> {
                val current = store.board(key.id, includeDeleted = true)
                step = current?.let { UndoStep.BoardStep(it, decodeOrNull(firstChange.before, Board::fromJson)) }
                val c = conflict(key, expected, current?.version, current?.updatedBy)
                if (c != null && !UndoState.same(current, decodeOrNull(lastChange.after, Board::fromJson))) { conflicts.add(c); continue }
            }
            EntityType.ITEM -> {
                val current = store.item(key.id, includeDeleted = true)
                var snapshot = decodeOrNull(firstChange.before, Item::fromJson)
                var after = decodeOrNull(lastChange.after, Item::fromJson)
                // Link previews that landed late in a batch continued after other batches had touched the card
                // (`fillLinkPreview` continuing the creation while the user already moved it) are not later user
                // work: the state the batch left is its last other change plus those previews, and the state an
                // undo restores keeps the previews of other batches.
                val late = store.latePreviewFills(key.id)
                if (late.isNotEmpty()) {
                    val core = changes.lastOrNull { it.entity == EntityType.ITEM && it.entityId == key.id && it.seq !in late } ?: lastChange
                    after = decodeOrNull(core.after, Item::fromJson)
                    for ((seq, fill) in late.entries.sortedBy { it.key }) {
                        if (seq <= core.seq) continue
                        after = after?.let { PreviewFill.replay(fill, it) }
                        if (fill.batchId != target.id) snapshot = snapshot?.let { PreviewFill.replay(fill, it) }
                    }
                }
                step = current?.let { UndoStep.ItemStep(it, snapshot) }
                val c = conflict(key, expected, current?.version, current?.updatedBy)
                if (c != null && !UndoState.same(current, after)) { conflicts.add(c); continue }
            }
            EntityType.CONNECTION -> {
                val current = store.connection(key.id, includeDeleted = true)
                step = current?.let { UndoStep.ConnectionStep(it, decodeOrNull(firstChange.before, Connection::fromJson)) }
                val c = conflict(key, expected, current?.version, current?.updatedBy)
                if (c != null && !UndoState.same(current, decodeOrNull(lastChange.after, Connection::fromJson))) { conflicts.add(c); continue }
            }
            EntityType.FOLDER -> {
                val current = store.folder(key.id, includeDeleted = true)
                step = current?.let { UndoStep.FolderStep(it, decodeOrNull(firstChange.before, Folder::fromJson)) }
                val c = conflict(key, expected, current?.version, current?.updatedBy)
                if (c != null && !UndoState.same(current, decodeOrNull(lastChange.after, Folder::fromJson))) { conflicts.add(c); continue }
            }
        }
        step?.let { steps.add(it) }
    }

    // Pass 2: boards this undo would remove but that hold later work stay (with their board cards).
    val removedBoards = steps.mapNotNullTo(HashSet()) { it.removesBoard }
    val removedItems = steps.mapNotNullTo(HashSet()) { it.removesItem }
    // Live cards/boards this undo moves to another board/parent (they leave the board).
    val itemDestination = HashMap<String, String>()
    val boardParent = HashMap<String, String?>()
    for (step in steps) {
        if (step is UndoStep.ItemStep && step.target != null && !step.target.deleted) itemDestination[step.current.id] = step.target.boardId
        if (step is UndoStep.BoardStep && step.target != null && !step.target.deleted) boardParent[step.current.id] = step.target.parentId
    }
    val kept = HashMap<String, String>() // entity id -> reason
    var changed = true
    while (changed) {
        changed = false
        for (boardId in removedBoards.sorted()) {
            val liveItems = store.items(boardId).map { it.id }.filter { it !in removedItems && (itemDestination[it] ?: boardId) == boardId }
            val liveChildren = store.children(boardId).map { it.id }.filter {
                it !in removedBoards && (if (boardParent.containsKey(it)) boardParent[it] else boardId) == boardId
            }
            if (liveItems.isEmpty() && liveChildren.isEmpty()) continue
            removedBoards.remove(boardId)
            kept[boardId] = "the board holds ${liveItems.size} card(s) and ${liveChildren.size} board(s) added after the batch"
            for (step in steps) {
                if (step is UndoStep.ItemStep && step.current.kind == ItemKind.BOARD && step.current.content.linkedBoardId == boardId &&
                    step.current.id in removedItems
                ) {
                    removedItems.remove(step.current.id)
                    kept[step.current.id] = "its board is kept (it holds work added after the batch)"
                }
            }
            changed = true
        }
    }
    // Folders this undo would remove but that hold boards or folders staying in them stay too.
    val removedFolders = steps.mapNotNullTo(HashSet()) { it.removesFolder }
    val boardFolder = HashMap<String, String?>()
    val folderParent = HashMap<String, String?>()
    for (step in steps) {
        if (step is UndoStep.BoardStep && step.target != null && !step.target.deleted) {
            boardFolder[step.current.id] = if (step.target.parentId == null) step.target.folderId else null
        }
        if (step is UndoStep.FolderStep && step.target != null && !step.target.deleted) folderParent[step.current.id] = step.target.parentId
    }
    changed = true
    while (changed) {
        changed = false
        for (folderId in removedFolders.sorted()) {
            val liveBoards = store.boardsInFolder(folderId).map { it.id }.filter { id ->
                val dest = if (boardFolder.containsKey(id)) boardFolder[id] else folderId
                id !in removedBoards && dest == folderId
            }
            val liveFolders = store.childFolders(folderId).map { it.id }.filter { id ->
                val dest = if (folderParent.containsKey(id)) folderParent[id] else folderId
                id !in removedFolders && dest == folderId
            }
            if (liveBoards.isEmpty() && liveFolders.isEmpty()) continue
            removedFolders.remove(folderId)
            kept[folderId] = "the folder holds ${liveBoards.size} board(s) and ${liveFolders.size} folder(s) added after the batch"
            changed = true
        }
    }

    // Pass 3: apply, phase by phase (`applyOrder`). Every row is re-read right before it is written.
    val restored = ArrayList<EntityRef>()
    val cascaded = ArrayList<EntityRef>()
    for (step in applyOrder(steps)) {
        val key = step.key
        val expected = last[key]?.afterVersion ?: 0
        val keptReason = kept[key.id]
        if (keptReason != null) {
            conflicts.add(undoConflict(key, expected, keptReason))
            continue
        }
        when (step) {
            is UndoStep.BoardStep -> {
                val current = store.board(key.id, includeDeleted = true) ?: continue
                val snapshot = step.target
                if (snapshot != null && !snapshot.deleted) {
                    var n = snapshot.copy(version = current.version)
                    val p = n.parentId
                    if (p != null) {
                        val descendants = store.descendantIds(n.id)
                        if (p == n.id || p in descendants) {
                            conflicts.add(undoConflict(key, expected, "restoring the parent would create a cycle"))
                            continue
                        }
                        if (store.board(p) == null) {
                            conflicts.add(undoConflict(key, expected, "its parent board no longer exists"))
                            continue
                        }
                    }
                    // A folder that is gone leaves the board at the root.
                    val f = n.folderId
                    if (n.parentId == null && f != null && store.folder(f) == null) n = n.copy(folderId = null)
                    commit(n, current)
                } else if (!current.deleted) {
                    if (store.items(current.id).isNotEmpty() || store.children(current.id).isNotEmpty()) {
                        conflicts.add(undoConflict(key, expected, "the board holds work added after the batch"))
                        continue
                    }
                    val n = (snapshot?.copy(version = current.version) ?: current.copy())
                    n.deleted = true
                    commit(n, current)
                }
            }
            is UndoStep.ItemStep -> {
                val current = store.item(key.id, includeDeleted = true) ?: continue
                val snapshot = step.target
                if (snapshot != null && !snapshot.deleted) {
                    val n = snapshot.copy(version = current.version)
                    if (store.board(n.boardId) == null) {
                        conflicts.add(undoConflict(key, expected, "its board no longer exists"))
                        continue
                    }
                    n.parentItemId?.let { col ->
                        val column = store.item(col)
                        if (column == null || column.boardId != n.boardId || column.kind != ItemKind.COLUMN) n.parentItemId = null
                    }
                    commit(n, current)
                } else if (!current.deleted) {
                    // Remove like a normal delete: connections made to it later go too, cards put in it are released.
                    val result = deleteItem(current, withBoard = false)
                    result.connections.filter { last[EntityRef(EntityType.CONNECTION, it)] == null }
                        .mapTo(cascaded) { EntityRef(EntityType.CONNECTION, it) }
                    if (snapshot != null) {
                        store.item(current.id, includeDeleted = true)?.let { before ->
                            // Also put back the other fields the batch changed (it only deleted/restored it).
                            commit(snapshot.copy(version = before.version, deleted = true), before)
                        }
                    }
                }
            }
            is UndoStep.FolderStep -> {
                val current = store.folder(key.id, includeDeleted = true) ?: continue
                val snapshot = step.target
                if (snapshot != null && !snapshot.deleted) {
                    val n = snapshot.copy(version = current.version)
                    val p = n.parentId
                    if (p != null) {
                        val inside = store.folderDescendantIds(n.id)
                        if (p == n.id || p in inside) {
                            conflicts.add(undoConflict(key, expected, "restoring the parent would create a cycle"))
                            continue
                        }
                        if (store.folder(p) == null) {
                            conflicts.add(undoConflict(key, expected, "its parent folder no longer exists"))
                            continue
                        }
                    }
                    commit(n, current)
                } else if (!current.deleted) {
                    if (store.boardsInFolder(current.id).isNotEmpty() || store.childFolders(current.id).isNotEmpty()) {
                        conflicts.add(undoConflict(key, expected, "the folder holds work added after the batch"))
                        continue
                    }
                    val n = (snapshot?.copy(version = current.version) ?: current.copy())
                    n.deleted = true
                    commit(n, current)
                }
            }
            is UndoStep.ConnectionStep -> {
                val current = store.connection(key.id, includeDeleted = true) ?: continue
                val snapshot = step.target
                if (snapshot != null && !snapshot.deleted) {
                    val n = snapshot.copy(version = current.version)
                    val from = store.item(n.fromId)
                    val to = store.item(n.toId)
                    if (from == null || to == null || from.boardId != n.boardId || to.boardId != n.boardId) {
                        conflicts.add(undoConflict(key, expected, "a connected card no longer exists on the board"))
                        continue
                    }
                    commit(n, current)
                } else if (!current.deleted) {
                    val n = snapshot?.copy(version = current.version) ?: current.copy()
                    n.deleted = true
                    commit(n, current)
                }
            }
        }
        restored.add(key)
    }
    val status = if (restored.isEmpty() && conflicts.isNotEmpty()) target.status else BatchStatus.UNDONE
    if (status != target.status) setStatus(status, target.id)
    if (intent == null) intent = "undo ${target.id}" + (target.intent?.let { ": $it" } ?: "")
    return UndoReport(target.id, if (recordedChangeCount > 0) batchId else null, restored, conflicts, cascaded, status)
}

/**
 * Order in which undo applies its steps: first everything that comes back or changes (boards parents-first,
 * then columns, cards and connections), then everything that goes away (connections, cards, columns, then
 * boards children-first). Ties keep the reverse-seq order of `steps`.
 */
private fun applyOrder(steps: List<UndoStep>): List<UndoStep> {
    val parentOf = HashMap<String, String>()
    val folderParentOf = HashMap<String, String>()
    for (step in steps) {
        if (step is UndoStep.BoardStep) {
            val p = if (step.removes) step.current.parentId else step.target?.parentId
            if (p != null) parentOf[step.current.id] = p
        }
        if (step is UndoStep.FolderStep) {
            val p = if (step.removes) step.current.parentId else step.target?.parentId
            if (p != null) folderParentOf[step.current.id] = p
        }
    }
    fun depth(id: String, parents: Map<String, String>): Int {
        var d = 0
        var node = id
        val seen = hashSetOf(id)
        while (true) {
            val p = parents[node] ?: break
            if (!seen.add(p)) break
            d++
            node = p
        }
        return d
    }
    data class Keyed(val step: UndoStep, val key: List<Int>)
    val keyed = steps.mapIndexed { index, step ->
        var boardDepth = 0
        if (step is UndoStep.BoardStep) boardDepth = if (step.removes) -depth(step.current.id, parentOf) else depth(step.current.id, parentOf)
        if (step is UndoStep.FolderStep) {
            boardDepth = if (step.removes) -depth(step.current.id, folderParentOf) else depth(step.current.id, folderParentOf)
        }
        Keyed(step, listOf(if (step.removes) 1 else 0, step.phaseRank, boardDepth, index))
    }
    return keyed.sortedWith { a, b ->
        var r = 0
        for (k in a.key.indices) {
            r = a.key[k].compareTo(b.key[k])
            if (r != 0) break
        }
        r
    }.map { it.step }
}

private fun Writer.undoConflict(key: EntityRef, expected: Int, reason: String): UndoConflict {
    val row: Pair<Int, String?>? = when (key.entity) {
        EntityType.BOARD -> store.board(key.id, includeDeleted = true)?.let { Pair(it.version, it.updatedBy) }
        EntityType.ITEM -> store.item(key.id, includeDeleted = true)?.let { Pair(it.version, it.updatedBy) }
        EntityType.CONNECTION -> store.connection(key.id, includeDeleted = true)?.let { Pair(it.version, it.updatedBy) }
        EntityType.FOLDER -> store.folder(key.id, includeDeleted = true)?.let { Pair(it.version, it.updatedBy) }
    }
    return UndoConflict(key.entity, key.id, expected, row?.first, row?.second, reason)
}

/** Version conflict: the entity is gone, or its version is higher than the one the batch left.
 *  Pass 1 ignores it when [UndoState.same] says the current row is the state the batch left. */
private fun conflict(key: EntityRef, expected: Int, currentVersion: Int?, by: String?): UndoConflict? {
    if (currentVersion == null) return UndoConflict(key.entity, key.id, expected, null, null, "entity no longer exists")
    if (currentVersion > expected) {
        return UndoConflict(key.entity, key.id, expected, currentVersion, by, "modified after the batch by ${by ?: "unknown"}")
    }
    return null
}

/** Accepts a `pending` batch (only the user can). */
fun Writer.acceptBatch(batchId: String): Batch {
    val b = store.batch(batchId) ?: throw LienzoException.notFound("batch", batchId)
    if (isAgent) {
        throw LienzoException(
            LienzoErrorCode.READONLY, "only the user can accept pending batches",
            hint = "ask the user to accept it in the Lienzo app (activity panel)",
        )
    }
    if (b.status != BatchStatus.PENDING) throw LienzoException.invalid("batch $batchId is ${b.status.raw}, not pending")
    setStatus(BatchStatus.APPLIED, b.id)
    return b.copy(status = BatchStatus.APPLIED)
}

/** Discards a `pending` batch: undoes it and marks it `discarded`. */
fun Writer.discardBatch(batchId: String): UndoReport {
    val b = store.batch(batchId) ?: throw LienzoException.notFound("batch", batchId)
    if (b.status != BatchStatus.PENDING) throw LienzoException.invalid("batch $batchId is ${b.status.raw}, not pending")
    if (intent == null) intent = "discard ${b.id}" + (b.intent?.let { ": $it" } ?: "")
    val report = undoBatch(batchId)
    setStatus(BatchStatus.DISCARDED, b.id)
    report.status = BatchStatus.DISCARDED
    return report
}

/**
 * Compares a current row with the row a batch left (its last `after`), ignoring bookkeeping
 * (`version`, `updatedAt`, `updatedBy`, `createdAt`). Later changes that were all reverted since
 * (their batches undone) bump the version but leave this state, so undoing the earlier batch is no
 * conflict. Cards inside a column also ignore x/y: the column stacks them (`layoutColumn`) without
 * recording a change. Mirrors Swift `UndoState`.
 */
internal object UndoState {
    fun same(current: Board?, after: Board?): Boolean {
        if (current == null || after == null) return false
        return after.copy(version = current.version, updatedAt = current.updatedAt, updatedBy = current.updatedBy,
            createdAt = current.createdAt) == current
    }

    fun same(current: Item?, after: Item?): Boolean {
        if (current == null || after == null) return false
        var a = after.copy(version = current.version, updatedAt = current.updatedAt, updatedBy = current.updatedBy,
            createdAt = current.createdAt)
        if (a.parentItemId != null && a.parentItemId == current.parentItemId && !a.deleted) a = a.copy(x = current.x, y = current.y)
        return a == current
    }

    fun same(current: Connection?, after: Connection?): Boolean {
        if (current == null || after == null) return false
        return after.copy(version = current.version, updatedAt = current.updatedAt, updatedBy = current.updatedBy,
            createdAt = current.createdAt) == current
    }

    fun same(current: Folder?, after: Folder?): Boolean {
        if (current == null || after == null) return false
        return after.copy(version = current.version, updatedAt = current.updatedAt, updatedBy = current.updatedBy,
            createdAt = current.createdAt) == current
    }
}

/**
 * A link preview written late into a batch: [fillLinkPreview] continuing the card's creation (or its redo) after
 * another batch had already changed the card (the user moved it while the preview loaded). Undo treats it as part of
 * the card's state, not as a later edit. Mirrors Swift `PreviewFill`.
 */
internal class PreviewFill(val batchId: String, val before: Item, val after: Item) {
    companion object {
        /**
         * [b] with the fields a preview writes ([Writer.applyLinkPreview]: kind, width and the preview fields of the
         * content) taken from [a]; with [reference], only the fields where [a] differs from it.
         */
        fun copyPreviewFields(a: Item, b: Item, reference: Item? = null): Item {
            fun <T> take(get: (Item) -> T, current: T): T = if (reference != null && get(reference) == get(a)) current else get(a)
            val out = b.copy()
            out.kind = take({ it.kind }, b.kind)
            out.w = take({ it.w }, b.w)
            val c = b.content
            out.content = c.copy(
                title = take({ it.content.title }, c.title),
                summary = take({ it.content.summary }, c.summary),
                siteName = take({ it.content.siteName }, c.siteName),
                imageURL = take({ it.content.imageURL }, c.imageURL),
                imageAssetId = take({ it.content.imageAssetId }, c.imageAssetId),
                iconAssetId = take({ it.content.iconAssetId }, c.iconAssetId),
                contentType = take({ it.content.contentType }, c.contentType),
                channel = take({ it.content.channel }, c.channel),
                videoId = take({ it.content.videoId }, c.videoId),
            )
            return out
        }

        /** True when [before] → [after] changed nothing but preview fields (and bookkeeping). */
        fun isPreviewOnly(before: Item, after: Item): Boolean {
            val b = copyPreviewFields(after, before)
            b.version = after.version; b.updatedAt = after.updatedAt; b.updatedBy = after.updatedBy; b.createdAt = after.createdAt
            return b == after
        }

        /** [item] with the fields [fill] changed set to the values it wrote. */
        fun replay(fill: PreviewFill, item: Item): Item = copyPreviewFields(fill.after, item, fill.before)
    }
}

/**
 * Late preview fills of a card, by seq: updates that change only preview fields, recorded into a batch that had an
 * earlier change on the card with a change of another batch in between, whose batch is still applied or pending.
 */
internal fun LienzoStore.latePreviewFills(itemId: String): Map<Int, PreviewFill> {
    val all = db.query("SELECT * FROM changes WHERE entity = 'item' AND entity_id = ? ORDER BY seq", itemId).map(::changeFromRow)
    val lastIndex = HashMap<String, Int>()
    val fills = HashMap<Int, PreviewFill>()
    val live = HashMap<String, Boolean>()
    for ((i, c) in all.withIndex()) {
        val previous = lastIndex[c.batchId]
        lastIndex[c.batchId] = i
        if (c.op != ChangeOp.UPDATE || previous == null || i <= previous + 1) continue
        val b = decodeOrNull(c.before, Item::fromJson) ?: continue
        val a = decodeOrNull(c.after, Item::fromJson) ?: continue
        if (!PreviewFill.isPreviewOnly(b, a)) continue
        val isLive = live.getOrPut(c.batchId) {
            val status = batch(c.batchId)?.status
            status == BatchStatus.APPLIED || status == BatchStatus.PENDING
        }
        if (isLive) fills[c.seq] = PreviewFill(c.batchId, b, a)
    }
    return fills
}
