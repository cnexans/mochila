// Port of LienzoCore `Batches.swift` / `Batches.kt`: batch reads, undo, accept and discard.
import type { SqlArg } from './database'
import { LienzoError } from './errors'
import type { JsonObject, JsonValue } from './json'
import type {
  Batch, BatchStatus, Board, Change, Connection, EntityRef, EntityType, Folder, Item,
} from './models'
import {
  batchToJson, boardFromJson, changeAffectedBoardIds, changeAfterVersion, changeToJson, connectionFromJson, copyItem,
  folderFromJson, itemFromJson,
} from './models'
import type { LienzoStore } from './store'
import { batchFromRow, changeFromRow } from './store'
import { LienzoClock } from './swiftText'
import type { Writer } from './writer'
import { boardEquals, connectionEquals, folderEquals, itemEquals } from './writer'
import { deleteItem } from './writerOps'

/** An entity undo could not restore. */
export interface UndoConflict {
  entity: EntityType
  entityId: string
  expectedVersion: number
  currentVersion: number | null
  currentUpdatedBy: string | null
  reason: string
}

export function undoConflictToJson(c: UndoConflict): JsonObject {
  const o: JsonObject = { entity: c.entity, entityId: c.entityId, expectedVersion: c.expectedVersion }
  if (c.currentVersion != null) o.currentVersion = c.currentVersion
  if (c.currentUpdatedBy != null) o.currentUpdatedBy = c.currentUpdatedBy
  o.reason = c.reason
  return o
}

export function entityRefToJson(r: EntityRef): JsonObject {
  return { entity: r.entity, id: r.id }
}

/** Outcome of undoing (or discarding) a batch. */
export interface UndoReport {
  undoneBatchId: string
  undoBatchId: string | null
  restored: EntityRef[]
  conflicts: UndoConflict[]
  cascaded: EntityRef[]
  status: BatchStatus
}

export function undoReportToJson(r: UndoReport): JsonObject {
  const o: JsonObject = { undoneBatchId: r.undoneBatchId }
  if (r.undoBatchId != null) o.undoBatchId = r.undoBatchId
  o.restored = r.restored.map(entityRefToJson)
  o.conflicts = r.conflicts.map(undoConflictToJson)
  o.cascaded = r.cascaded.map(entityRefToJson)
  o.status = r.status
  return o
}

/** A batch with its changes, for activity feeds. `counts` is keyed `<entity>.<op>`, in order of first appearance. */
export interface BatchActivity {
  batch: Batch
  changes: Change[]
  boardIds: string[]
  counts: Map<string, number>
  firstSeq: number
  lastSeq: number
}

export function batchActivityToJson(a: BatchActivity): JsonObject {
  const counts: JsonObject = {}
  for (const [k, v] of a.counts) counts[k] = v
  return {
    batch: batchToJson(a.batch), changes: a.changes.map(changeToJson), boardIds: [...a.boardIds], counts,
    firstSeq: a.firstSeq, lastSeq: a.lastSeq,
  }
}

type UndoStep =
  | { type: 'board'; current: Board; target: Board | null }
  | { type: 'item'; current: Item; target: Item | null }
  | { type: 'connection'; current: Connection; target: Connection | null }
  | { type: 'folder'; current: Folder; target: Folder | null }

function stepKey(s: UndoStep): EntityRef {
  return { entity: s.type, id: s.current.id }
}

function stepRemoves(s: UndoStep): boolean {
  return s.target == null || s.target.deleted
}

/** Folder id when this step removes a live folder. */
function stepRemovesFolder(s: UndoStep): string | null {
  return s.type === 'folder' && !s.current.deleted && stepRemoves(s) ? s.current.id : null
}

/** Order within restores / removals (see `applyOrder`). */
function phaseRank(s: UndoStep): number {
  const removes = stepRemoves(s)
  switch (s.type) {
    case 'folder': return removes ? 4 : -1
    case 'board': return removes ? 3 : 0
    case 'item': return removes ? (s.current.kind === 'column' ? 2 : 1) : (s.current.kind === 'column' ? 1 : 2)
    case 'connection': return removes ? 0 : 3
  }
}

