import Foundation

/// An entity that could not be restored by an undo because it changed after the batch.
public struct UndoConflict: Codable, Hashable, Sendable {
    public var entity: EntityType
    public var entityId: String
    /// Version the entity had right after the undone batch.
    public var expectedVersion: Int
    /// Current version (nil when the row no longer exists).
    public var currentVersion: Int?
    /// Actor of the later change.
    public var currentUpdatedBy: String?
    public var reason: String
}

/// Outcome of undo/discard.
public struct UndoReport: Codable, Hashable, Sendable {
    /// The batch that was undone.
    public var undoneBatchId: String
    /// The new batch holding the restoring changes (nil when nothing was restored).
    public var undoBatchId: String?
    /// Entities restored to their state before the batch.
    public var restored: [EntityRef]
    /// Entities skipped because they were modified later or their container is gone.
    public var conflicts: [UndoConflict]
    /// Entities created after the batch that had to be removed with what the undo removed
    /// (connections made later to a card the batch had created).
    public var cascaded: [EntityRef]
    /// Final status of the undone batch.
    public var status: BatchStatus
}

/// What undo does to one entity: `current` = row when the undo started, `target` = state before the
/// batch (nil = created by the batch).
private enum UndoStep {
    case board(current: Board, target: Board?)
    case item(current: Item, target: Item?)
    case connection(current: Connection, target: Connection?)
    case folder(current: Folder, target: Folder?)

    var key: EntityRef {
        switch self {
        case .folder(let c, _): return EntityRef(entity: .folder, id: c.id)
        case .board(let c, _): return EntityRef(entity: .board, id: c.id)
        case .item(let c, _): return EntityRef(entity: .item, id: c.id)
        case .connection(let c, _): return EntityRef(entity: .connection, id: c.id)
        }
    }

    /// True when the entity goes back to "absent" (created by the batch, or deleted before it).
    var removes: Bool {
        switch self {
        case .board(_, let t): return t == nil || t!.deleted
        case .item(_, let t): return t == nil || t!.deleted
        case .connection(_, let t): return t == nil || t!.deleted
        case .folder(_, let t): return t == nil || t!.deleted
        }
    }

    /// Folder id when this step removes a live folder.
    var removesFolder: String? {
        guard case .folder(let c, _) = self, !c.deleted, removes else { return nil }
        return c.id
    }

    /// Board id when this step removes a live board.
    var removesBoard: String? {
        guard case .board(let c, _) = self, !c.deleted, removes else { return nil }
        return c.id
    }

    /// Item id when this step removes a live card.
    var removesItem: String? {
        guard case .item(let c, _) = self, !c.deleted, removes else { return nil }
        return c.id
    }

    /// Apply order inside its phase: boards by tree depth, then items (columns apart), then connections.
    /// Restores put containers first (boards before cards, columns before the cards they hold, cards
    /// before connections); removals go the other way round, so no step sees a container that a later
    /// step of the same undo changes.
    var phaseRank: Int {
        switch self {
        case .folder: return removes ? 4 : -1
        case .board: return removes ? 3 : 0
        case .item(let c, _):
            if removes { return c.kind == .column ? 2 : 1 }
            return c.kind == .column ? 1 : 2
        case .connection: return removes ? 0 : 3
        }
    }
}

/// (entity, id) pair.
public struct EntityRef: Codable, Hashable, Sendable {
    public var entity: EntityType
    public var id: String
    public init(entity: EntityType, id: String) { self.entity = entity; self.id = id }
}

/// A batch with its changes and summary counts (activity panel / `activity`).
public struct BatchActivity: Codable, Hashable, Sendable {
    public var batch: Batch
    public var changes: [Change]
    /// Boards affected by the batch.
    public var boardIds: [String]
    /// Counts keyed by `<entity>.<op>`, e.g. `item.create`.
    public var counts: [String: Int]
    /// Smallest and largest seq of the batch's changes.
    public var firstSeq: Int
    public var lastSeq: Int
}

