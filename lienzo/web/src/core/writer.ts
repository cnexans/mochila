// Port of LienzoCore `Writer.swift` / `Writer.kt`.
import type { SqliteDatabase } from './database'
import { LienzoError } from './errors'
import { Geometry } from './geometry'
import type { Placement } from './geometry'
import { Actor, IdGenerator } from './identifiers'
import type { JsonValue } from './json'
import { encodeJson } from './json'
import { MarkdownText } from './markdownText'
import type {
  Batch, BatchStatus, Board, BoardPermission, ChangeOp, Connection, ConnectionPoint, EntityType, Folder, Item, Link,
} from './models'
import {
  MAX_CONNECTION_POINTS, boardPermissionStrictness, boardToJson, connectionToJson, contentEquals, contentToJson, copyItem, folderToJson,
  itemToJson,
} from './models'
import type { LienzoStore } from './store'
import { BOARD_COLUMNS, CONNECTION_COLUMNS, FOLDER_COLUMNS, ITEM_COLUMNS, itemFromRow } from './store'
import { LienzoClock, titleKey } from './swiftText'
import { recordTrash } from './trash'
import { position } from './writerOps'

/**
 * An explicitly given value for a patch field whose new value may itself be null (Swift `T??`):
 * a `Some<T | null>` field that is absent means "unchanged"; `{ value: null }` means "clear".
 */
export interface Some<T> {
  value: T
}

export function some<T>(value: T): Some<T> {
  return { value }
}

/** Structural equality of two boards (every field). */
export function boardEquals(a: Board, b: Board): boolean {
  return a.id === b.id && a.title === b.title && a.parentId === b.parentId && a.permission === b.permission &&
    a.folderId === b.folderId && a.createdAt === b.createdAt && a.updatedAt === b.updatedAt && a.updatedBy === b.updatedBy &&
    a.version === b.version && a.deleted === b.deleted
}

/** Structural equality of two folders (every field). */
export function folderEquals(a: Folder, b: Folder): boolean {
  return a.id === b.id && a.title === b.title && a.parentId === b.parentId && a.createdAt === b.createdAt &&
    a.updatedAt === b.updatedAt && a.updatedBy === b.updatedBy && a.version === b.version && a.deleted === b.deleted
}

/** Structural equality of two cards (every field, content included). */
export function itemEquals(a: Item, b: Item): boolean {
  return a.id === b.id && a.boardId === b.boardId && a.kind === b.kind && a.x === b.x && a.y === b.y && a.w === b.w &&
    a.h === b.h && a.z === b.z && a.color === b.color && a.parentItemId === b.parentItemId && a.sortIndex === b.sortIndex &&
    contentEquals(a.content, b.content) && a.createdAt === b.createdAt && a.updatedAt === b.updatedAt &&
    a.updatedBy === b.updatedBy && a.version === b.version && a.deleted === b.deleted
}

function pointsEqual(a: ConnectionPoint[] | null, b: ConnectionPoint[] | null): boolean {
  if (a === b) return true
  return a != null && b != null && a.length === b.length && a.every((p, i) => p.x === b[i].x && p.y === b[i].y)
}

/** Points as stored: finite, within the coordinate limit, at most `MAX_CONNECTION_POINTS`; null when there are none. */
function normalizedPoints(points: ConnectionPoint[] | null): ConnectionPoint[] | null {
  if (!points || points.length === 0) return null
  const clamp = (v: number) =>
    (Number.isFinite(v) && v !== 0 ? Math.min(Math.max(v, -Geometry.MAX_COORDINATE), Geometry.MAX_COORDINATE) : 0)
  return points.slice(0, MAX_CONNECTION_POINTS).map((p) => ({ x: clamp(p.x), y: clamp(p.y) }))
}

/** Structural equality of two connections (every field). */
export function connectionEquals(a: Connection, b: Connection): boolean {
  return a.id === b.id && a.boardId === b.boardId && a.fromId === b.fromId && a.toId === b.toId && a.label === b.label &&
    a.color === b.color && a.style === b.style && a.shape === b.shape && pointsEqual(a.points, b.points) && a.createdAt === b.createdAt && a.updatedAt === b.updatedAt &&
    a.updatedBy === b.updatedBy && a.version === b.version && a.deleted === b.deleted
}