const refKey = (r: EntityRef) => `${r.entity}:${r.id}`

// MARK: - Reads

export function batch(store: LienzoStore, id: string): Batch | null {
  const row = store.db.queryOne('SELECT * FROM batches WHERE id = ?', id)
  return row ? batchFromRow(row) : null
}

/** Batches, newest first. Filters: status, actor, board (batches with a change on it). */
export function batches(
  store: LienzoStore, status: BatchStatus | null = null, actor: string | null = null, boardId: string | null = null, limit = 50,
): Batch[] {
  let sql = 'SELECT * FROM batches WHERE 1 = 1'
  const args: SqlArg[] = []
  if (status != null) {
    sql += ' AND status = ?'
    args.push(status)
  }
  if (actor != null) {
    sql += ' AND actor = ?'
    args.push(actor)
  }
  if (boardId != null) {
    sql += ' AND id IN (SELECT batch_id FROM changes WHERE board_id = ?)'
    args.push(boardId)
  }
  sql += ' ORDER BY created_at DESC, rowid DESC LIMIT ?'
  args.push(Math.max(1, limit))
  return store.db.queryList(sql, args).map(batchFromRow)
}

export function changesInBatch(store: LienzoStore, batchId: string): Change[] {
  return store.db.query('SELECT * FROM changes WHERE batch_id = ? ORDER BY seq', batchId).map(changeFromRow)
}

/** Change log after `since` (optionally only rows of one board). */
export function changes(store: LienzoStore, since = 0, boardId: string | null = null, limit = 1000): Change[] {
  if (boardId != null) {
    return store.db
      .query('SELECT * FROM changes WHERE seq > ? AND board_id = ? ORDER BY seq LIMIT ?', since, boardId, Math.max(1, limit))
      .map(changeFromRow)
  }
  return store.db.query('SELECT * FROM changes WHERE seq > ? ORDER BY seq LIMIT ?', since, Math.max(1, limit)).map(changeFromRow)
}

/** Batches with changes after `since`, most recent first. */
export function activity(store: LienzoStore, boardId: string | null = null, since = 0, limit = 20): BatchActivity[] {
  return store.read(() => {
    let sql = 'SELECT batch_id, MAX(seq) AS last FROM changes WHERE seq > ?'
    const args: SqlArg[] = [since]
    if (boardId != null) {
      sql += ' AND board_id = ?'
      args.push(boardId)
    }
    sql += ' GROUP BY batch_id ORDER BY last DESC LIMIT ?'
    args.push(Math.max(1, limit))
    const result: BatchActivity[] = []
    for (const row of store.db.queryList(sql, args)) {
      const id = row.string('batch_id')
      if (id == null) continue
      const b = batch(store, id)
      if (!b) continue
      result.push(summarizeBatch(b, changesInBatch(store, id).filter((c) => c.seq > since)))
    }
    return result
  })
}

/**
 * Most recent batch by an agent (optionally within the last `withinSeconds`). Same rule as `Actor.isAgent`: user and
 * synced (`sync:…`) batches are never agent presence.
 */
export function lastAgentBatch(store: LienzoStore, withinSeconds: number | null = null): Batch | null {
  let sql = "SELECT * FROM batches WHERE actor != 'user' AND actor NOT LIKE 'user:%' AND actor NOT LIKE 'sync:%'"
  const args: SqlArg[] = []
  if (withinSeconds != null) {
    sql += ' AND created_at >= ?'
    args.push(LienzoClock.now() - withinSeconds)
  }
  sql += ' ORDER BY created_at DESC, rowid DESC LIMIT 1'
  const row = store.db.queryList(sql, args)[0]
  return row ? batchFromRow(row) : null
}

export function batchActivity(store: LienzoStore, batchId: string): BatchActivity {
  const b = batch(store, batchId)
  if (!b) throw LienzoError.notFound('batch', batchId)
  return summarizeBatch(b, changesInBatch(store, batchId))
}