extension LienzoStore {
    /// Batch by exact id.
    public func batch(_ id: String) throws -> Batch? {
        try db.queryOne("SELECT * FROM batches WHERE id = ?", [id]).map(Batch.init(row:))
    }

    /// Batches, newest first. Filters: status, actor, board (batches with a change on it).
    public func batches(status: BatchStatus? = nil, actor: String? = nil, boardId: String? = nil, limit: Int = 50) throws -> [Batch] {
        var sql = "SELECT * FROM batches WHERE 1 = 1"
        var args: [SQLBindable] = []
        if let status { sql += " AND status = ?"; args.append(status.rawValue) }
        if let actor { sql += " AND actor = ?"; args.append(actor) }
        if let boardId { sql += " AND id IN (SELECT batch_id FROM changes WHERE board_id = ?)"; args.append(boardId) }
        sql += " ORDER BY created_at DESC, rowid DESC LIMIT ?"
        args.append(max(1, limit))
        return try db.query(sql, args).map(Batch.init(row:))
    }

    /// Changes of a batch in seq order.
    public func changes(inBatch batchId: String) throws -> [Change] {
        try db.query("SELECT * FROM changes WHERE batch_id = ? ORDER BY seq", [batchId]).map(Change.init(row:))
    }

    /// Changes with `seq > since`, ascending, optionally filtered to a board (matches `board_id`).
    public func changes(since: Int = 0, boardId: String? = nil, limit: Int = 1000) throws -> [Change] {
        if let boardId {
            return try db.query("SELECT * FROM changes WHERE seq > ? AND board_id = ? ORDER BY seq LIMIT ?",
                                [since, boardId, max(1, limit)]).map(Change.init(row:))
        }
        return try db.query("SELECT * FROM changes WHERE seq > ? ORDER BY seq LIMIT ?", [since, max(1, limit)]).map(Change.init(row:))
    }

    /// Recent activity grouped by batch, newest batch first. `since` filters to changes with
    /// seq > since; `limit` bounds the number of batches.
    public func activity(boardId: String? = nil, since: Int = 0, limit: Int = 20) throws -> [BatchActivity] {
        try read {
            var sql = "SELECT batch_id, MAX(seq) AS last FROM changes WHERE seq > ?"
            var args: [SQLBindable] = [since]
            if let boardId { sql += " AND board_id = ?"; args.append(boardId) }
            sql += " GROUP BY batch_id ORDER BY last DESC LIMIT ?"
            args.append(max(1, limit))
            var result: [BatchActivity] = []
            for row in try db.query(sql, args) {
                guard let id = row.string("batch_id"), let b = try batch(id) else { continue }
                let changes = try self.changes(inBatch: id).filter { $0.seq > since }
                result.append(Self.summarize(b, changes))
            }
            return result
        }
    }

    /// Most recent batch by an agent actor (for the "Claude conectado" indicator), optionally only
    /// if it is newer than `within` seconds. Same rule as `Actor.isAgent`: user and synced (`sync:…`) batches are
    /// never agent presence.
    public func lastAgentBatch(within: TimeInterval? = nil) throws -> Batch? {
        var sql = "SELECT * FROM batches WHERE actor != 'user' AND actor NOT LIKE 'user:%' AND actor NOT LIKE 'sync:%'"
        var args: [SQLBindable] = []
        if let within { sql += " AND created_at >= ?"; args.append(Date().timeIntervalSince1970 - within) }
        sql += " ORDER BY created_at DESC, rowid DESC LIMIT 1"
        return try db.queryOne(sql, args).map(Batch.init(row:))
    }

    /// Activity summary of one batch.
    public func batchActivity(_ batchId: String) throws -> BatchActivity {
        guard let b = try batch(batchId) else { throw LienzoError.notFound("batch", batchId) }
        return Self.summarize(b, try changes(inBatch: batchId))
    }