/** A column this write placed automatically, with its placement and the position it gave. */
export interface AutoPlacedColumn {
  placement: Placement
  x: number
  y: number
}

/**
 * The write context of one batch (port of LienzoCore's `Writer`). Obtained from `LienzoStore.write`; every
 * entity change goes through the `commit` primitives, which bump versions, record the change log, check
 * agent permissions and keep the links/FTS indexes current. The operations (`addItem`, `moveItems`, `undoBatch`…)
 * are free functions taking the writer as their first argument.
 */
export class Writer {
  readonly batchId: string
  /** Existing batch this write records into (`LienzoStore.write` with `continuing`). */
  continuedBatch: Batch | null = null
  readonly isAgent: boolean
  changeCount = 0
  readonly touchedBoards = new Set<string>()
  /**
   * Boards (sync documents) whose synced rows this write changed: recorded in `sync_dirty` by `finish` while sync
   * tracking is on. Column-child x/y (`layoutColumn`) and the derived indexes never add to it.
   */
  readonly syncDirtyBoards = new Set<string>()
  /** False for a sync apply: what it writes is the received revision, never a local edit, so no board is marked dirty. */
  tracksSyncChanges = true
  /** Entities this write soft-deleted, in order: `finish` groups them into trash entries (`recordTrash`). */
  deletedInWrite: Array<[EntityType, string]> = []
  /**
   * While > 0, deletions are bookkeeping, not the user's (the board card a board move takes off its old parent):
   * they never reach the trash.
   */
  untrashedDepth = 0
  private pendingByPermission = false
  undoOf: string | null = null
  modifiedOtherRows = false
  storedBatch: Batch | null = null
  private readonly permissionCache = new Map<string, BoardPermission>()
  /** `titleKey`s (old and new) of boards/cards created, renamed, deleted or moved in this write. */
  private readonly changedTitles = new Set<string>()
  /** Ids of boards/cards created, deleted or moved in this write (deep links mentioning them are re-resolved). */
  private readonly changedIds = new Set<string>()
  /** Set when a board was reparented: path-based wiki links (`[[/A/B]]`) of every note are re-resolved. */
  private refreshAllWikiLinks = false
  /** While > 0, derived bookkeeping writes skip permission checks. */
  private maintenanceDepth = 0
  /** While > 0, the writer is reverting a `pending` batch: those restores do not make this batch pending. */
  private revertingPendingDepth = 0
  /**
   * Columns this write placed automatically (no explicit x/y), with their placement and the position it gave.
   * Cards added to such a column in the same write grow it downward, so it is re-placed whenever it would
   * overlap other cards (`reflowAutoPlacedColumn`).
   */
  readonly autoPlacedColumns = new Map<string, AutoPlacedColumn>()

  constructor(readonly store: LienzoStore, readonly actor: string, public intent: string | null, continuing: string | null = null) {
    this.batchId = continuing ?? IdGenerator.make()
    this.isAgent = Actor.isAgent(actor)
  }

  get db(): SqliteDatabase {
    return this.store.db
  }

  /** True when this write will be stored as `pending` (agent touching a `confirm` board). */
  get isPending(): boolean {
    return this.pendingByPermission
  }

  /** Number of changes recorded so far in this write. */
  get recordedChangeCount(): number {
    return this.changeCount
  }

  get didModify(): boolean {
    return this.changeCount > 0 || this.modifiedOtherRows
  }

  // MARK: - Permissions

  permission(boardId: string): BoardPermission {
    let p = this.permissionCache.get(boardId)
    if (p === undefined) {
      p = this.store.board(boardId, true)?.permission ?? 'free'
      this.permissionCache.set(boardId, p)
    }
    return p
  }

  /** Throws `readonly` when an agent writes to a read-only board; marks the batch pending for `confirm` boards. */
  checkWritable(boardId: string): void {
    if (!this.isAgent || this.maintenanceDepth !== 0) return
    switch (this.permission(boardId)) {
      case 'free': break
      case 'confirm':
        if (this.revertingPendingDepth === 0) this.pendingByPermission = true
        break
      case 'readonly': {
        const title = this.store.board(boardId, true)?.title ?? boardId
        throw new LienzoError(
          'readonly', `board '${title}' (${boardId}) is read-only for agents`,
          'ask the user to change it in the Lienzo app (Actividad ▸ Permisos)',
        )
      }
    }
  }