export function summarizeBatch(b: Batch, list: Change[]): BatchActivity {
  const counts = new Map<string, number>()
  const boards: string[] = []
  for (const c of list) {
    const k = `${c.entity}.${c.op}`
    counts.set(k, (counts.get(k) ?? 0) + 1)
    for (const id of [...changeAffectedBoardIds(c)].sort()) if (!boards.includes(id)) boards.push(id)
  }
  return {
    batch: b, changes: list, boardIds: boards, counts, firstSeq: list.length > 0 ? list[0].seq : 0,
    lastSeq: list.length > 0 ? list[list.length - 1].seq : 0,
  }
}

// MARK: - Undo / accept / discard

/**
 * Undoes a batch: every entity it touched goes back to its state before the batch, unless it was modified
 * later (version conflict), it would remove a board that holds later work, or its container is gone.
 * Undoing a `pending` batch needs no confirmation (the undo batch is stored as `applied`).
 */
export function undoBatch(w: Writer, batchId: string): UndoReport {
  const target = batch(w.store, batchId)
  if (!target) throw LienzoError.notFound('batch', batchId)
  if (target.status !== 'applied' && target.status !== 'pending') {
    throw LienzoError.invalid(`batch ${batchId} is already ${target.status}`)
  }
  if (target.id === w.batchId) throw LienzoError.invalid('a batch cannot undo itself')
  if (target.status === 'pending') return w.revertingPending(() => undo(w, target))
  return undo(w, target)
}

function decodeOrNull<T>(v: JsonValue | null, f: (v: JsonValue) => T): T | null {
  if (v == null) return null
  try {
    return f(v)
  } catch {
    return null
  }
}

