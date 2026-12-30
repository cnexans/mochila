import Foundation

/// Mutation API, available only inside `LienzoStore.write { writer in ... }`.
///
/// Every mutation goes through the writer so that it is versioned, recorded in the change log
/// (with before/after JSON snapshots), permission-checked, and reflected in the links index and
/// full-text search. All mutations of one `write` share a single batch and transaction.
/// Do not keep a reference to a writer after its `write` returns.
public final class Writer {
    /// The store this writer belongs to (all read methods are available and see uncommitted changes).
    public unowned let store: LienzoStore
    /// Actor recorded on every row/change.
    public let actor: String
    /// Id of the batch this write records into.
    public let batchId: String
    /// Intent text stored with the batch (may be changed during the write).
    public var intent: String?

    var db: SQLiteDatabase { store.db }
    let isAgent: Bool
    private(set) var changeCount = 0
    private(set) var touchedBoards: Set<String> = []
    private var pendingByPermission = false
    var undoOf: String?
    /// Set when non-entity rows (batch status) changed, so observers get notified.
    var modifiedOtherRows = false
    private(set) var storedBatch: Batch?
    private var permissionCache: [String: BoardPermission] = [:]
    private var changedTitles: Set<String> = []
    /// Ids of boards/cards created, deleted or moved in this write (deep links mentioning them are re-resolved).
    private var changedIds: Set<String> = []
    /// Set when a board was reparented: path-based wiki links (`[[/A/B]]`) of every note are re-resolved.
    private var refreshAllWikiLinks = false
    /// While > 0, derived bookkeeping writes (e.g. retargeting ref cards to a moved card) skip
    /// permission checks: they keep other boards consistent and are not content authored there.
    private var maintenanceDepth = 0
    /// While > 0, the writer is reverting a `pending` batch (undo/discard of unconfirmed agent work):
    /// those restores need no confirmation, so they do not make this batch `pending` themselves.
    private var revertingPendingDepth = 0
    /// Columns this write placed automatically (no explicit x/y), with their placement and the
    /// position it gave. Cards added to such a column in the same write grow it downward, so it is
    /// re-placed whenever it would overlap other cards (`reflowAutoPlacedColumn`).
    var autoPlacedColumns: [String: (placement: Placement, x: Double, y: Double)] = [:]

    /// Existing batch this write records into (`LienzoStore.write(continuing:)`).
    var continuedBatch: Batch?
    /// Boards (sync documents) whose synced rows this write changed: recorded in `sync_dirty` by `finish` while
    /// sync tracking is on. Column-child x/y (`layoutColumn`) and the derived indexes never add to it.
    var syncDirtyBoards: Set<String> = []
    /// False for a sync apply (`LienzoSync`): everything it writes is the received revision or implied by it (a child
    /// adopted or released by its parent's ownership cards, the parent card a received board deletion removes), never
    /// a local edit, so this write marks no board dirty. Marks already present stay, so concurrent local work is still
    /// captured. A tracked implied write would become a local revision at the engine's pre-apply generation recheck
    /// and hold the next plan of the same round as STALE_BASE (a board move left in conflict for good).
    public var tracksSyncChanges = true
    /// Entities this write soft-deleted, in order: `finish` groups them into trash entries (`recordTrash`).
    var deletedInWrite: [(entity: EntityType, id: String)] = []
    /// While > 0, deletions are bookkeeping, not the user's (the board card a board move takes off its old parent):
    /// they never reach the trash.
    var untrashedDepth = 0

    init(store: LienzoStore, actor: String, intent: String?, continuing batchId: String? = nil) {
        self.store = store
        self.actor = actor
        self.intent = intent
        self.batchId = batchId ?? IDGenerator.make()
        self.isAgent = Actor.isAgent(actor)
    }

    /// True when this write will be stored as `pending` (agent touching a `confirm` board).
    public var isPending: Bool { pendingByPermission }

    /// Number of changes recorded so far in this write.
    public var recordedChangeCount: Int { changeCount }

    var didModify: Bool { changeCount > 0 || modifiedOtherRows }

    // MARK: - Permissions

    func permission(of boardId: String) throws -> BoardPermission {
        if let p = permissionCache[boardId] { return p }
        let p = try store.board(boardId, includeDeleted: true)?.permission ?? .free
        permissionCache[boardId] = p
        return p
    }