  /**
   * Agents may only make a live board stricter (free → confirm → readonly). Every board write checks it, not
   * only `setPermission`: an agent undoing (or discarding) a batch that made the board stricter would otherwise
   * switch the user's confirmation off. Throws `readonly`.
   */
  checkPermissionChange(before: Board, after: Board): void {
    if (!this.isAgent || this.maintenanceDepth !== 0 || before.deleted || after.deleted) return
    if (boardPermissionStrictness[after.permission] >= boardPermissionStrictness[before.permission]) return
    throw new LienzoError(
      'readonly',
      `only the user can relax the permission of board '${before.title}' (${before.permission} → ${after.permission})`,
      'ask the user to change it in the Lienzo app (Actividad ▸ Permisos)',
    )
  }

  maintenance<T>(body: () => T): T {
    this.maintenanceDepth++
    try {
      return body()
    } finally {
      this.maintenanceDepth--
    }
  }

  /** Runs deletions that are bookkeeping of another change (see `untrashedDepth`). */
  untrashed<T>(body: () => T): T {
    this.untrashedDepth++
    try {
      return body()
    } finally {
      this.untrashedDepth--
    }
  }

  revertingPending<T>(body: () => T): T {
    this.revertingPendingDepth++
    try {
      return body()
    } finally {
      this.revertingPendingDepth--
    }
  }

  // MARK: - Commit primitives

  private op(beforeDeleted: boolean | null, afterDeleted: boolean): ChangeOp {
    if (beforeDeleted == null) return 'create'
    if (!beforeDeleted && afterDeleted) return 'delete'
    if (beforeDeleted && !afterDeleted) return 'create'
    return 'update'
  }

  private record(entity: EntityType, id: string, boardId: string | null, op: ChangeOp, before: JsonValue | null, after: JsonValue): void {
    this.db.run(
      'INSERT INTO changes (batch_id, board_id, entity, entity_id, op, actor, "before", "after", at)\nVALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
      this.batchId, boardId, entity, id, op, this.actor, before == null ? null : encodeJson(before), encodeJson(after),
      LienzoClock.now(),
    )
    this.changeCount++
    // Undo and discard of pending work revert creations: those are not user deletions and never reach the trash.
    if (op === 'delete' && this.undoOf == null && this.revertingPendingDepth === 0 && this.untrashedDepth === 0) {
      this.deletedInWrite.push([entity, id])
    }
  }

  /** Writes a board (`before` = its current row, null for a new one); unchanged boards are returned as they are. */
  commitBoard(given: Board, before: Board | null): Board {
    // A board inside another board is never in a folder (`Board.folderId`).
    const board: Board = given.parentId != null ? { ...given, folderId: null } : given
    if (before) {
      this.checkWritable(before.id)
      this.checkPermissionChange(before, board)
      const cmp: Board = { ...board, version: before.version, updatedAt: before.updatedAt, updatedBy: before.updatedBy }
      if (boardEquals(cmp, before)) return before
    }
    const b: Board = { ...board, version: (before?.version ?? 0) + 1, updatedAt: LienzoClock.now(), updatedBy: this.actor }
    this.db.run(
      `INSERT INTO boards (${BOARD_COLUMNS}) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)\n` +
        'ON CONFLICT(id) DO UPDATE SET title = excluded.title, parent_id = excluded.parent_id,\n' +
        '  permission = excluded.permission, created_at = excluded.created_at, updated_at = excluded.updated_at,\n' +
        '  updated_by = excluded.updated_by, version = excluded.version, deleted = excluded.deleted,\n' +
        '  folder_id = excluded.folder_id',
      b.id, b.title, b.parentId, b.permission, b.createdAt, b.updatedAt, b.updatedBy, b.version, b.deleted, b.folderId,
    )
    this.record('board', b.id, b.id, this.op(before ? before.deleted : null, b.deleted), before ? boardToJson(before) : null, boardToJson(b))
    this.permissionCache.set(b.id, b.permission)
    this.touchedBoards.add(b.id)
    // The folder is local organization (not in sync documents): a change of folder alone marks nothing dirty.
    const synced: Board = {
      ...b, folderId: before ? before.folderId : null, version: before?.version ?? 0, updatedAt: before?.updatedAt ?? b.updatedAt,
      updatedBy: before?.updatedBy ?? b.updatedBy,
    }
    if (!before || !boardEquals(synced, before)) this.syncDirtyBoards.add(b.id)
    if (b.parentId != null) this.touchedBoards.add(b.parentId)
    if (before?.parentId != null) this.touchedBoards.add(before.parentId)
    if (!before || before.title !== b.title || before.deleted !== b.deleted) {
      if (before) this.changedTitles.add(titleKey(before.title))
      this.changedTitles.add(titleKey(b.title))
      this.changedIds.add(b.id)
    }
    if (before && before.parentId !== b.parentId) this.refreshAllWikiLinks = true
    this.reindexBoard(b)
    if (before?.title !== b.title || before?.deleted !== b.deleted) {
      // Board/ref cards display the target board title.
      for (const card of this.cardsLinking(b.id)) this.reindexSearch(card)
    }
    return b
  }