function undo(w: Writer, target: Batch): UndoReport {
  const store = w.store
  w.undoOf = target.id
  const list = changesInBatch(store, target.id)
  // Collapse per entity: earliest `before`, latest `after`.
  const order: EntityRef[] = []
  const first = new Map<string, Change>()
  const last = new Map<string, Change>()
  for (const c of list) {
    const key: EntityRef = { entity: c.entity, id: c.entityId }
    const k = refKey(key)
    if (!first.has(k)) {
      first.set(k, c)
      order.push(key)
    }
    last.set(k, c)
  }
  // Restore in reverse order of each entity's last change.
  order.sort((a, b) => (last.get(refKey(b))?.seq ?? 0) - (last.get(refKey(a))?.seq ?? 0))

  // Pass 1: version conflicts; collect what each entity goes back to.
  const steps: UndoStep[] = []
  const conflicts: UndoConflict[] = []
  for (const key of order) {
    const lastChange = last.get(refKey(key))
    const firstChange = first.get(refKey(key))
    if (!lastChange || !firstChange) continue
    const expected = changeAfterVersion(lastChange) ?? 0
    let step: UndoStep | null = null
    switch (key.entity) {
      case 'board': {
        const current = store.board(key.id, true)
        if (current) step = { type: 'board', current, target: decodeOrNull(firstChange.before, boardFromJson) }
        const c = conflict(key, expected, current ? current.version : null, current ? current.updatedBy : null)
        if (c && !UndoState.sameBoard(current, decodeOrNull(lastChange.after, boardFromJson))) {
          conflicts.push(c)
          continue
        }
        break
      }
      case 'item': {
        const current = store.item(key.id, true)
        let snapshot = decodeOrNull(firstChange.before, itemFromJson)
        let after = decodeOrNull(lastChange.after, itemFromJson)
        // Link previews that landed late in a batch continued after other batches had touched the card
        // (a preview fill continuing the creation while the user already moved it) are not later user
        // work: the state the batch left is its last other change plus those previews, and the state an
        // undo restores keeps the previews of other batches.
        const late = latePreviewFills(store, key.id)
        if (late.size > 0) {
          let core = lastChange
          for (let k = list.length - 1; k >= 0; k--) {
            const c = list[k]
            if (c.entity === 'item' && c.entityId === key.id && !late.has(c.seq)) {
              core = c
              break
            }
          }
          after = decodeOrNull(core.after, itemFromJson)
          for (const [seq, fill] of [...late.entries()].sort((a, b) => a[0] - b[0])) {
            if (seq <= core.seq) continue
            if (after) after = PreviewFill.replay(fill, after)
            if (fill.batchId !== target.id && snapshot) snapshot = PreviewFill.replay(fill, snapshot)
          }
        }
        if (current) step = { type: 'item', current, target: snapshot }
        const c = conflict(key, expected, current ? current.version : null, current ? current.updatedBy : null)
        if (c && !UndoState.sameItem(current, after)) {
          conflicts.push(c)
          continue
        }
        break
      }
      case 'connection': {
        const current = store.connection(key.id, true)
        if (current) step = { type: 'connection', current, target: decodeOrNull(firstChange.before, connectionFromJson) }
        const c = conflict(key, expected, current ? current.version : null, current ? current.updatedBy : null)
        if (c && !UndoState.sameConnection(current, decodeOrNull(lastChange.after, connectionFromJson))) {
          conflicts.push(c)
          continue
        }
        break
      }
      case 'folder': {
        const current = store.folder(key.id, true)
        if (current) step = { type: 'folder', current, target: decodeOrNull(firstChange.before, folderFromJson) }
        const c = conflict(key, expected, current ? current.version : null, current ? current.updatedBy : null)
        if (c && !UndoState.sameFolder(current, decodeOrNull(lastChange.after, folderFromJson))) {
          conflicts.push(c)
          continue
        }
        break
      }
    }
    if (step) steps.push(step)
  }

  // Pass 2: boards this undo would remove but that hold later work stay (with their board cards).
  const removedBoards = new Set<string>()
  const removedItems = new Set<string>()
  // Live cards/boards this undo moves to another board/parent (they leave the board).
  const itemDestination = new Map<string, string>()
  const boardParent = new Map<string, string | null>()
  for (const step of steps) {
    if (step.type === 'board' && !step.current.deleted && stepRemoves(step)) removedBoards.add(step.current.id)
    if (step.type === 'item' && !step.current.deleted && stepRemoves(step)) removedItems.add(step.current.id)
    if (step.type === 'item' && step.target && !step.target.deleted) itemDestination.set(step.current.id, step.target.boardId)
    if (step.type === 'board' && step.target && !step.target.deleted) boardParent.set(step.current.id, step.target.parentId)
  }
  const kept = new Map<string, string>() // entity id -> reason
  let changed = true
  while (changed) {
    changed = false
    for (const boardId of [...removedBoards].sort()) {
      const liveItems = store.items(boardId).map((i) => i.id)
        .filter((id) => !removedItems.has(id) && (itemDestination.get(id) ?? boardId) === boardId)
      const liveChildren = store.children(boardId).map((b) => b.id)
        .filter((id) => !removedBoards.has(id) && (boardParent.has(id) ? boardParent.get(id) : boardId) === boardId)
      if (liveItems.length === 0 && liveChildren.length === 0) continue
      removedBoards.delete(boardId)
      kept.set(boardId, `the board holds ${liveItems.length} card(s) and ${liveChildren.length} board(s) added after the batch`)
      for (const step of steps) {
        if (step.type === 'item' && step.current.kind === 'board' && step.current.content.linkedBoardId === boardId &&
          removedItems.has(step.current.id)) {
          removedItems.delete(step.current.id)
          kept.set(step.current.id, 'its board is kept (it holds work added after the batch)')
        }
      }
      changed = true
    }
  }
  // Folders this undo would remove but that hold boards or folders staying in them stay too.
  const removedFolders = new Set<string>()
  for (const step of steps) {
    const f = stepRemovesFolder(step)
    if (f != null) removedFolders.add(f)
  }
  const boardFolder = new Map<string, string | null>()
  const folderParent = new Map<string, string | null>()
  for (const step of steps) {
    // Folder a board goes back to (null: the root, or under a parent board).
    if (step.type === 'board' && step.target && !step.target.deleted) {
      boardFolder.set(step.current.id, step.target.parentId == null ? step.target.folderId : null)
    }
    if (step.type === 'folder' && step.target && !step.target.deleted) folderParent.set(step.current.id, step.target.parentId)
  }
  changed = true
  while (changed) {
    changed = false
    for (const folderId of [...removedFolders].sort()) {
      const liveBoards = store.boardsInFolder(folderId).map((b) => b.id).filter((id) => {
        const dest = boardFolder.has(id) ? boardFolder.get(id) : folderId
        return !removedBoards.has(id) && dest === folderId
      })
      const liveFolders = store.childFolders(folderId).map((f) => f.id).filter((id) => {
        const dest = folderParent.has(id) ? folderParent.get(id) : folderId
        return !removedFolders.has(id) && dest === folderId
      })
      if (liveBoards.length === 0 && liveFolders.length === 0) continue
      removedFolders.delete(folderId)
      kept.set(folderId, `the folder holds ${liveBoards.length} board(s) and ${liveFolders.length} folder(s) added after the batch`)
      changed = true
    }
  }

  // Pass 3: apply, phase by phase (`applyOrder`). Every row is re-read right before it is written.
  const restored: EntityRef[] = []
  const cascaded: EntityRef[] = []
  for (const step of applyOrder(steps)) {
    const key = stepKey(step)
    const lastOfKey = last.get(refKey(key))
    const expected = (lastOfKey ? changeAfterVersion(lastOfKey) : null) ?? 0
    const keptReason = kept.get(key.id)
    if (keptReason != null) {
      conflicts.push(undoConflict(w, key, expected, keptReason))
      continue
    }
    if (step.type === 'board') {
      const current = store.board(key.id, true)
      if (!current) continue
      const snapshot = step.target
      if (snapshot && !snapshot.deleted) {
        const n: Board = { ...snapshot, version: current.version }
        const p = n.parentId
        if (p != null) {
          const descendants = store.descendantIds(n.id)
          if (p === n.id || descendants.includes(p)) {
            conflicts.push(undoConflict(w, key, expected, 'restoring the parent would create a cycle'))
            continue
          }
          if (!store.board(p)) {
            conflicts.push(undoConflict(w, key, expected, 'its parent board no longer exists'))
            continue
          }
        }
        // A folder that is gone leaves the board at the root.
        if (n.parentId == null && n.folderId != null && !store.folder(n.folderId)) n.folderId = null
        w.commitBoard(n, current)
      } else if (!current.deleted) {
        if (store.items(current.id).length > 0 || store.children(current.id).length > 0) {
          conflicts.push(undoConflict(w, key, expected, 'the board holds work added after the batch'))
          continue
        }
        const n: Board = snapshot ? { ...snapshot, version: current.version } : { ...current }
        n.deleted = true
        w.commitBoard(n, current)
      }
    } else if (step.type === 'item') {
      const current = store.item(key.id, true)
      if (!current) continue
      const snapshot = step.target
      if (snapshot && !snapshot.deleted) {
        const n = copyItem(snapshot, { version: current.version })
        if (!store.board(n.boardId)) {
          conflicts.push(undoConflict(w, key, expected, 'its board no longer exists'))
          continue
        }
        if (n.parentItemId != null) {
          const column = store.item(n.parentItemId)
          if (!column || column.boardId !== n.boardId || column.kind !== 'column') n.parentItemId = null
        }
        w.commitItem(n, current)
      } else if (!current.deleted) {
        // Remove like a normal delete: connections made to it later go too, cards put in it are released.
        const result = deleteItem(w, current, false)
        for (const id of result.connections) {
          if (!last.has(refKey({ entity: 'connection', id }))) cascaded.push({ entity: 'connection', id })
        }
        if (snapshot) {
          const before = store.item(current.id, true)
          // Also put back the other fields the batch changed (it only deleted/restored it).
          if (before) w.commitItem(copyItem(snapshot, { version: before.version, deleted: true }), before)
        }
      }
    } else if (step.type === 'folder') {
      const current = store.folder(key.id, true)
      if (!current) continue
      const snapshot = step.target
      if (snapshot && !snapshot.deleted) {
        const n: Folder = { ...snapshot, version: current.version }
        const p = n.parentId
        if (p != null) {
          const inside = store.folderDescendantIds(n.id)
          if (p === n.id || inside.includes(p)) {
            conflicts.push(undoConflict(w, key, expected, 'restoring the parent would create a cycle'))
            continue
          }
          if (!store.folder(p)) {
            conflicts.push(undoConflict(w, key, expected, 'its parent folder no longer exists'))
            continue
          }
        }
        w.commitFolder(n, current)
      } else if (!current.deleted) {
        if (store.boardsInFolder(current.id).length > 0 || store.childFolders(current.id).length > 0) {
          conflicts.push(undoConflict(w, key, expected, 'the folder holds work added after the batch'))
          continue
        }
        const n: Folder = snapshot ? { ...snapshot, version: current.version } : { ...current }
        n.deleted = true
        w.commitFolder(n, current)
      }
    } else {
      const current = store.connection(key.id, true)
      if (!current) continue
      const snapshot = step.target
      if (snapshot && !snapshot.deleted) {
        const n: Connection = { ...snapshot, version: current.version }
        const from = store.item(n.fromId)
        const to = store.item(n.toId)
        if (!from || !to || from.boardId !== n.boardId || to.boardId !== n.boardId) {
          conflicts.push(undoConflict(w, key, expected, 'a connected card no longer exists on the board'))
          continue
        }
        w.commitConnection(n, current)
      } else if (!current.deleted) {
        const n: Connection = snapshot ? { ...snapshot, version: current.version } : { ...current }
        n.deleted = true
        w.commitConnection(n, current)
      }
    }
    restored.push(key)
  }
  const status: BatchStatus = restored.length === 0 && conflicts.length > 0 ? target.status : 'undone'
  if (status !== target.status) w.setStatus(status, target.id)
  if (w.intent == null) w.intent = `undo ${target.id}` + (target.intent != null ? `: ${target.intent}` : '')
  return {
    undoneBatchId: target.id, undoBatchId: w.recordedChangeCount > 0 ? w.batchId : null, restored, conflicts, cascaded, status,
  }
}