    static func summarize(_ b: Batch, _ changes: [Change]) -> BatchActivity {
        var counts: [String: Int] = [:]
        var boards: [String] = []
        for c in changes {
            counts["\(c.entity.rawValue).\(c.op.rawValue)", default: 0] += 1
            for id in c.affectedBoardIds.sorted() where !boards.contains(id) { boards.append(id) }
        }
        return BatchActivity(batch: b, changes: changes, boardIds: boards, counts: counts,
                             firstSeq: changes.first?.seq ?? 0, lastSeq: changes.last?.seq ?? 0)
    }
}

extension Writer {
    /// Undoes a batch: for every entity it changed, restores the state before the batch (entities
    /// created by the batch are soft-deleted). The restoring changes form this writer's batch
    /// (`undoOf` = the undone batch). The undone batch gets status `undone` (if anything was restored
    /// or nothing needed restoring). Throws `invalid` for batches already undone/discarded.
    ///
    /// Referential integrity is kept:
    /// - entities modified after the batch (current version higher than the version the batch left,
    ///   and current state different from the state the batch left) are skipped and reported as
    ///   conflicts. Later changes that were undone since (undo B, then undo A on the same card) leave
    ///   the state the batch left, so they are no conflict;
    /// - removing a card also removes connections made to it later (listed in `cascaded`) and releases
    ///   cards put into it (column) later;
    /// - a board is not removed while it holds cards or child boards that are not removed by this undo
    ///   (work added later is kept): the board and its board card are reported as conflicts;
    /// - an entity is not restored into a container that no longer exists (deleted board or parent
    ///   board, deleted connection endpoint): reported as a conflict.
    ///
    /// Undoing a `pending` batch (unconfirmed agent work) needs no confirmation: its restores never make
    /// this batch `pending`, so the undo batch is stored as `applied` even on a `confirm` board.
    @discardableResult
    public func undoBatch(_ batchId: String) throws -> UndoReport {
        guard let target = try store.batch(batchId) else { throw LienzoError.notFound("batch", batchId) }
        guard target.status == .applied || target.status == .pending else {
            throw LienzoError(.invalid, "batch \(batchId) is already \(target.status.rawValue)")
        }
        guard target.id != self.batchId else { throw LienzoError(.invalid, "a batch cannot undo itself") }
        if target.status == .pending { return try revertingPending { try undo(target) } }
        return try undo(target)
    }