  /**
   * Writes a folder row (insert or update), bumping version and recording the change (entity `folder`, no board).
   * `before` must be the current row (null for a new folder). Folders have no permission: any actor may write them.
   */
  commitFolder(folder: Folder, before: Folder | null): Folder {
    if (before) {
      const cmp: Folder = { ...folder, version: before.version, updatedAt: before.updatedAt, updatedBy: before.updatedBy }
      if (folderEquals(cmp, before)) return before
    }
    const f: Folder = { ...folder, version: (before?.version ?? 0) + 1, updatedAt: LienzoClock.now(), updatedBy: this.actor }
    this.db.run(
      `INSERT INTO folders (${FOLDER_COLUMNS}) VALUES (?, ?, ?, ?, ?, ?, ?, ?)\n` +
        'ON CONFLICT(id) DO UPDATE SET title = excluded.title, parent_id = excluded.parent_id,\n' +
        '  created_at = excluded.created_at, updated_at = excluded.updated_at, updated_by = excluded.updated_by,\n' +
        '  version = excluded.version, deleted = excluded.deleted',
      f.id, f.title, f.parentId, f.createdAt, f.updatedAt, f.updatedBy, f.version, f.deleted,
    )
    this.record('folder', f.id, null, this.op(before ? before.deleted : null, f.deleted), before ? folderToJson(before) : null, folderToJson(f))
    return f
  }