/**
 * Order in which undo applies its steps: first everything that comes back or changes (boards parents-first,
 * then columns, cards and connections), then everything that goes away (connections, cards, columns, then
 * boards children-first). Ties keep the reverse-seq order of `steps`.
 */
function applyOrder(steps: UndoStep[]): UndoStep[] {
  const parentOf = new Map<string, string>()
  const folderParentOf = new Map<string, string>()
  for (const step of steps) {
    if (step.type === 'board') {
      const p = stepRemoves(step) ? step.current.parentId : step.target?.parentId ?? null
      if (p != null) parentOf.set(step.current.id, p)
    }
    if (step.type === 'folder') {
      const p = stepRemoves(step) ? step.current.parentId : step.target?.parentId ?? null
      if (p != null) folderParentOf.set(step.current.id, p)
    }
  }
  const depth = (id: string, parents: ReadonlyMap<string, string>): number => {
    let d = 0
    let node = id
    const seen = new Set<string>([id])
    for (;;) {
      const p = parents.get(node)
      if (p == null || seen.has(p)) break
      seen.add(p)
      d++
      node = p
    }
    return d
  }
  const keyed = steps.map((step, index) => {
    let boardDepth = 0
    if (step.type === 'board') boardDepth = stepRemoves(step) ? -depth(step.current.id, parentOf) : depth(step.current.id, parentOf)
    if (step.type === 'folder') {
      boardDepth = stepRemoves(step) ? -depth(step.current.id, folderParentOf) : depth(step.current.id, folderParentOf)
    }
    return { step, key: [stepRemoves(step) ? 1 : 0, phaseRank(step), boardDepth, index] }
  })
  keyed.sort((a, b) => {
    for (let k = 0; k < a.key.length; k++) {
      const r = a.key[k] - b.key[k]
      if (r !== 0) return r
    }
    return 0
  })
  return keyed.map((k) => k.step)
}