    private func undo(_ target: Batch) throws -> UndoReport {
        undoOf = target.id
        let changes = try store.changes(inBatch: target.id)
        // Collapse per entity: earliest `before`, latest `after`.
        var order: [EntityRef] = []
        var first: [EntityRef: Change] = [:]
        var last: [EntityRef: Change] = [:]
        for c in changes {
            let key = EntityRef(entity: c.entity, id: c.entityId)
            if first[key] == nil { first[key] = c; order.append(key) }
            last[key] = c
        }
        // Restore in reverse order of each entity's last change.
        order.sort { (last[$0]?.seq ?? 0) > (last[$1]?.seq ?? 0) }

        // Pass 1: version conflicts; collect what each entity goes back to.
        var steps: [UndoStep] = []
        var conflicts: [UndoConflict] = []
        for key in order {
            guard let lastChange = last[key], let firstChange = first[key] else { continue }
            let expected = lastChange.afterVersion ?? 0
            let step: UndoStep?
            switch key.entity {
            case .board:
                let current = try store.board(key.id, includeDeleted: true)
                step = current.map { .board(current: $0, target: try? firstChange.before?.decode(Board.self)) }
                if let c = conflict(key, expected: expected, currentVersion: current?.version, by: current?.updatedBy),
                   !UndoState.same(current, try? lastChange.after?.decode(Board.self)) {
                    conflicts.append(c); continue
                }
            case .item:
                let current = try store.item(key.id, includeDeleted: true)
                var snapshot = try? firstChange.before?.decode(Item.self)
                var after = try? lastChange.after?.decode(Item.self)
                // Link previews that landed late in a batch continued after other batches had touched the card
                // (`fillLinkPreview` continuing the creation while the user already moved it) are not later user
                // work: the state the batch left is its last other change plus those previews, and the state an
                // undo restores keeps the previews of other batches.
                let late = try store.latePreviewFills(itemId: key.id)
                if !late.isEmpty {
                    let core = (changes.last { $0.entity == .item && $0.entityId == key.id && !late.keys.contains($0.seq) }) ?? lastChange
                    after = try? core.after?.decode(Item.self)
                    for (seq, fill) in late.sorted(by: { $0.key < $1.key }) where seq > core.seq {
                        after = after.map { PreviewFill.replay(fill, onto: $0) }
                        if fill.batchId != target.id { snapshot = snapshot.map { PreviewFill.replay(fill, onto: $0) } }
                    }
                }
                step = current.map { .item(current: $0, target: snapshot) }
                if let c = conflict(key, expected: expected, currentVersion: current?.version, by: current?.updatedBy),
                   !UndoState.same(current, after) {
                    conflicts.append(c); continue
                }
            case .connection:
                let current = try store.connection(key.id, includeDeleted: true)
                step = current.map { .connection(current: $0, target: try? firstChange.before?.decode(Connection.self)) }
                if let c = conflict(key, expected: expected, currentVersion: current?.version, by: current?.updatedBy),
                   !UndoState.same(current, try? lastChange.after?.decode(Connection.self)) {
                    conflicts.append(c); continue
                }
            case .folder:
                let current = try store.folder(key.id, includeDeleted: true)
                step = current.map { .folder(current: $0, target: try? firstChange.before?.decode(Folder.self)) }
                if let c = conflict(key, expected: expected, currentVersion: current?.version, by: current?.updatedBy),
                   !UndoState.same(current, try? lastChange.after?.decode(Folder.self)) {
                    conflicts.append(c); continue
                }
            }
            if let step { steps.append(step) }
        }

        // Pass 2: boards this undo would remove but that hold later work stay (with their board cards).
        var removedBoards = Set(steps.compactMap { $0.removesBoard })
        var removedItems = Set(steps.compactMap { $0.removesItem })
        // Live cards/boards this undo moves to another board/parent (they leave the board).
        var itemDestination: [String: String] = [:], boardParent: [String: String?] = [:]
        for step in steps {
            if case .item(let c, let t?) = step, !t.deleted { itemDestination[c.id] = t.boardId }
            if case .board(let c, let t?) = step, !t.deleted { boardParent[c.id] = t.parentId }
        }
        var kept: [String: String] = [:]   // entity id -> reason
        var changed = true
        while changed {
            changed = false
            for boardId in removedBoards.sorted() {
                let liveItems = try store.items(in: boardId).map(\.id).filter {
                    !removedItems.contains($0) && (itemDestination[$0] ?? boardId) == boardId
                }
                let liveChildren = try store.children(of: boardId).map(\.id).filter {
                    !removedBoards.contains($0) && (boardParent[$0] ?? boardId) == boardId
                }
                guard !liveItems.isEmpty || !liveChildren.isEmpty else { continue }
                removedBoards.remove(boardId)
                kept[boardId] = "the board holds \(liveItems.count) card(s) and \(liveChildren.count) board(s) added after the batch"
                for step in steps {
                    if case .item(let current, _) = step, current.kind == .board, current.content.linkedBoardId == boardId,
                       removedItems.contains(current.id) {
                        removedItems.remove(current.id)
                        kept[current.id] = "its board is kept (it holds work added after the batch)"
                    }
                }
                changed = true
            }
        }
        // Folders this undo would remove but that hold boards or folders staying in them stay too.
        var removedFolders = Set(steps.compactMap { $0.removesFolder })
        var boardFolder: [String: String?] = [:], folderParent: [String: String?] = [:]
        for step in steps {
            if case .board(let c, let t?) = step, !t.deleted { boardFolder[c.id] = t.parentId == nil ? t.folderId : nil }
            if case .folder(let c, let t?) = step, !t.deleted { folderParent[c.id] = t.parentId }
        }
        changed = true
        while changed {
            changed = false
            for folderId in removedFolders.sorted() {
                let liveBoards = try store.boards(inFolder: folderId).map(\.id).filter { id in
                    let dest: String? = boardFolder.keys.contains(id) ? boardFolder[id]! : folderId
                    return !removedBoards.contains(id) && dest == folderId
                }
                let liveFolders = try store.childFolders(of: folderId).map(\.id).filter { id in
                    let dest: String? = folderParent.keys.contains(id) ? folderParent[id]! : folderId
                    return !removedFolders.contains(id) && dest == folderId
                }
                guard !liveBoards.isEmpty || !liveFolders.isEmpty else { continue }
                removedFolders.remove(folderId)
                kept[folderId] = "the folder holds \(liveBoards.count) board(s) and \(liveFolders.count) folder(s) added after the batch"
                changed = true
            }
        }

        // Pass 3: apply, phase by phase (`applyOrder`). Every row is re-read right before it is
        // written: an earlier step of this undo may already have changed it (removing a card removes
        // its connections and releases the cards of a column), and writing the row read in pass 1
        // would record a stale `before` and a version that does not advance.
        var restored: [EntityRef] = []
        var cascaded: [EntityRef] = []
        for step in applyOrder(steps) {
            let key = step.key
            let expected = last[key]?.afterVersion ?? 0
            if let reason = kept[key.id] {
                conflicts.append(try undoConflict(key, expected: expected, reason: reason))
                continue
            }
            switch step {
            case .board(_, let snapshot):
                guard let current = try store.board(key.id, includeDeleted: true) else { continue }
                if let snapshot, !snapshot.deleted {
                    var n = snapshot
                    n.version = current.version
                    if let p = n.parentId {
                        let descendants = try store.descendantIds(of: n.id)
                        if p == n.id || descendants.contains(p) {
                            conflicts.append(try undoConflict(key, expected: expected, reason: "restoring the parent would create a cycle"))
                            continue
                        }
                        if try store.board(p) == nil {
                            conflicts.append(try undoConflict(key, expected: expected, reason: "its parent board no longer exists"))
                            continue
                        }
                    }
                    // A folder that is gone leaves the board at the root.
                    if n.parentId == nil, let f = n.folderId, try store.folder(f) == nil { n.folderId = nil }
                    try commit(board: n, before: current)
                } else if !current.deleted {
                    let liveItems = try store.items(in: current.id)
                    let liveChildren = try store.children(of: current.id)
                    if !liveItems.isEmpty || !liveChildren.isEmpty {
                        conflicts.append(try undoConflict(key, expected: expected, reason: "the board holds work added after the batch"))
                        continue
                    }
                    var n = current
                    if let snapshot { n = snapshot; n.version = current.version }
                    n.deleted = true
                    try commit(board: n, before: current)
                }
            case .item(_, let snapshot):
                guard let current = try store.item(key.id, includeDeleted: true) else { continue }
                if let snapshot, !snapshot.deleted {
                    var n = snapshot
                    n.version = current.version
                    guard try store.board(n.boardId) != nil else {
                        conflicts.append(try undoConflict(key, expected: expected, reason: "its board no longer exists"))
                        continue
                    }
                    if let col = n.parentItemId {
                        let column = try store.item(col)
                        if column == nil || column?.boardId != n.boardId || column?.kind != .column { n.parentItemId = nil }
                    }
                    try commit(item: n, before: current)
                } else if !current.deleted {
                    // Remove like a normal delete: connections made to it later go too, cards put in it are released.
                    let result = try deleteItem(current, withBoard: false)
                    cascaded += result.connections.filter { last[EntityRef(entity: .connection, id: $0)] == nil }
                        .map { EntityRef(entity: .connection, id: $0) }
                    if let snapshot, var now = try store.item(current.id, includeDeleted: true) {
                        // Also put back the other fields the batch changed (it only deleted/restored it).
                        let before = now
                        now = snapshot; now.version = before.version; now.deleted = true
                        try commit(item: now, before: before)
                    }
                }
            case .folder(_, let snapshot):
                guard let current = try store.folder(key.id, includeDeleted: true) else { continue }
                if let snapshot, !snapshot.deleted {
                    var n = snapshot
                    n.version = current.version
                    if let p = n.parentId {
                        let inside = try store.folderDescendantIds(of: n.id)
                        if p == n.id || inside.contains(p) {
                            conflicts.append(try undoConflict(key, expected: expected, reason: "restoring the parent would create a cycle"))
                            continue
                        }
                        if try store.folder(p) == nil {
                            conflicts.append(try undoConflict(key, expected: expected, reason: "its parent folder no longer exists"))
                            continue
                        }
                    }
                    try commit(folder: n, before: current)
                } else if !current.deleted {
                    let liveBoards = try store.boards(inFolder: current.id), liveFolders = try store.childFolders(of: current.id)
                    if !liveBoards.isEmpty || !liveFolders.isEmpty {
                        conflicts.append(try undoConflict(key, expected: expected, reason: "the folder holds work added after the batch"))
                        continue
                    }
                    var n = current
                    if let snapshot { n = snapshot; n.version = current.version }
                    n.deleted = true
                    try commit(folder: n, before: current)
                }
            case .connection(_, let snapshot):
                guard let current = try store.connection(key.id, includeDeleted: true) else { continue }
                if let snapshot, !snapshot.deleted {
                    var n = snapshot
                    n.version = current.version
                    let from = try store.item(n.fromId), to = try store.item(n.toId)
                    guard let from, let to, from.boardId == n.boardId, to.boardId == n.boardId else {
                        conflicts.append(try undoConflict(key, expected: expected, reason: "a connected card no longer exists on the board"))
                        continue
                    }
                    try commit(connection: n, before: current)
                } else if !current.deleted {
                    var n = current
                    if let snapshot { n = snapshot; n.version = current.version }
                    n.deleted = true
                    try commit(connection: n, before: current)
                }
            }
            restored.append(key)
        }
        let status: BatchStatus = (restored.isEmpty && !conflicts.isEmpty) ? target.status : .undone
        if status != target.status { try setStatus(status, ofBatch: target.id) }
        if intent == nil { intent = "undo \(target.id)" + (target.intent.map { ": \($0)" } ?? "") }
        return UndoReport(undoneBatchId: target.id, undoBatchId: recordedChangeCount > 0 ? self.batchId : nil,
                          restored: restored, conflicts: conflicts, cascaded: cascaded, status: status)
    }