  /** Writes a card (`before` = its current row, null for a new one); unchanged cards are returned as they are. */
  commitItem(item: Item, before: Item | null): Item {
    this.checkWritable(item.boardId)
    if (before) {
      if (before.boardId !== item.boardId) this.checkWritable(before.boardId)
      const cmp = copyItem(item, { version: before.version, updatedAt: before.updatedAt, updatedBy: before.updatedBy })
      if (itemEquals(cmp, before)) return before
    }
    const i = copyItem(item, { version: (before?.version ?? 0) + 1, updatedAt: LienzoClock.now(), updatedBy: this.actor })
    const content = encodeJson(contentToJson(i.content))
    this.db.run(
      `INSERT INTO items (${ITEM_COLUMNS}) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)\n` +
        'ON CONFLICT(id) DO UPDATE SET board_id = excluded.board_id, kind = excluded.kind, x = excluded.x,\n' +
        '  y = excluded.y, w = excluded.w, h = excluded.h, z = excluded.z, color = excluded.color,\n' +
        '  parent_item_id = excluded.parent_item_id, sort_index = excluded.sort_index, content = excluded.content,\n' +
        '  created_at = excluded.created_at, updated_at = excluded.updated_at, updated_by = excluded.updated_by,\n' +
        '  version = excluded.version, deleted = excluded.deleted',
      i.id, i.boardId, i.kind, i.x, i.y, i.w, i.h, i.z, i.color, i.parentItemId, i.sortIndex, content,
      i.createdAt, i.updatedAt, i.updatedBy, i.version, i.deleted,
    )
    // Cards in a column sit where the column stacks them: keep their stored x/y in step (see `layoutColumn`).
    const columns: string[] = []
    if (i.kind === 'column') columns.push(i.id)
    if (i.parentItemId != null) columns.push(i.parentItemId)
    if (before?.parentItemId != null && before.parentItemId !== i.parentItemId) columns.push(before.parentItemId)
    for (const columnId of columns) this.layoutColumn(columnId)
    if (i.parentItemId != null && !i.deleted && this.autoPlacedColumns.has(i.parentItemId)) this.reflowAutoPlacedColumn(i.parentItemId)
    if (i.parentItemId != null && !i.deleted) {
      const row = this.db.queryOne('SELECT x, y FROM items WHERE id = ?', i.id)
      if (row) {
        i.x = row.double('x') ?? i.x
        i.y = row.double('y') ?? i.y
      }
    }
    this.record('item', i.id, i.boardId, this.op(before ? before.deleted : null, i.deleted), before ? itemToJson(before) : null, itemToJson(i))
    this.touchedBoards.add(i.boardId)
    if (before) this.touchedBoards.add(before.boardId)
    this.syncDirtyBoards.add(i.boardId)
    if (before) this.syncDirtyBoards.add(before.boardId)
    const oldTitle = before ? this.store.displayTitle(before) : null
    const newTitle = this.store.displayTitle(i)
    if (!before || oldTitle !== newTitle || before.deleted !== i.deleted || before.boardId !== i.boardId) {
      if (oldTitle != null) this.changedTitles.add(titleKey(oldTitle))
      this.changedTitles.add(titleKey(newTitle))
      this.changedIds.add(i.id)
    }
    this.reindexItem(i, oldTitle)
    if (oldTitle != null && oldTitle !== newTitle) {
      // Ref cards pointing at this card display its title.
      const refs = this.db.query(
        `SELECT ${ITEM_COLUMNS} FROM items WHERE deleted = 0 AND kind = 'ref' AND json_extract(content, '$.linkedItemId') = ?`, i.id,
      )
      for (const ref of refs) this.reindexSearch(itemFromRow(ref))
    }
    if (before && before.kind === 'board') {
      const old = before.content.linkedBoardId
      if (old != null && old !== i.content.linkedBoardId) this.reindexChildLink(old)
    }
    if (before && before.boardId !== i.boardId && !i.deleted) this.retargetRefs(i)
    return i
  }

  /**
   * Stores the stacked positions (`Geometry.columnChildPositions`) of the cards of a live column, so reads and
   * exports report where they are drawn after the column moves, resizes or its cards change. Derived values
   * (like the links index): updated in place without a version bump or change record, so moving a column never
   * turns the undo of an earlier batch that added its cards into a conflict.
   */
  layoutColumn(columnId: string): void {
    const column = this.store.item(columnId)
    if (!column || column.kind !== 'column') return
    const children = this.store.columnChildren(columnId)
    for (const p of Geometry.columnChildPositions(column, children)) {
      const child = children.find((c) => c.id === p.id)
      if (!child) continue
      if (child.x === p.x && child.y === p.y) continue
      this.db.run('UPDATE items SET x = ?, y = ? WHERE id = ?', p.x, p.y, child.id)
    }
  }

  /**
   * Re-places a column this write auto-placed once its cards make it overlap other cards: auto placement sized it
   * by its height when it was created (empty = 120), and the cards added to it since grow it downward. It keeps
   * its slot while it still fits; a column moved explicitly in this write is left alone.
   */
  reflowAutoPlacedColumn(columnId: string): void {
    const placed = this.autoPlacedColumns.get(columnId)
    if (!placed) return
    const column = this.store.item(columnId)
    if (!column || column.kind !== 'column' || column.parentItemId != null || column.x !== placed.x || column.y !== placed.y) {
      this.autoPlacedColumns.delete(columnId)
      return
    }
    const h = Geometry.columnHeight(column, this.store.columnChildren(column.id))
    const occupied = [...Geometry.frames(this.store.items(column.boardId))].filter(([id]) => id !== column.id).map(([, r]) => r)
    if (Geometry.overlaps({ x: column.x, y: column.y, w: column.w, h }, occupied) == null) return
    let placement = placed.placement
    if (placement.type === 'near' && this.store.item(placement.itemId)?.boardId !== column.boardId) placement = { type: 'auto' }
    const pos = position(this, column.w, h, column.boardId, placement, new Set([column.id]))
    this.autoPlacedColumns.set(columnId, { placement: placed.placement, x: pos.x, y: pos.y })
    this.commitItem(copyItem(column, { x: pos.x, y: pos.y }), column)
  }