function undoConflict(w: Writer, key: EntityRef, expected: number, reason: string): UndoConflict {
  const store = w.store
  const row: { version: number; updatedBy: string } | null =
    key.entity === 'board' ? store.board(key.id, true)
      : key.entity === 'item' ? store.item(key.id, true)
        : key.entity === 'folder' ? store.folder(key.id, true)
          : store.connection(key.id, true)
  return {
    entity: key.entity, entityId: key.id, expectedVersion: expected, currentVersion: row ? row.version : null,
    currentUpdatedBy: row ? row.updatedBy : null, reason,
  }
}

/**
 * Version conflict: the entity is gone, or its version is higher than the one the batch left.
 * Pass 1 ignores it when `UndoState` says the current row is the state the batch left.
 */
function conflict(key: EntityRef, expected: number, currentVersion: number | null, by: string | null): UndoConflict | null {
  if (currentVersion == null) {
    return { entity: key.entity, entityId: key.id, expectedVersion: expected, currentVersion: null, currentUpdatedBy: null, reason: 'entity no longer exists' }
  }
  if (currentVersion > expected) {
    return {
      entity: key.entity, entityId: key.id, expectedVersion: expected, currentVersion, currentUpdatedBy: by,
      reason: `modified after the batch by ${by ?? 'unknown'}`,
    }
  }
  return null
}