    /// Order in which undo applies its steps: first everything that comes back or changes (boards
    /// parents-first, then columns, cards and connections), then everything that goes away
    /// (connections, cards, columns, then boards children-first). Containers therefore exist before
    /// anything is restored into them, and are emptied before they are removed. Ties keep the
    /// reverse-seq order of `steps`.
    private func applyOrder(_ steps: [UndoStep]) -> [UndoStep] {
        // Parent of each board of the undo once its step is applied (restores) or before (removals).
        var parentOf: [String: String] = [:], folderParentOf: [String: String] = [:]
        for step in steps {
            if case .board(let current, let target) = step,
               let p = step.removes ? current.parentId : target?.parentId { parentOf[current.id] = p }
            if case .folder(let current, let target) = step,
               let p = step.removes ? current.parentId : target?.parentId { folderParentOf[current.id] = p }
        }
        func depth(_ id: String, _ parents: [String: String]) -> Int {
            var d = 0, node = id, seen: Set<String> = [id]
            while let p = parents[node], seen.insert(p).inserted { d += 1; node = p }
            return d
        }
        let keyed: [(step: UndoStep, key: [Int])] = steps.enumerated().map { index, step in
            var boardDepth = 0
            if case .board(let current, _) = step {
                boardDepth = step.removes ? -depth(current.id, parentOf) : depth(current.id, parentOf)
            }
            if case .folder(let current, _) = step {
                boardDepth = step.removes ? -depth(current.id, folderParentOf) : depth(current.id, folderParentOf)
            }
            return (step, [step.removes ? 1 : 0, step.phaseRank, boardDepth, index])
        }
        return keyed.sorted { $0.key.lexicographicallyPrecedes($1.key) }.map(\.step)
    }