  /** Ref cards pointing at a card that changed board follow it (maintenance write). */
  private retargetRefs(card: Item): void {
    const refs = this.db
      .query(
        `SELECT ${ITEM_COLUMNS} FROM items WHERE deleted = 0 AND kind = 'ref'\n  AND json_extract(content, '$.linkedItemId') = ?`, card.id,
      )
      .map(itemFromRow)
    for (const ref of refs) {
      if (ref.content.linkedBoardId === card.boardId) continue
      const n = copyItem(ref)
      n.content.linkedBoardId = card.boardId
      this.maintenance(() => this.commitItem(n, ref))
    }
  }

  /** Writes a connection (`before` = its current row, null for a new one). */
  commitConnection(given: Connection, before: Connection | null): Connection {
    this.checkWritable(given.boardId)
    const connection: Connection = { ...given, points: normalizedPoints(given.points) }
    if (before) {
      const cmp: Connection = { ...connection, version: before.version, updatedAt: before.updatedAt, updatedBy: before.updatedBy }
      if (connectionEquals(cmp, before)) return before
    }
    const c: Connection = { ...connection, version: (before?.version ?? 0) + 1, updatedAt: LienzoClock.now(), updatedBy: this.actor }
    this.db.run(
      `INSERT INTO connections (${CONNECTION_COLUMNS}) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)\n` +
        'ON CONFLICT(id) DO UPDATE SET board_id = excluded.board_id, from_id = excluded.from_id, to_id = excluded.to_id,\n' +
        '  label = excluded.label, color = excluded.color, style = excluded.style, shape = excluded.shape,\n' +
        '  points = excluded.points, created_at = excluded.created_at,\n' +
        '  updated_at = excluded.updated_at, updated_by = excluded.updated_by, version = excluded.version,\n' +
        '  deleted = excluded.deleted',
      c.id, c.boardId, c.fromId, c.toId, c.label, c.color, c.style, c.shape,
      c.points ? encodeJson(c.points.map((p) => ({ x: p.x, y: p.y }))) : null, c.createdAt, c.updatedAt, c.updatedBy,
      c.version, c.deleted,
    )
    this.record(
      'connection', c.id, c.boardId, this.op(before ? before.deleted : null, c.deleted),
      before ? connectionToJson(before) : null, connectionToJson(c),
    )
    this.touchedBoards.add(c.boardId)
    this.syncDirtyBoards.add(c.boardId)
    if (before) this.syncDirtyBoards.add(before.boardId)
    this.reindexConnections(c.fromId)
    if (before && before.fromId !== c.fromId) this.reindexConnections(before.fromId)
    return c
  }

  setStatus(status: BatchStatus, batchId: string): void {
    this.db.run('UPDATE batches SET status = ? WHERE id = ?', status, batchId)
    this.modifiedOtherRows = true
    // Accepting (or discarding) a pending batch changes the approved state sync exports for its boards.
    const rows = this.db.query(
      'SELECT board_id AS b FROM changes WHERE batch_id = ? AND board_id IS NOT NULL\n' +
        'UNION SELECT json_extract("before", \'$.boardId\') FROM changes WHERE batch_id = ? AND entity != \'board\'',
      batchId, batchId,
    )
    for (const row of rows) {
      const b = row.string('b')
      if (b != null) this.syncDirtyBoards.add(b)
    }
  }