/** Accepts a `pending` batch (only the user can). */
export function acceptBatch(w: Writer, batchId: string): Batch {
  const b = batch(w.store, batchId)
  if (!b) throw LienzoError.notFound('batch', batchId)
  if (w.isAgent) {
    throw new LienzoError(
      'readonly', 'only the user can accept pending batches', 'ask the user to accept it in the Lienzo app (activity panel)',
    )
  }
  if (b.status !== 'pending') throw LienzoError.invalid(`batch ${batchId} is ${b.status}, not pending`)
  w.setStatus('applied', b.id)
  return { ...b, status: 'applied' }
}

/** Discards a `pending` batch: undoes it and marks it `discarded`. */
export function discardBatch(w: Writer, batchId: string): UndoReport {
  const b = batch(w.store, batchId)
  if (!b) throw LienzoError.notFound('batch', batchId)
  if (b.status !== 'pending') throw LienzoError.invalid(`batch ${batchId} is ${b.status}, not pending`)
  if (w.intent == null) w.intent = `discard ${b.id}` + (b.intent != null ? `: ${b.intent}` : '')
  const report = undoBatch(w, batchId)
  w.setStatus('discarded', b.id)
  report.status = 'discarded'
  return report
}

/**
 * Compares a current row with the row a batch left (its last `after`), ignoring bookkeeping
 * (`version`, `updatedAt`, `updatedBy`, `createdAt`). Later changes that were all reverted since
 * (their batches undone) bump the version but leave this state, so undoing the earlier batch is no
 * conflict. Cards inside a column also ignore x/y: the column stacks them (`layoutColumn`) without
 * recording a change.
 */