    /// Conflict for an entity skipped while applying, with its current version and last actor.
    private func undoConflict(_ key: EntityRef, expected: Int, reason: String) throws -> UndoConflict {
        let row: (version: Int, by: String?)?
        switch key.entity {
        case .board: row = try store.board(key.id, includeDeleted: true).map { ($0.version, $0.updatedBy) }
        case .item: row = try store.item(key.id, includeDeleted: true).map { ($0.version, $0.updatedBy) }
        case .connection: row = try store.connection(key.id, includeDeleted: true).map { ($0.version, $0.updatedBy) }
        case .folder: row = try store.folder(key.id, includeDeleted: true).map { ($0.version, $0.updatedBy) }
        }
        return UndoConflict(entity: key.entity, entityId: key.id, expectedVersion: expected, currentVersion: row?.version,
                            currentUpdatedBy: row?.by, reason: reason)
    }

    /// Version conflict: the entity is gone, or its version is higher than the one the batch left.
    /// Pass 1 ignores it when `UndoState.same` says the current row is the state the batch left.
    private func conflict(_ key: EntityRef, expected: Int, currentVersion: Int?, by: String?) -> UndoConflict? {
        guard let v = currentVersion else {
            return UndoConflict(entity: key.entity, entityId: key.id, expectedVersion: expected, currentVersion: nil,
                                currentUpdatedBy: nil, reason: "entity no longer exists")
        }
        if v > expected {
            return UndoConflict(entity: key.entity, entityId: key.id, expectedVersion: expected, currentVersion: v,
                                currentUpdatedBy: by, reason: "modified after the batch by \(by ?? "unknown")")
        }
        return nil
    }