  /**
   * Records this write's dirty boards under one new generation (`sync_generation`), only while sync tracking is
   * enabled: stores that never enable sync keep the v2 tables empty.
   */
  private recordSyncDirty(): void {
    if (this.syncDirtyBoards.size === 0) return
    try {
      if (!this.tracksSyncChanges) return
      if (this.db.scalarInt('SELECT enabled FROM sync_tracking WHERE id = 1') === 0) return
      this.db.run('UPDATE sync_generation SET generation = generation + 1 WHERE id = 1')
      const generation = this.db.queryOne('SELECT generation FROM sync_generation WHERE id = 1')?.long('generation') ?? 0
      for (const board of [...this.syncDirtyBoards].sort()) {
        this.db.run(
          'INSERT INTO sync_dirty (board_id, generation) VALUES (?, ?)\n' +
            'ON CONFLICT(board_id) DO UPDATE SET generation = excluded.generation',
          board, generation,
        )
      }
    } finally {
      this.syncDirtyBoards.clear()
    }
  }

  finish(): void {
    this.refreshWikiLinks()
    recordTrash(this)
    this.recordSyncDirty()
    if (this.changeCount === 0) return
    const status: BatchStatus = this.pendingByPermission ? 'pending' : 'applied'
    const continued = this.continuedBatch
    if (continued) {
      let b = continued
      if (status === 'pending' && continued.status === 'applied') {
        this.db.run('UPDATE batches SET status = ? WHERE id = ?', 'pending', continued.id)
        b = { ...continued, status: 'pending' }
      }
      this.storedBatch = b
      return
    }
    const batch: Batch = {
      id: this.batchId, actor: this.actor, intent: this.intent, status, createdAt: LienzoClock.now(), undoOf: this.undoOf,
    }
    this.db.run(
      'INSERT INTO batches (id, actor, intent, status, created_at, undo_of) VALUES (?, ?, ?, ?, ?, ?)',
      batch.id, batch.actor, batch.intent, batch.status, batch.createdAt, batch.undoOf,
    )
    this.storedBatch = batch
  }

  // MARK: - Indexing (links + FTS)

  cardsLinking(boardId: string): Item[] {
    return this.db
      .query(
        `SELECT ${ITEM_COLUMNS} FROM items WHERE deleted = 0 AND kind IN ('board', 'ref')\n  AND json_extract(content, '$.linkedBoardId') = ?`,
        boardId,
      )
      .map(itemFromRow)
  }

  reindexBoard(b: Board): void {
    this.reindexChildLink(b.id)
    this.db.run('DELETE FROM boards_fts WHERE board_id = ?', b.id)
    if (!b.deleted) this.db.run('INSERT INTO boards_fts (board_id, title) VALUES (?, ?)', b.id, b.title)
  }

  reindexChildLink(boardId: string): void {
    this.db.run("DELETE FROM links WHERE kind = 'child' AND target_board_id = ?", boardId)
    const b = this.store.board(boardId)
    if (!b || b.parentId == null) return
    const parent = b.parentId
    if (!this.store.board(parent)) return
    const card = this.db
      .queryOne(
        "SELECT id FROM items WHERE board_id = ? AND kind = 'board' AND deleted = 0\n  AND json_extract(content, '$.linkedBoardId') = ? ORDER BY created_at LIMIT 1",
        parent, boardId,
      )
      ?.string('id') ?? null
    this.insert({ sourceBoardId: parent, sourceItemId: card, targetBoardId: boardId, targetItemId: null, kind: 'child' })
  }

  private insert(l: Link): void {
    this.db.run(
      'INSERT INTO links (source_board_id, source_item_id, target_board_id, target_item_id, kind) VALUES (?, ?, ?, ?, ?)',
      l.sourceBoardId, l.sourceItemId, l.targetBoardId, l.targetItemId, l.kind,
    )
  }

  reindexItem(i: Item, _previousTitle: string | null): void {
    this.reindexLinks(i)
    this.reindexSearch(i)
    if (i.kind === 'board' && i.content.linkedBoardId != null) this.reindexChildLink(i.content.linkedBoardId)
    if (i.deleted) this.db.run("DELETE FROM links WHERE kind = 'connection' AND source_item_id = ?", i.id)
  }