    /// Throws `readonly` when an agent writes to a read-only board; marks the batch pending for
    /// `confirm` boards. User actors are never blocked.
    func checkWritable(_ boardId: String) throws {
        guard isAgent, maintenanceDepth == 0 else { return }
        switch try permission(of: boardId) {
        case .free: break
        case .confirm: if revertingPendingDepth == 0 { pendingByPermission = true }
        case .readonly:
            let title = try store.board(boardId, includeDeleted: true)?.title ?? boardId
            throw LienzoError(.readonly, "board '\(title)' (\(boardId)) is read-only for agents",
                              hint: "ask the user to change it in the Lienzo app (Actividad ▸ Permisos)")
        }
    }

    /// Agents may only make a live board stricter (free → confirm → readonly). Every board write checks
    /// it, not only `setPermission`: an agent undoing (or discarding) a batch that made the board stricter
    /// would otherwise switch the user's confirmation off. Throws `readonly`.
    func checkPermissionChange(from before: Board, to new: Board) throws {
        guard isAgent, maintenanceDepth == 0, !before.deleted, !new.deleted,
              new.permission.strictness < before.permission.strictness else { return }
        throw LienzoError(.readonly,
                          "only the user can relax the permission of board '\(before.title)' (\(before.permission.rawValue) → \(new.permission.rawValue))",
                          hint: "ask the user to change it in the Lienzo app (Actividad ▸ Permisos)")
    }

    /// Runs derived bookkeeping writes without permission checks (see `maintenanceDepth`).
    func maintenance<T>(_ body: () throws -> T) rethrows -> T {
        maintenanceDepth += 1
        defer { maintenanceDepth -= 1 }
        return try body()
    }

    /// Runs the restores of an undo/discard of a `pending` batch: on `confirm` boards they do not mark
    /// this batch pending (reverting unconfirmed work needs no confirmation; readonly still applies).
    func revertingPending<T>(_ body: () throws -> T) rethrows -> T {
        revertingPendingDepth += 1
        defer { revertingPendingDepth -= 1 }
        return try body()
    }

    // MARK: - Commit primitives

    private func op(beforeDeleted: Bool?, afterDeleted: Bool) -> ChangeOp {
        guard let beforeDeleted else { return .create }
        if !beforeDeleted && afterDeleted { return .delete }
        if beforeDeleted && !afterDeleted { return .create }
        return .update
    }