    /// Accepts a `pending` batch (status -> `applied`). Only the user can accept: agent actors get
    /// `readonly` (confirmation is a human decision). Agents may discard.
    @discardableResult
    public func acceptBatch(_ batchId: String) throws -> Batch {
        guard var b = try store.batch(batchId) else { throw LienzoError.notFound("batch", batchId) }
        guard !isAgent else {
            throw LienzoError(.readonly, "only the user can accept pending batches", hint: "ask the user to accept it in the Lienzo app (activity panel)")
        }
        guard b.status == .pending else { throw LienzoError(.invalid, "batch \(batchId) is \(b.status.rawValue), not pending") }
        try setStatus(.applied, ofBatch: b.id)
        b.status = .applied
        return b
    }

    /// Discards a `pending` batch: undoes it and sets its status to `discarded`.
    @discardableResult
    public func discardBatch(_ batchId: String) throws -> UndoReport {
        guard let b = try store.batch(batchId) else { throw LienzoError.notFound("batch", batchId) }
        guard b.status == .pending else { throw LienzoError(.invalid, "batch \(batchId) is \(b.status.rawValue), not pending") }
        if intent == nil { intent = "discard \(b.id)" + (b.intent.map { ": \($0)" } ?? "") }
        var report = try undoBatch(batchId)
        try setStatus(.discarded, ofBatch: b.id)
        report.status = .discarded
        return report
    }
}

/// Compares a current row with the row a batch left (its last `after`), ignoring bookkeeping
/// (`version`, `updatedAt`, `updatedBy`, `createdAt`). Later changes that were all reverted since
/// (their batches undone) bump the version but leave this state, so undoing the earlier batch is no
/// conflict. Cards inside a column also ignore x/y: the column stacks them (`layoutColumn`) without
/// recording a change.
enum UndoState {
    static func same(_ current: Board?, _ after: Board?) -> Bool {
        guard var a = after, let c = current else { return false }
        a.version = c.version; a.updatedAt = c.updatedAt; a.updatedBy = c.updatedBy; a.createdAt = c.createdAt
        return a == c
    }