  reindexLinks(i: Item): void {
    // Boards the note links to now: tie-breakers so an existing link keeps resolving when another
    // board with the same title appears (see `LienzoStore.resolveWikiBoard`).
    const previousTargets = i.kind === 'note' ? this.store.currentWikiTargetBoards(i.id) : new Set<string>()
    this.db.run("DELETE FROM links WHERE source_item_id = ? AND kind IN ('ref', 'wiki')", i.id)
    if (i.deleted) return
    if (i.kind === 'ref') {
      const target = i.content.linkedBoardId
      if (target != null) {
        this.insert({ sourceBoardId: i.boardId, sourceItemId: i.id, targetBoardId: target, targetItemId: i.content.linkedItemId ?? null, kind: 'ref' })
      }
    } else if (i.kind === 'note') {
      for (const l of this.wikiTargets(i, previousTargets)) this.insert(l)
    }
  }

  wikiTargets(note: Item, preferredBoardIds: ReadonlySet<string> = new Set()): Link[] {
    const text = note.content.text ?? ''
    const seen = new Set<string>()
    const result: Link[] = []
    const add = (board: string, item: string | null) => {
      const key = board + '#' + (item ?? '')
      if (seen.has(key)) return
      seen.add(key)
      result.push({ sourceBoardId: note.boardId, sourceItemId: note.id, targetBoardId: board, targetItemId: item, kind: 'wiki' })
    }
    for (const w of MarkdownText.wikiLinks(text)) {
      const r = this.store.resolveWikiLink(w.board, w.card, note.boardId, preferredBoardIds)
      if (r.type === 'resolved') add(r.boardId, r.itemId)
    }
    for (const d of MarkdownText.deepLinks(text)) {
      if (!this.store.board(d.boardId)) continue
      if (d.itemId != null) {
        const it = this.store.item(d.itemId)
        if (!it || it.boardId !== d.boardId) continue
      }
      add(d.boardId, d.itemId ?? null)
    }
    return result
  }

  reindexSearch(i: Item): void {
    this.db.run('DELETE FROM items_fts WHERE item_id = ?', i.id)
    if (i.deleted) return
    const title = this.store.displayTitle(i)
    const body: string[] = []
    const c = i.content
    switch (i.kind) {
      case 'note':
        body.push(c.text ?? '')
        break
      case 'link':
      case 'video':
        for (const s of [c.url, c.summary, c.siteName]) if (s != null) body.push(s)
        break
      case 'image': {
        const name = c.assetId != null ? this.store.asset(c.assetId)?.originalName : null
        if (name != null) body.push(name)
        break
      }
      default: break
    }
    this.db.run(
      'INSERT INTO items_fts (item_id, board_id, kind, title, body) VALUES (?, ?, ?, ?, ?)',
      i.id, i.boardId, i.kind, title, body.join('\n'),
    )
  }

  reindexConnections(itemId: string): void {
    this.db.run("DELETE FROM links WHERE kind = 'connection' AND source_item_id = ?", itemId)
    for (const row of this.db.query('SELECT board_id, to_id FROM connections WHERE from_id = ? AND deleted = 0', itemId)) {
      const b = row.string('board_id')
      const to = row.string('to_id')
      if (b == null || to == null) continue
      this.insert({ sourceBoardId: b, sourceItemId: itemId, targetBoardId: b, targetItemId: to, kind: 'connection' })
    }
  }

  /** Re-resolves wiki/deep links of notes that may mention a board/card changed in this write. */
  private refreshWikiLinks(): void {
    if (!this.refreshAllWikiLinks && this.changedTitles.size === 0 && this.changedIds.size === 0) return
    const all = this.refreshAllWikiLinks
    const titles = [...this.changedTitles].filter((t) => t.length > 0)
    const ids = [...this.changedIds]
    this.changedTitles.clear()
    this.changedIds.clear()
    this.refreshAllWikiLinks = false
    const notes = this.db
      .query(
        `SELECT ${ITEM_COLUMNS} FROM items WHERE kind = 'note' AND deleted = 0\n  AND (content LIKE '%[[%' OR content LIKE '%lienzo://%')`,
      )
      .map(itemFromRow)
    for (const n of notes) {
      const raw = n.content.text ?? ''
      const text = titleKey(raw)
      if (all || titles.some((t) => text.includes(t)) || ids.some((id) => raw.includes(id))) this.reindexLinks(n)
    }
  }

  // MARK: - Helpers

  nextZ(boardId: string): number {
    return this.db.scalarInt('SELECT COALESCE(MAX(z), 0) FROM items WHERE board_id = ? AND deleted = 0', boardId) + 1
  }
}