    private func record<T: Encodable>(entity: EntityType, id: String, boardId: String?, op: ChangeOp,
                                      before: T?, after: T) throws {
        let enc = LienzoJSON.encoder
        let beforeJSON = try before.map { String(decoding: try enc.encode($0), as: UTF8.self) }
        let afterJSON = String(decoding: try enc.encode(after), as: UTF8.self)
        try db.run("""
            INSERT INTO changes (batch_id, board_id, entity, entity_id, op, actor, "before", "after", at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [batchId, boardId, entity.rawValue, id, op.rawValue, actor, beforeJSON, afterJSON, Date()])
        changeCount += 1
        // Undo and discard of pending work revert creations: those are not user deletions and never reach the trash.
        if op == .delete, undoOf == nil, revertingPendingDepth == 0, untrashedDepth == 0 { deletedInWrite.append((entity, id)) }
    }

    /// Writes a board row (insert or update), bumping version and recording the change.
    /// `before` must be the current row (nil for a new board). Returns the stored board.
    @discardableResult
    func commit(board new: Board, before: Board?) throws -> Board {
        var new = new
        // A board inside another board is never in a folder (Board.folderId).
        if new.parentId != nil { new.folderId = nil }
        if let before {
            try checkWritable(before.id)
            try checkPermissionChange(from: before, to: new)
            var cmp = new
            cmp.version = before.version; cmp.updatedAt = before.updatedAt; cmp.updatedBy = before.updatedBy
            if cmp == before { return before }
        }
        var b = new
        b.version = (before?.version ?? 0) + 1
        b.updatedAt = Date()
        b.updatedBy = actor
        try db.run("""
            INSERT INTO boards (\(boardColumns)) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET title = excluded.title, parent_id = excluded.parent_id,
              permission = excluded.permission, created_at = excluded.created_at, updated_at = excluded.updated_at,
              updated_by = excluded.updated_by, version = excluded.version, deleted = excluded.deleted,
              folder_id = excluded.folder_id
            """, [b.id, b.title, b.parentId, b.permission.rawValue, b.createdAt, b.updatedAt, b.updatedBy, b.version, b.deleted,
                  b.folderId])
        try record(entity: .board, id: b.id, boardId: b.id,
                   op: op(beforeDeleted: before?.deleted, afterDeleted: b.deleted), before: before, after: b)
        permissionCache[b.id] = b.permission
        touchedBoards.insert(b.id)
        // The folder is local organization (not in sync documents): a change of folder alone marks nothing dirty.
        var synced = b; synced.folderId = before?.folderId
        synced.version = before?.version ?? 0; synced.updatedAt = before?.updatedAt ?? b.updatedAt
        synced.updatedBy = before?.updatedBy ?? b.updatedBy
        if synced != before { syncDirtyBoards.insert(b.id) }
        if let p = b.parentId { touchedBoards.insert(p) }
        if let p = before?.parentId { touchedBoards.insert(p) }
        if before == nil || before?.title != b.title || before?.deleted != b.deleted {
            if let t = before?.title { changedTitles.insert(t.lowercased()) }
            changedTitles.insert(b.title.lowercased())
            changedIds.insert(b.id)
        }
        if let before, before.parentId != b.parentId { refreshAllWikiLinks = true }
        try reindex(board: b)
        if before?.title != b.title || before?.deleted != b.deleted {
            // Board/ref cards display the target board title.
            for card in try cardsLinking(boardId: b.id) { try reindexSearch(item: card) }
        }
        return b
    }

    /// Writes a folder row (insert or update), bumping version and recording the change (entity `folder`, no board).
    /// `before` must be the current row (nil for a new folder). Folders have no permission: any actor may write them.
    @discardableResult
    func commit(folder new: Folder, before: Folder?) throws -> Folder {
        if let before {
            var cmp = new
            cmp.version = before.version; cmp.updatedAt = before.updatedAt; cmp.updatedBy = before.updatedBy
            if cmp == before { return before }
        }
        var f = new
        f.version = (before?.version ?? 0) + 1
        f.updatedAt = Date()
        f.updatedBy = actor
        try db.run("""
            INSERT INTO folders (\(folderColumns)) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET title = excluded.title, parent_id = excluded.parent_id,
              created_at = excluded.created_at, updated_at = excluded.updated_at, updated_by = excluded.updated_by,
              version = excluded.version, deleted = excluded.deleted
            """, [f.id, f.title, f.parentId, f.createdAt, f.updatedAt, f.updatedBy, f.version, f.deleted])
        try record(entity: .folder, id: f.id, boardId: nil,
                   op: op(beforeDeleted: before?.deleted, afterDeleted: f.deleted), before: before, after: f)
        return f
    }

    /// Writes an item row, bumping version and recording the change. `before` = current row.
    @discardableResult
    func commit(item new: Item, before: Item?) throws -> Item {
        try checkWritable(new.boardId)
        if let before {
            if before.boardId != new.boardId { try checkWritable(before.boardId) }
            var cmp = new
            cmp.version = before.version; cmp.updatedAt = before.updatedAt; cmp.updatedBy = before.updatedBy
            if cmp == before { return before }
        }
        var i = new
        i.version = (before?.version ?? 0) + 1
        i.updatedAt = Date()
        i.updatedBy = actor
        let content = String(decoding: try LienzoJSON.encoder.encode(i.content), as: UTF8.self)
        try db.run("""
            INSERT INTO items (\(itemColumns)) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET board_id = excluded.board_id, kind = excluded.kind, x = excluded.x,
              y = excluded.y, w = excluded.w, h = excluded.h, z = excluded.z, color = excluded.color,
              parent_item_id = excluded.parent_item_id, sort_index = excluded.sort_index, content = excluded.content,
              created_at = excluded.created_at, updated_at = excluded.updated_at, updated_by = excluded.updated_by,
              version = excluded.version, deleted = excluded.deleted
            """, [i.id, i.boardId, i.kind.rawValue, i.x, i.y, i.w, i.h, i.z, i.color?.rawValue, i.parentItemId,
                  i.sortIndex, content, i.createdAt, i.updatedAt, i.updatedBy, i.version, i.deleted])
        // Cards in a column sit where the column stacks them: keep their stored x/y in step (see `layoutColumn`).
        var columns: [String] = []
        if i.kind == .column { columns.append(i.id) }
        if let p = i.parentItemId { columns.append(p) }
        if let p = before?.parentItemId, p != i.parentItemId { columns.append(p) }
        for columnId in columns { try layoutColumn(columnId) }
        if let p = i.parentItemId, !i.deleted, autoPlacedColumns[p] != nil { try reflowAutoPlacedColumn(p) }
        if i.parentItemId != nil, !i.deleted, let row = try db.queryOne("SELECT x, y FROM items WHERE id = ?", [i.id]) {
            i.x = row.double("x") ?? i.x
            i.y = row.double("y") ?? i.y
        }
        try record(entity: .item, id: i.id, boardId: i.boardId,
                   op: op(beforeDeleted: before?.deleted, afterDeleted: i.deleted), before: before, after: i)
        touchedBoards.insert(i.boardId)
        if let b = before?.boardId { touchedBoards.insert(b) }
        syncDirtyBoards.insert(i.boardId)
        if let b = before?.boardId { syncDirtyBoards.insert(b) }
        let oldTitle = try before.map { try store.displayTitle(of: $0) }
        let newTitle = try store.displayTitle(of: i)
        if before == nil || oldTitle != newTitle || before?.deleted != i.deleted || before?.boardId != i.boardId {
            if let t = oldTitle { changedTitles.insert(t.lowercased()) }
            changedTitles.insert(newTitle.lowercased())
            changedIds.insert(i.id)
        }
        try reindex(item: i, previousTitle: oldTitle)
        if let oldTitle, oldTitle != newTitle {
            // Ref cards pointing at this card display its title.
            for ref in try db.query("SELECT \(itemColumns) FROM items WHERE deleted = 0 AND kind = 'ref' AND json_extract(content, '$.linkedItemId') = ?", [i.id]) {
                try reindexSearch(item: Item(row: ref))
            }
        }
        if let before, before.kind == .board, let old = before.content.linkedBoardId, old != i.content.linkedBoardId {
            try reindexChildLink(boardId: old)
        }
        if let before, before.boardId != i.boardId, !i.deleted { try retargetRefs(toCard: i) }
        return i
    }

    /// Stores the stacked positions (`Geometry.columnChildPositions`) of the cards of a live column, so
    /// `ls`, `cat`, `show --format json`, MCP and exports report where the cards are drawn after the column
    /// moves, resizes or its cards change. These x/y are derived from the column (like the links index):
    /// they are updated in place, without a version bump or a change record, so moving a column never
    /// turns the undo of an earlier batch that added its cards into a conflict.
    func layoutColumn(_ columnId: String) throws {
        guard let column = try store.item(columnId), column.kind == .column else { return }
        let children = try store.columnChildren(columnId)
        for p in Geometry.columnChildPositions(column: column, children: children) {
            guard let child = children.first(where: { $0.id == p.id }), child.x != p.x || child.y != p.y else { continue }
            try db.run("UPDATE items SET x = ?, y = ? WHERE id = ?", [p.x, p.y, child.id])
        }
    }

    /// Re-places a column this write auto-placed once its cards make it overlap other cards: auto
    /// placement sized it by its height when it was created (empty = 120), and the cards added to it
    /// since grow it downward. It keeps its slot while it still fits; a column moved explicitly in
    /// this write (x/y no longer where auto placement put it) is left alone.
    func reflowAutoPlacedColumn(_ columnId: String) throws {
        guard let placed = autoPlacedColumns[columnId] else { return }
        guard let column = try store.item(columnId), column.kind == .column, column.parentItemId == nil,
              column.x == placed.x, column.y == placed.y else {
            autoPlacedColumns[columnId] = nil
            return
        }
        let h = Geometry.columnHeight(column, children: try store.columnChildren(column.id))
        let occupied = Geometry.frames(of: try store.items(in: column.boardId)).filter { $0.key != column.id }.map(\.value)
        guard Geometry.overlaps(Rect(x: column.x, y: column.y, w: column.w, h: h), occupied) != nil else { return }
        var placement = placed.placement
        if case .near(let anchorId, _) = placement, try store.item(anchorId)?.boardId != column.boardId { placement = .auto }
        let pos = try position(w: column.w, h: h, in: column.boardId, placement: placement, excluding: [column.id])
        autoPlacedColumns[columnId] = (placed.placement, pos.x, pos.y)
        var n = column
        n.x = pos.x; n.y = pos.y
        _ = try commit(item: n, before: column)
    }

    /// Ref cards to a card store the card's board; when the card changes board they follow it.
    private func retargetRefs(toCard card: Item) throws {
        let refs = try db.query("""
            SELECT \(itemColumns) FROM items WHERE deleted = 0 AND kind = 'ref'
              AND json_extract(content, '$.linkedItemId') = ?
            """, [card.id]).map(Item.init(row:))
        for ref in refs where ref.content.linkedBoardId != card.boardId {
            var n = ref
            n.content.linkedBoardId = card.boardId
            try maintenance { _ = try commit(item: n, before: ref) }
        }
    }

    /// Writes a connection row, bumping version and recording the change. `before` = current row.
    @discardableResult
    func commit(connection new: Connection, before: Connection?) throws -> Connection {
        try checkWritable(new.boardId)
        var new = new
        new.points = ConnectionPoint.normalized(new.points)
        if let before {
            var cmp = new
            cmp.version = before.version; cmp.updatedAt = before.updatedAt; cmp.updatedBy = before.updatedBy
            if cmp == before { return before }
        }
        var c = new
        c.version = (before?.version ?? 0) + 1
        c.updatedAt = Date()
        c.updatedBy = actor
        let points = try c.points.map { String(decoding: try LienzoJSON.encoder.encode($0), as: UTF8.self) }
        try db.run("""
            INSERT INTO connections (\(connectionColumns)) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET board_id = excluded.board_id, from_id = excluded.from_id, to_id = excluded.to_id,
              label = excluded.label, color = excluded.color, style = excluded.style, shape = excluded.shape,
              points = excluded.points, created_at = excluded.created_at,
              updated_at = excluded.updated_at, updated_by = excluded.updated_by, version = excluded.version,
              deleted = excluded.deleted
            """, [c.id, c.boardId, c.fromId, c.toId, c.label, c.color?.rawValue, c.style?.rawValue, c.shape?.rawValue,
                  points, c.createdAt, c.updatedAt, c.updatedBy, c.version, c.deleted])
        try record(entity: .connection, id: c.id, boardId: c.boardId,
                   op: op(beforeDeleted: before?.deleted, afterDeleted: c.deleted), before: before, after: c)
        touchedBoards.insert(c.boardId)
        syncDirtyBoards.insert(c.boardId)
        if let b = before?.boardId { syncDirtyBoards.insert(b) }
        try reindexConnections(from: c.fromId)
        if let b = before, b.fromId != c.fromId { try reindexConnections(from: b.fromId) }
        return c
    }

    /// Sets the status of another batch (accept/discard/undo bookkeeping).
    func setStatus(_ status: BatchStatus, ofBatch id: String) throws {
        try db.run("UPDATE batches SET status = ? WHERE id = ?", [status.rawValue, id])
        modifiedOtherRows = true
        // Accepting (or discarding) a pending batch changes the approved state sync exports for its boards.
        for row in try db.query("""
            SELECT board_id AS b FROM changes WHERE batch_id = ? AND board_id IS NOT NULL
            UNION SELECT json_extract("before", '$.boardId') FROM changes WHERE batch_id = ? AND entity != 'board'
            """, [id, id]) {
            if let b = row.string("b") { syncDirtyBoards.insert(b) }
        }
    }

    /// Records this write's dirty boards under one new generation (`sync_generation`), only while sync tracking is
    /// enabled: stores that never enable sync keep the v2 tables empty.
    private func recordSyncDirty() throws {
        guard !syncDirtyBoards.isEmpty else { return }
        defer { syncDirtyBoards.removeAll() }
        guard tracksSyncChanges else { return }
        guard try db.scalarInt("SELECT enabled FROM sync_tracking WHERE id = 1") != 0 else { return }
        try db.run("UPDATE sync_generation SET generation = generation + 1 WHERE id = 1")
        let generation = try db.scalarInt("SELECT generation FROM sync_generation WHERE id = 1")
        for board in syncDirtyBoards.sorted() {
            try db.run("""
                INSERT INTO sync_dirty (board_id, generation) VALUES (?, ?)
                ON CONFLICT(board_id) DO UPDATE SET generation = excluded.generation
                """, [board, generation])
        }
    }

    /// Called by the store before commit: refreshes wiki links and stores the batch row.
    func finish() throws {
        try refreshWikiLinks()
        try recordTrash()
        try recordSyncDirty()
        guard changeCount > 0 else { return }
        let status: BatchStatus = pendingByPermission ? .pending : .applied
        if var continued = continuedBatch {
            if status == .pending && continued.status == .applied {
                try db.run("UPDATE batches SET status = ? WHERE id = ?", [BatchStatus.pending.rawValue, continued.id])
                continued.status = .pending
            }
            storedBatch = continued
            return
        }
        let batch = Batch(id: batchId, actor: actor, intent: intent, status: status, createdAt: Date(), undoOf: undoOf)
        try db.run("INSERT INTO batches (id, actor, intent, status, created_at, undo_of) VALUES (?, ?, ?, ?, ?, ?)",
                   [batch.id, batch.actor, batch.intent, batch.status.rawValue, batch.createdAt, batch.undoOf])
        storedBatch = batch
    }

    // MARK: - Indexing (links + FTS)

    func cardsLinking(boardId: String) throws -> [Item] {
        try db.query("""
            SELECT \(itemColumns) FROM items WHERE deleted = 0 AND kind IN ('board', 'ref')
              AND json_extract(content, '$.linkedBoardId') = ?
            """, [boardId]).map(Item.init(row:))
    }

    /// Rebuilds the child link pointing at `boardId` and its board FTS row.
    func reindex(board b: Board) throws {
        try reindexChildLink(boardId: b.id)
        try db.run("DELETE FROM boards_fts WHERE board_id = ?", [b.id])
        if !b.deleted {
            try db.run("INSERT INTO boards_fts (board_id, title) VALUES (?, ?)", [b.id, b.title])
        }
    }

    func reindexChildLink(boardId: String) throws {
        try db.run("DELETE FROM links WHERE kind = 'child' AND target_board_id = ?", [boardId])
        guard let b = try store.board(boardId), let parent = b.parentId, try store.board(parent) != nil else { return }
        let card = try db.queryOne("""
            SELECT id FROM items WHERE board_id = ? AND kind = 'board' AND deleted = 0
              AND json_extract(content, '$.linkedBoardId') = ? ORDER BY created_at LIMIT 1
            """, [parent, boardId])?.string("id")
        try insert(Link(sourceBoardId: parent, sourceItemId: card, targetBoardId: boardId, targetItemId: nil, kind: .child))
    }

    private func insert(_ l: Link) throws {
        try db.run("INSERT INTO links (source_board_id, source_item_id, target_board_id, target_item_id, kind) VALUES (?, ?, ?, ?, ?)",
                   [l.sourceBoardId, l.sourceItemId, l.targetBoardId, l.targetItemId, l.kind.rawValue])
    }

    /// Rebuilds ref/wiki links and the FTS row of an item.
    func reindex(item i: Item, previousTitle: String?) throws {
        try reindexLinks(item: i)
        try reindexSearch(item: i)
        if i.kind == .board, let target = i.content.linkedBoardId { try reindexChildLink(boardId: target) }
        if i.deleted { try db.run("DELETE FROM links WHERE kind = 'connection' AND source_item_id = ?", [i.id]) }
    }

    func reindexLinks(item i: Item) throws {
        // Boards the note links to now: tie-breakers so an existing link keeps resolving when another
        // board with the same title appears (see `LienzoStore.resolveWikiBoard`).
        let previousTargets = i.kind == .note ? try store.currentWikiTargetBoards(of: i.id) : []
        try db.run("DELETE FROM links WHERE source_item_id = ? AND kind IN ('ref', 'wiki')", [i.id])
        guard !i.deleted else { return }
        switch i.kind {
        case .ref:
            if let target = i.content.linkedBoardId {
                try insert(Link(sourceBoardId: i.boardId, sourceItemId: i.id, targetBoardId: target,
                                targetItemId: i.content.linkedItemId, kind: .ref))
            }
        case .note:
            for l in try wikiTargets(of: i, preferredBoardIds: previousTargets) { try insert(l) }
        default:
            break
        }
    }

    /// Resolved wiki/deep-link targets of a note (deduplicated; unresolvable and ambiguous links skipped,
    /// see `LienzoStore.wikiLinkIssues(of:)`). Same-title boards resolve to the one nearest the note.
    func wikiTargets(of note: Item, preferredBoardIds: Set<String> = []) throws -> [Link] {
        let text = note.content.text ?? ""
        var seen: Set<String> = []
        var result: [Link] = []
        func add(_ board: String, _ item: String?) {
            let key = board + "#" + (item ?? "")
            guard !seen.contains(key) else { return }
            seen.insert(key)
            result.append(Link(sourceBoardId: note.boardId, sourceItemId: note.id, targetBoardId: board, targetItemId: item, kind: .wiki))
        }
        for w in MarkdownText.wikiLinks(in: text) {
            if case .resolved(let board, let item) = try store.resolveWikiLink(board: w.board, card: w.card, fromBoardId: note.boardId,
                                                                              preferredBoardIds: preferredBoardIds) {
                add(board, item)
            }
        }
        for d in MarkdownText.deepLinks(in: text) {
            guard try store.board(d.boardId) != nil else { continue }
            if let iid = d.itemId {
                guard let it = try store.item(iid), it.boardId == d.boardId else { continue }
            }
            add(d.boardId, d.itemId)
        }
        return result
    }

    func reindexSearch(item i: Item) throws {
        try db.run("DELETE FROM items_fts WHERE item_id = ?", [i.id])
        guard !i.deleted else { return }
        let title = try store.displayTitle(of: i)
        var body: [String] = []
        switch i.kind {
        case .note: body.append(i.content.text ?? "")
        case .link, .video:
            body += [i.content.url, i.content.summary, i.content.siteName].compactMap { $0 }
        case .image:
            if let a = i.content.assetId, let asset = try store.asset(a), let n = asset.originalName { body.append(n) }
        case .column, .board, .ref:
            break
        }
        try db.run("INSERT INTO items_fts (item_id, board_id, kind, title, body) VALUES (?, ?, ?, ?, ?)",
                   [i.id, i.boardId, i.kind.rawValue, title, body.joined(separator: "\n")])
    }

    /// Rebuilds the `connection` links whose source is `itemId`.
    func reindexConnections(from itemId: String) throws {
        try db.run("DELETE FROM links WHERE kind = 'connection' AND source_item_id = ?", [itemId])
        for row in try db.query("SELECT board_id, to_id FROM connections WHERE from_id = ? AND deleted = 0", [itemId]) {
            guard let b = row.string("board_id"), let to = row.string("to_id") else { continue }
            try insert(Link(sourceBoardId: b, sourceItemId: itemId, targetBoardId: b, targetItemId: to, kind: .connection))
        }
    }

    /// Re-resolves wiki/deep links of notes that may point at something created, renamed, deleted
    /// or moved in this write: notes mentioning a changed title or id, or every linking note when a
    /// board was reparented (path links depend on the parent chain).
    private func refreshWikiLinks() throws {
        guard refreshAllWikiLinks || !changedTitles.isEmpty || !changedIds.isEmpty else { return }
        let all = refreshAllWikiLinks
        let titles = changedTitles.filter { !$0.isEmpty }
        let ids = changedIds
        changedTitles.removeAll()
        changedIds.removeAll()
        refreshAllWikiLinks = false
        let notes = try db.query("""
            SELECT \(itemColumns) FROM items WHERE kind = 'note' AND deleted = 0
              AND (content LIKE '%[[%' OR content LIKE '%lienzo://%')
            """).map(Item.init(row:))
        for n in notes {
            let raw = n.content.text ?? ""
            let text = raw.lowercased()
            if all || titles.contains(where: { text.contains($0) }) || ids.contains(where: { raw.contains($0) }) {
                try reindexLinks(item: n)
            }
        }
    }

    // MARK: - Helpers

    func nextZ(in boardId: String) throws -> Int {
        try db.scalarInt("SELECT COALESCE(MAX(z), 0) FROM items WHERE board_id = ? AND deleted = 0", [boardId]) + 1
    }
}