    static func same(_ current: Item?, _ after: Item?) -> Bool {
        guard var a = after, let c = current else { return false }
        a.version = c.version; a.updatedAt = c.updatedAt; a.updatedBy = c.updatedBy; a.createdAt = c.createdAt
        if a.parentItemId != nil, a.parentItemId == c.parentItemId, !a.deleted { a.x = c.x; a.y = c.y }
        return a == c
    }

    static func same(_ current: Connection?, _ after: Connection?) -> Bool {
        guard var a = after, let c = current else { return false }
        a.version = c.version; a.updatedAt = c.updatedAt; a.updatedBy = c.updatedBy; a.createdAt = c.createdAt
        return a == c
    }

    static func same(_ current: Folder?, _ after: Folder?) -> Bool {
        guard var a = after, let c = current else { return false }
        a.version = c.version; a.updatedAt = c.updatedAt; a.updatedBy = c.updatedBy; a.createdAt = c.createdAt
        return a == c
    }
}

/// A link preview written late into a batch: `LienzoStore.fillLinkPreview` continuing the card's creation (or its
/// redo) after another batch had already changed the card (the user moved it while the preview loaded). Undo treats
/// it as part of the card's state, not as a later edit: undoing the other batch neither reports it as a conflict
/// nor removes the preview, and undoing the creation compares against the state it left plus the preview.
struct PreviewFill {
    var batchId: String
    var before: Item
    var after: Item

    /// The fields a preview writes (`Writer.applyLinkPreview`): kind and width (link → video), and the preview
    /// fields of the content. With `onlyChanged`, only the fields that differ between it and `a`.
    static func copyPreviewFields(from a: Item, to b: inout Item, onlyChanged reference: Item? = nil) {
        func take<T: Equatable>(_ path: WritableKeyPath<Item, T>) {
            if let reference, reference[keyPath: path] == a[keyPath: path] { return }
            b[keyPath: path] = a[keyPath: path]
        }
        take(\.kind); take(\.w)
        take(\.content.title); take(\.content.summary); take(\.content.siteName); take(\.content.imageURL)
        take(\.content.imageAssetId); take(\.content.iconAssetId); take(\.content.contentType); take(\.content.channel)
        take(\.content.videoId)
    }

    /// True when `before` → `after` changed nothing but preview fields (and bookkeeping).
    static func isPreviewOnly(before: Item, after: Item) -> Bool {
        var b = before
        copyPreviewFields(from: after, to: &b)
        b.version = after.version; b.updatedAt = after.updatedAt; b.updatedBy = after.updatedBy; b.createdAt = after.createdAt
        return b == after
    }

    /// `item` with the fields this fill changed set to the values it wrote.
    static func replay(_ fill: PreviewFill, onto item: Item) -> Item {
        var out = item
        copyPreviewFields(from: fill.after, to: &out, onlyChanged: fill.before)
        return out
    }
}

extension LienzoStore {
    /// Late preview fills of a card, by seq: updates that change only preview fields, recorded into a batch that
    /// had an earlier change on the card with a change of another batch in between, whose batch is still applied
    /// or pending.
    func latePreviewFills(itemId: String) throws -> [Int: PreviewFill] {
        let all = try db.query("SELECT * FROM changes WHERE entity = 'item' AND entity_id = ? ORDER BY seq", [itemId]).map(Change.init(row:))
        var lastIndex: [String: Int] = [:]
        var fills: [Int: PreviewFill] = [:]
        var live: [String: Bool] = [:]
        for (i, c) in all.enumerated() {
            defer { lastIndex[c.batchId] = i }
            guard c.op == .update, let previous = lastIndex[c.batchId], i > previous + 1,
                  let b = try? c.before?.decode(Item.self), let a = try? c.after?.decode(Item.self),
                  PreviewFill.isPreviewOnly(before: b, after: a) else { continue }
            if live[c.batchId] == nil {
                let status = try batch(c.batchId)?.status
                live[c.batchId] = status == .applied || status == .pending
            }
            if live[c.batchId] == true { fills[c.seq] = PreviewFill(batchId: c.batchId, before: b, after: a) }
        }
        return fills
    }
}