export const UndoState = {
  sameBoard(current: Board | null, after: Board | null): boolean {
    if (!current || !after) return false
    return boardEquals(
      { ...after, version: current.version, updatedAt: current.updatedAt, updatedBy: current.updatedBy, createdAt: current.createdAt },
      current,
    )
  },

  sameItem(current: Item | null, after: Item | null): boolean {
    if (!current || !after) return false
    const a = copyItem(after, {
      version: current.version, updatedAt: current.updatedAt, updatedBy: current.updatedBy, createdAt: current.createdAt,
    })
    if (a.parentItemId != null && a.parentItemId === current.parentItemId && !a.deleted) {
      a.x = current.x
      a.y = current.y
    }
    return itemEquals(a, current)
  },

  sameConnection(current: Connection | null, after: Connection | null): boolean {
    if (!current || !after) return false
    return connectionEquals(
      { ...after, version: current.version, updatedAt: current.updatedAt, updatedBy: current.updatedBy, createdAt: current.createdAt },
      current,
    )
  },
  sameFolder(current: Folder | null, after: Folder | null): boolean {
    if (!current || !after) return false
    return folderEquals(
      { ...after, version: current.version, updatedAt: current.updatedAt, updatedBy: current.updatedBy, createdAt: current.createdAt },
      current,
    )
  },
}

/**
 * A link preview written late into a batch: a preview fill continuing the card's creation (or its redo) after
 * another batch had already changed the card (the user moved it while the preview loaded). Undo treats it as part of
 * the card's state, not as a later edit.
 */
export interface PreviewFill {
  batchId: string
  before: Item
  after: Item
}

const PREVIEW_CONTENT_KEYS = [
  'title', 'summary', 'siteName', 'imageURL', 'imageAssetId', 'iconAssetId', 'contentType', 'channel', 'videoId',
] as const

export const PreviewFill = {
  /**
   * `b` with the fields a preview writes (kind, width and the preview fields of the content) taken from `a`; with
   * `reference`, only the fields where `a` differs from it.
   */
  copyPreviewFields(a: Item, b: Item, reference: Item | null = null): Item {
    const out = copyItem(b)
    if (!(reference && reference.kind === a.kind)) out.kind = a.kind
    if (!(reference && reference.w === a.w)) out.w = a.w
    const content = out.content as unknown as { [k: string]: unknown }
    for (const k of PREVIEW_CONTENT_KEYS) {
      const value = a.content[k] ?? null
      if (reference && (reference.content[k] ?? null) === value) continue
      if (value == null) delete content[k]
      else content[k] = value
    }
    return out
  },

  /** True when `before` → `after` changed nothing but preview fields (and bookkeeping). */
  isPreviewOnly(before: Item, after: Item): boolean {
    const b = PreviewFill.copyPreviewFields(after, before)
    b.version = after.version
    b.updatedAt = after.updatedAt
    b.updatedBy = after.updatedBy
    b.createdAt = after.createdAt
    return itemEquals(b, after)
  },

  /** `item` with the fields `fill` changed set to the values it wrote. */
  replay(fill: PreviewFill, item: Item): Item {
    return PreviewFill.copyPreviewFields(fill.after, item, fill.before)
  },
}

/**
 * Late preview fills of a card, by seq: updates that change only preview fields, recorded into a batch that had an
 * earlier change on the card with a change of another batch in between, whose batch is still applied or pending.
 */
export function latePreviewFills(store: LienzoStore, itemId: string): Map<number, PreviewFill> {
  const all = store.db.query("SELECT * FROM changes WHERE entity = 'item' AND entity_id = ? ORDER BY seq", itemId).map(changeFromRow)
  const lastIndex = new Map<string, number>()
  const fills = new Map<number, PreviewFill>()
  const live = new Map<string, boolean>()
  all.forEach((c, i) => {
    const previous = lastIndex.get(c.batchId)
    lastIndex.set(c.batchId, i)
    if (c.op !== 'update' || previous === undefined || i <= previous + 1) return
    const b = decodeOrNull(c.before, itemFromJson)
    const a = decodeOrNull(c.after, itemFromJson)
    if (!b || !a) return
    if (!PreviewFill.isPreviewOnly(b, a)) return
    let isLive = live.get(c.batchId)
    if (isLive === undefined) {
      const status = batch(store, c.batchId)?.status
      isLive = status === 'applied' || status === 'pending'
      live.set(c.batchId, isLive)
    }
    if (isLive) fills.set(c.seq, { batchId: c.batchId, before: b, after: a })
  })
  return fills
}
