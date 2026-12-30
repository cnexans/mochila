// Port of LienzoCore `Store.swift` / `Store.kt`: the library store with its reads, the reference resolver, wiki link
// resolution, assets and search. The library lives in an in-memory SQLite database plus an `AssetFiles` byte store.
import { AssetInspector, MemoryAssetFiles } from './assets'
import type { AssetFiles } from './assets'
import { SqliteDatabase } from './database'
import type { SqlArg, SqlRow } from './database'
import type { Candidate } from './errors'
import { LienzoError, candidateToJson } from './errors'
import { Actor, IdGenerator } from './identifiers'
import type { JsonObject, JsonValue } from './json'
import { parseJson } from './json'
import { MarkdownText } from './markdownText'
import type {
  Asset, Batch, Board, BoardSnapshot, Change, Connection, ConnectionPoint, EntityType, Folder, Item, ItemContent, ItemKind, Link,
} from './models'
import {
  DeepLink, batchStatusFrom, boardPermissionFrom, boardToJson, changeOpFrom, connectionPointsFromJson, connectionShapeFrom, connectionStyleFrom, contentFromJson,
  entityTypeFrom, folderToJson, intrinsicTitle, itemColorFrom, itemKindDefaultWidth, itemKindFrom, linkKindFrom,
} from './models'
import { Schema } from './schema'
import { LienzoClock, isFoundationAlphanumeric, titleKey, trimSwiftWhitespace, trimSwiftWhitespaceAndNewlines } from './swiftText'
import { batch as batchById } from './batches'
import { Writer } from './writer'

/** Result of `LienzoStore.write`. `batch` is null when nothing was recorded (or for nested writes). */
export interface WriteResult<T> {
  value: T
  batch: Batch | null
  changeCount: number
  boardIds: Set<string>
}

/** What a change listener receives after a committed write (`LienzoStore.subscribe`). */
export interface WriteNotice {
  batch: Batch | null
  changeCount: number
  boardIds: Set<string>
}

/** One entry of `LienzoStore.boardList`. */
export interface BoardListEntry {
  board: Board
  path: string
  depth: number
  itemCount: number
  childCount: number
}

export function boardListEntryToJson(e: BoardListEntry): JsonObject {
  return { board: boardToJson(e.board), path: e.path, depth: e.depth, itemCount: e.itemCount, childCount: e.childCount }
}

/** One row of `LienzoStore.folderList()` (tree order: parents first, siblings by title). */
export interface FolderListEntry {
  folder: Folder
  /** Folder path, e.g. `/Investigación/Papers` (folder titles; a namespace of its own, not a board path). */
  path: string
  /** 0 for folders at the library root. */
  depth: number
  /** Live folders directly inside. */
  folderCount: number
  /** Live boards directly inside. */
  boardCount: number
}

export function folderListEntryToJson(e: FolderListEntry): JsonObject {
  return { folder: folderToJson(e.folder), path: e.path, depth: e.depth, folderCount: e.folderCount, boardCount: e.boardCount }
}

/** A resolved reference. */
export type ResolvedRef =
  | { type: 'root' }
  | { type: 'board'; board: Board }
  | { type: 'item'; item: Item }
  | { type: 'connection'; connection: Connection }

export function resolvedRefId(r: ResolvedRef): string | null {
  switch (r.type) {
    case 'root': return null
    case 'board': return r.board.id
    case 'item': return r.item.id
    case 'connection': return r.connection.id
  }
}

export function resolvedRefBoardId(r: ResolvedRef): string | null {
  switch (r.type) {
    case 'root': return null
    case 'board': return r.board.id
    case 'item': return r.item.boardId
    case 'connection': return r.connection.boardId
  }
}

export type WikiLinkProblem = 'unresolved' | 'ambiguous'

export interface WikiLinkIssue {
  text: string
  board: string
  card: string | null
  problem: WikiLinkProblem
  candidates: Candidate[] | null
}

export function wikiLinkIssueToJson(i: WikiLinkIssue): JsonObject {
  const o: JsonObject = { text: i.text, board: i.board }
  if (i.card != null) o.card = i.card
  o.problem = i.problem
  if (i.candidates != null) o.candidates = i.candidates.map(candidateToJson)
  return o
}

export type WikiLinkResolution =
  | { type: 'resolved'; boardId: string; itemId: string | null }
  | { type: 'unresolved' }
  | { type: 'ambiguous'; candidates: Candidate[] }

/** Structural equality of two resolutions that are both `resolved` (anything else is never equal to a target). */
export function sameResolved(a: WikiLinkResolution, b: WikiLinkResolution): boolean {
  return a.type === 'resolved' && b.type === 'resolved' && a.boardId === b.boardId && a.itemId === b.itemId
}

/** A search result. Item hits carry an FTS snippet with matches between ⟦ and ⟧. */
export interface SearchHit {
  entity: EntityType
  id: string
  boardId: string
  boardPath: string
  kind: ItemKind | null
  title: string
  snippet: string | null
  rank: number
}

export const SearchHitMarks = { MATCH_START: '⟦', MATCH_END: '⟧' } as const

export function searchHitToJson(h: SearchHit): JsonObject {
  const o: JsonObject = { entity: h.entity, id: h.id, boardId: h.boardId, boardPath: h.boardPath }
  if (h.kind != null) o.kind = h.kind
  o.title = h.title
  if (h.snippet != null) o.snippet = h.snippet
  o.rank = h.rank
  return o
}

export const BOARD_COLUMNS = 'id, title, parent_id, permission, created_at, updated_at, updated_by, version, deleted, folder_id'
export const FOLDER_COLUMNS = 'id, title, parent_id, created_at, updated_at, updated_by, version, deleted'
export const ITEM_COLUMNS =
  'id, board_id, kind, x, y, w, h, z, color, parent_item_id, sort_index, content, created_at, updated_at, updated_by, version, deleted'
export const CONNECTION_COLUMNS =
  'id, board_id, from_id, to_id, label, color, style, shape, points, created_at, updated_at, updated_by, version, deleted'

export function boardFromRow(r: SqlRow): Board {
  return {
    id: r.string('id') ?? '', title: r.string('title') ?? '', parentId: r.string('parent_id'),
    permission: boardPermissionFrom(r.string('permission')) ?? 'free', folderId: r.string('folder_id'),
    createdAt: r.date('created_at'), updatedAt: r.date('updated_at'), updatedBy: r.string('updated_by') ?? '',
    version: r.int('version') ?? 1, deleted: r.bool('deleted'),
  }
}

export function folderFromRow(r: SqlRow): Folder {
  return {
    id: r.string('id') ?? '', title: r.string('title') ?? '', parentId: r.string('parent_id'),
    createdAt: r.date('created_at'), updatedAt: r.date('updated_at'), updatedBy: r.string('updated_by') ?? '',
    version: r.int('version') ?? 1, deleted: r.bool('deleted'),
  }
}

export function itemFromRow(r: SqlRow): Item {
  let content: ItemContent
  try {
    content = contentFromJson(parseJson(r.string('content') ?? '{}'))
  } catch {
    content = {}
  }
  const kind = itemKindFrom(r.string('kind')) ?? 'note'
  return {
    id: r.string('id') ?? '', boardId: r.string('board_id') ?? '', kind,
    x: r.double('x') ?? 0, y: r.double('y') ?? 0, w: r.double('w') ?? itemKindDefaultWidth[kind], h: r.double('h'),
    z: r.int('z') ?? 0, color: itemColorFrom(r.string('color')), parentItemId: r.string('parent_item_id'),
    sortIndex: r.double('sort_index') ?? 0, content, createdAt: r.date('created_at'),
    updatedAt: r.date('updated_at'), updatedBy: r.string('updated_by') ?? '', version: r.int('version') ?? 1,
    deleted: r.bool('deleted'),
  }
}

/** Stored bend points; null when absent or unreadable. */
function storedPoints(raw: string | null): ConnectionPoint[] | null {
  if (raw == null) return null
  try { return connectionPointsFromJson(parseJson(raw)) } catch { return null }
}

export function connectionFromRow(r: SqlRow): Connection {
  return {
    id: r.string('id') ?? '', boardId: r.string('board_id') ?? '', fromId: r.string('from_id') ?? '',
    toId: r.string('to_id') ?? '', label: r.string('label'), color: itemColorFrom(r.string('color')),
    style: connectionStyleFrom(r.string('style')), shape: connectionShapeFrom(r.string('shape')),
    points: storedPoints(r.string('points')), createdAt: r.date('created_at'), updatedAt: r.date('updated_at'),
    updatedBy: r.string('updated_by') ?? '', version: r.int('version') ?? 1, deleted: r.bool('deleted'),
  }
}

export function assetFromRow(r: SqlRow): Asset {
  return {
    id: r.string('id') ?? '', mime: r.string('mime') ?? 'application/octet-stream', size: r.int('size') ?? 0,
    originalName: r.string('original_name'), width: r.int('width'), height: r.int('height'), createdAt: r.date('created_at'),
  }
}

export function batchFromRow(r: SqlRow): Batch {
  return {
    id: r.string('id') ?? '', actor: r.string('actor') ?? '', intent: r.string('intent'),
    status: batchStatusFrom(r.string('status')) ?? 'applied', createdAt: r.date('created_at'), undoOf: r.string('undo_of'),
  }
}

export function changeFromRow(r: SqlRow): Change {
  const json = (key: string): JsonValue | null => {
    const s = r.string(key)
    if (s == null) return null
    try {
      return parseJson(s)
    } catch {
      return null
    }
  }
  return {
    seq: r.int('seq') ?? 0, batchId: r.string('batch_id') ?? '', boardId: r.string('board_id'),
    entity: entityTypeFrom(r.string('entity')) ?? 'item', entityId: r.string('entity_id') ?? '',
    op: changeOpFrom(r.string('op')) ?? 'update', actor: r.string('actor') ?? '', before: json('before'),
    after: json('after'), at: r.date('at'),
  }
}

export function linkFromRow(r: SqlRow): Link {
  return {
    sourceBoardId: r.string('source_board_id') ?? '', sourceItemId: r.string('source_item_id'),
    targetBoardId: r.string('target_board_id') ?? '', targetItemId: r.string('target_item_id'),
    kind: linkKindFrom(r.string('kind')) ?? 'ref',
  }
}

/** A file named by a plan (`"path"` of an image op), read by `LienzoStore.fileReader`. */
export interface NamedFile {
  data: Uint8Array
  name: string
}

/**
 * The library store (port of `LienzoStore`): owns the SQLite database, serializes writes through `write`
 * (one batch per call) and offers consistent reads through `read`.
 */
export class LienzoStore {
  readonly db: SqliteDatabase
  /** Where asset bytes live (content-addressed by sha256). */
  readonly assetFiles: AssetFiles
  private activeWriter: Writer | null = null
  private readonly listeners = new Set<(notice: WriteNotice) => void>()

  /** Call the `subscribe` listeners after each committed write. */
  postsNotifications = true

  /**
   * Reads a local file for plans that name one (`{"op": "add", "kind": "image", "path": …}`). A browser has no file
   * system, so it is null by default and such ops are `invalid`; tests and hosts with files may set it.
   */
  fileReader: ((path: string) => NamedFile) | null = null

  /** Opens a library over `db` (default: a new empty in-memory database) and `assets` (default: in memory). */
  constructor(db?: SqliteDatabase | null, assets?: AssetFiles | null) {
    this.db = db ?? new SqliteDatabase()
    this.assetFiles = assets ?? new MemoryAssetFiles()
    Schema.migrate(this.db)
  }

  close(): void {
    this.listeners.clear()
    this.db.close()
  }

  // MARK: - Writes

  /**
   * Runs `body` in one write transaction recorded as one batch by `actor`. Nested calls join the outer write.
   * Any error rolls everything back and is rethrown as a `LienzoError`.
   *
   * With `continuing`, the changes join that batch instead (one undo step for e.g. a link card and its preview,
   * filled in later): it must be `applied` or `pending` and not an undo (unless `allowingUndoBatch`: a redo), else
   * `conflict` and nothing is written; an unknown id starts a batch with that id.
   */
  write<T>(actor: string, body: (w: Writer) => T): WriteResult<T>
  write<T>(actor: string, intent: string | null, body: (w: Writer) => T): WriteResult<T>
  write<T>(actor: string, intent: string | null, continuing: string | null, body: (w: Writer) => T): WriteResult<T>
  write<T>(
    actor: string, intent: string | null, continuing: string | null, allowingUndoBatch: boolean, body: (w: Writer) => T,
  ): WriteResult<T>
  write<T>(actor: string, ...rest: unknown[]): WriteResult<T> {
    const body = rest[rest.length - 1] as (w: Writer) => T
    const intent = rest.length >= 2 ? ((rest[0] as string | null | undefined) ?? null) : null
    const continuing = rest.length >= 3 ? ((rest[1] as string | null | undefined) ?? null) : null
    const allowingUndoBatch = rest.length >= 4 ? rest[2] === true : false
    const outer = this.activeWriter
    if (outer) return { value: body(outer), batch: null, changeCount: 0, boardIds: new Set() }
    const writer = new Writer(this, actor, intent, continuing)
    this.activeWriter = writer
    let value: T
    try {
      value = this.db.writeTransaction(() => {
        if (continuing != null) {
          const existing = batchById(this, continuing)
          if (existing) {
            if ((existing.status !== 'applied' && existing.status !== 'pending') || (existing.undoOf != null && !allowingUndoBatch)) {
              throw new LienzoError(
                'conflict', `batch ${continuing} is ${existing.status}; nothing added to it`,
                'the user undid it while the change was being prepared',
              )
            }
            writer.continuedBatch = existing
          }
        }
        const v = body(writer)
        writer.finish()
        return v
      })
    } catch (t) {
      throw LienzoError.wrap(t)
    } finally {
      this.activeWriter = null
    }
    const result: WriteResult<T> = {
      value, batch: writer.storedBatch, changeCount: writer.changeCount, boardIds: new Set(writer.touchedBoards),
    }
    if (writer.didModify && this.postsNotifications) {
      this.notify({ batch: result.batch, changeCount: result.changeCount, boardIds: new Set(result.boardIds) })
    }
    return result
  }

  get currentWriter(): Writer | null {
    return this.activeWriter
  }

  /** Consistent read snapshot. */
  read<T>(body: () => T): T {
    try {
      return this.db.readTransaction(body)
    } catch (t) {
      throw LienzoError.wrap(t)
    }
  }

  /**
   * Registers `listener`, called after every committed write that changed something (the in-process change signal;
   * see also `observeChanges`). Returns the function that removes it.
   */
  subscribe(listener: (notice: WriteNotice) => void): () => void {
    this.listeners.add(listener)
    return () => {
      this.listeners.delete(listener)
    }
  }

  private notify(notice: WriteNotice): void {
    for (const l of [...this.listeners]) {
      try {
        l(notice)
      } catch (e) {
        // A failing observer never undoes (or hides) a write that is already committed.
        globalThis.console?.error(e)
      }
    }
  }

  // MARK: - Maintenance

  integrityCheck(): string {
    return this.db.integrityCheck()
  }

  latestSeq(): number {
    return this.db.scalarInt('SELECT COALESCE(MAX(seq), 0) FROM changes')
  }

  /** Rebuilds the links index and FTS tables from the entities. */
  rebuildIndexes(): void {
    this.write(Actor.USER, 'rebuild indexes', (w) => {
      this.db.run('DELETE FROM links')
      this.db.run('DELETE FROM items_fts')
      this.db.run('DELETE FROM boards_fts')
      for (const b of this.boards()) w.reindexBoard(b)
      for (const i of this.allItems()) w.reindexItem(i, null)
      for (const row of this.db.query('SELECT DISTINCT from_id FROM connections WHERE deleted = 0')) {
        const from = row.string('from_id')
        if (from != null) w.reindexConnections(from)
      }
    })
  }

  // MARK: - Boards

  board(id: string, includeDeleted = false): Board | null {
    const row = this.db.queryOne(`SELECT ${BOARD_COLUMNS} FROM boards WHERE id = ?` + (includeDeleted ? '' : ' AND deleted = 0'), id)
    return row ? boardFromRow(row) : null
  }

  requireBoard(id: string): Board {
    const b = this.board(id)
    if (!b) throw LienzoError.notFound('board', id)
    return b
  }

  boards(includeDeleted = false): Board[] {
    return this.db
      .query(`SELECT ${BOARD_COLUMNS} FROM boards` + (includeDeleted ? '' : ' WHERE deleted = 0') + ' ORDER BY title COLLATE NOCASE, created_at')
      .map(boardFromRow)
  }

  rootBoards(): Board[] {
    return this.db
      .query(`SELECT ${BOARD_COLUMNS} FROM boards WHERE deleted = 0 AND parent_id IS NULL ORDER BY title COLLATE NOCASE, created_at`)
      .map(boardFromRow)
  }

  children(boardId: string): Board[] {
    return this.db
      .query(`SELECT ${BOARD_COLUMNS} FROM boards WHERE deleted = 0 AND parent_id = ? ORDER BY title COLLATE NOCASE, created_at`, boardId)
      .map(boardFromRow)
  }

  /** Ancestors root-first (deleted ones included; cycles cut). */
  ancestors(boardId: string): Board[] {
    const chain: Board[] = []
    const seen = new Set<string>([boardId])
    let current = this.board(boardId, true)?.parentId ?? null
    while (current != null && !seen.has(current)) {
      const b = this.board(current, true)
      if (!b) break
      chain.unshift(b)
      seen.add(current)
      current = b.parentId
    }
    return chain
  }

  descendantIds(boardId: string): string[] {
    const result: string[] = []
    const queue = [boardId]
    const seen = new Set<string>([boardId])
    for (let head = 0; head < queue.length; head++) {
      const id = queue[head]
      for (const row of this.db.query('SELECT id FROM boards WHERE parent_id = ? AND deleted = 0', id)) {
        const c = row.string('id')
        if (c == null || seen.has(c)) continue
        seen.add(c)
        result.push(c)
        queue.push(c)
      }
    }
    return result
  }

  /** `/Root/Child` path of a board ("/" when unknown). */
  path(boardId: string): string {
    const b = this.board(boardId, true)
    if (!b) return '/'
    return '/' + [...this.ancestors(boardId).map((a) => a.title), b.title].join('/')
  }

  itemCount(boardId: string): number {
    return this.db.scalarInt('SELECT COUNT(*) FROM items WHERE board_id = ? AND deleted = 0', boardId)
  }

  /** All live boards depth-first (children by title); boards with a missing parent show as roots. */
  boardList(): BoardListEntry[] {
    const all = this.boards()
    const counts = new Map<string, number>()
    for (const row of this.db.query('SELECT board_id, COUNT(*) AS n FROM items WHERE deleted = 0 GROUP BY board_id')) {
      const id = row.string('board_id')
      if (id != null) counts.set(id, row.int('n') ?? 0)
    }
    const byParent = boardsByParent(all)
    const result: BoardListEntry[] = []
    const visited = new Set<string>()
    const visit = (parent: string | null, depth: number, prefix: string) => {
      for (const b of byParent.get(parent) ?? []) {
        if (visited.has(b.id)) continue
        visited.add(b.id)
        const path = prefix + '/' + b.title
        result.push({ board: b, path, depth, itemCount: counts.get(b.id) ?? 0, childCount: byParent.get(b.id)?.length ?? 0 })
        visit(b.id, depth + 1, path)
      }
    }
    visit(null, 0, '')
    return result
  }

  // MARK: - Folders (schema v4, reads; port of `Folders.swift`)

  /** Folder by exact id (null if missing; deleted folders only when `includeDeleted`). */
  folder(id: string, includeDeleted = false): Folder | null {
    const row = this.db.queryOne(`SELECT ${FOLDER_COLUMNS} FROM folders WHERE id = ?` + (includeDeleted ? '' : ' AND deleted = 0'), id)
    return row ? folderFromRow(row) : null
  }

  /** Folder by id or throws `not_found`. */
  requireFolder(id: string): Folder {
    const f = this.folder(id)
    if (!f) throw LienzoError.notFound('folder', id)
    return f
  }

  /** All live folders ordered by title. */
  folders(): Folder[] {
    return this.db
      .query(`SELECT ${FOLDER_COLUMNS} FROM folders WHERE deleted = 0 ORDER BY title COLLATE NOCASE, created_at`)
      .map(folderFromRow)
  }

  /** Live folders directly inside `folderId` (null = the library root; a folder whose parent is gone counts as a root), by title. */
  childFolders(folderId: string | null): Folder[] {
    const all = this.folders()
    const live = new Set(all.map((f) => f.id))
    return all.filter((f) => (f.parentId != null && live.has(f.parentId) ? f.parentId === folderId : folderId == null))
  }

  /** Ids of all live folders inside `folderId` (children, grandchildren, …), breadth first. */
  folderDescendantIds(folderId: string): string[] {
    const result: string[] = []
    const queue = [folderId]
    const seen = new Set<string>([folderId])
    for (let head = 0; head < queue.length; head++) {
      const id = queue[head]
      for (const row of this.db.query('SELECT id FROM folders WHERE parent_id = ? AND deleted = 0 ORDER BY title COLLATE NOCASE, created_at', id)) {
        const c = row.string('id')
        if (c == null || seen.has(c)) continue
        seen.add(c)
        result.push(c)
        queue.push(c)
      }
    }
    return result
  }

  /** Folders from the root down to the folder's parent (deleted ones included; cycles cut). */
  folderAncestors(folderId: string): Folder[] {
    const chain: Folder[] = []
    const seen = new Set<string>([folderId])
    let current = this.folder(folderId, true)?.parentId ?? null
    while (current != null && !seen.has(current)) {
      seen.add(current)
      const f = this.folder(current, true)
      if (!f) break
      chain.unshift(f)
      current = f.parentId
    }
    return chain
  }

  /** Folder path like `/Investigación/Papers` ("/" when unknown). */
  folderPath(folderId: string): string {
    const f = this.folder(folderId, true)
    if (!f) return '/'
    return '/' + [...this.folderAncestors(folderId).map((a) => a.title), f.title].join('/')
  }

  /**
   * The folder a board is shown in: its `folderId` when it has no parent board and that folder is live; else null
   * (the root, or inside its parent board).
   */
  folderOfBoard(board: Board): string | null {
    if (board.parentId != null || board.folderId == null || !this.folder(board.folderId)) return null
    return board.folderId
  }

  /** Live top-level boards directly inside `folderId` (null = the library root, including boards whose folder is gone), by title. */
  boardsInFolder(folderId: string | null): Board[] {
    const live = new Set(this.folders().map((f) => f.id))
    return this.rootBoards().filter((b) => (b.folderId != null && live.has(b.folderId) ? b.folderId === folderId : folderId == null))
  }

  /** All live folders in tree order (parents before children, siblings by title) with counts. */
  folderList(): FolderListEntry[] {
    const all = this.folders()
    const live = new Set(all.map((f) => f.id))
    const byParent = new Map<string | null, Folder[]>()
    for (const f of all) {
      const key = f.parentId != null && live.has(f.parentId) ? f.parentId : null
      const list = byParent.get(key)
      if (list) list.push(f)
      else byParent.set(key, [f])
    }
    const boardCounts = new Map<string, number>()
    for (const b of this.rootBoards()) {
      if (b.folderId != null && live.has(b.folderId)) boardCounts.set(b.folderId, (boardCounts.get(b.folderId) ?? 0) + 1)
    }
    const result: FolderListEntry[] = []
    const visited = new Set<string>()
    const visit = (parent: string | null, depth: number, prefix: string) => {
      for (const f of byParent.get(parent) ?? []) {
        if (visited.has(f.id)) continue
        visited.add(f.id)
        const path = prefix + '/' + f.title
        result.push({
          folder: f, path, depth, folderCount: byParent.get(f.id)?.length ?? 0, boardCount: boardCounts.get(f.id) ?? 0,
        })
        visit(f.id, depth + 1, path)
      }
    }
    visit(null, 0, '')
    return result
  }

  /**
   * Resolves a folder: exact id, folder path (`/A/B`, titles case-insensitive), unique id prefix (≥ 4 chars) or
   * unique title. `/` is the root, not a folder (`invalid`; see `resolveFolderParent`). Folders never match `resolve`.
   */
  resolveFolder(ref: string): Folder {
    const s = trimSwiftWhitespace(ref)
    if (s.length === 0) throw LienzoError.invalid('empty folder reference')
    if (s === '/') throw LienzoError.invalid("'/' is not a folder", 'use a folder path such as /Title')
    if (s.startsWith('/')) {
      let parent: string | null = null
      let found: Folder | null = null
      for (const part of s.split('/').filter((p) => p.length > 0)) {
        const key = titleKey(part)
        const matches: Folder[] = this.childFolders(parent).filter((f) => titleKey(f.title) === key)
        if (matches.length > 1) {
          throw new LienzoError(
            'ambiguous', `folder path '${s}' matches ${matches.length} folders`, 'use the folder id', matches.map((f) => this.folderCandidate(f)),
          )
        }
        const m: Folder | undefined = matches[0]
        if (!m) throw LienzoError.notFound('folder path', s, 'use `lienzo folders` to see folder paths')
        found = m
        parent = m.id
      }
      if (!found) throw LienzoError.notFound('folder path', s)
      return found
    }
    const exact = this.folder(s)
    if (exact) return exact
    if (IdGenerator.isPrefix(s)) {
      const matches = this.db
        .query(`SELECT ${FOLDER_COLUMNS} FROM folders WHERE deleted = 0 AND id LIKE ? ORDER BY id LIMIT 20`, s + '%')
        .map(folderFromRow)
      if (matches.length === 1) return matches[0]
      if (matches.length > 1) {
        throw new LienzoError(
          'ambiguous', `id prefix '${s}' matches ${matches.length} folders`, 'use more characters of the id',
          matches.map((f) => this.folderCandidate(f)),
        )
      }
    }
    const key = titleKey(s)
    const titled = this.folders().filter((f) => titleKey(f.title) === key)
    if (titled.length === 1) return titled[0]
    if (titled.length > 1) {
      throw new LienzoError(
        'ambiguous', `folder title '${s}' matches ${titled.length} folders`, 'use the folder path or id',
        titled.map((f) => this.folderCandidate(f)),
      )
    }
    throw LienzoError.notFound('folder', s, 'use a folder path (/A/B), an id or id prefix, or a folder title')
  }

  /** Resolves a folder parent: null, empty or `/` -> null (the root); otherwise a folder. */
  resolveFolderParent(ref: string | null | undefined): Folder | null {
    if (ref == null) return null
    const t = trimSwiftWhitespace(ref)
    if (t.length === 0 || t === '/') return null
    return this.resolveFolder(ref)
  }

  folderCandidate(f: Folder): Candidate {
    return { id: f.id, entity: 'folder', title: f.title, path: this.folderPath(f.id) }
  }

  // MARK: - Items

  item(id: string, includeDeleted = false): Item | null {
    const row = this.db.queryOne(`SELECT ${ITEM_COLUMNS} FROM items WHERE id = ?` + (includeDeleted ? '' : ' AND deleted = 0'), id)
    return row ? itemFromRow(row) : null
  }

  requireItem(id: string): Item {
    const i = this.item(id)
    if (!i) throw LienzoError.notFound('item', id)
    return i
  }

  /** Live cards of a board in paint order (z, creation). */
  items(boardId: string): Item[] {
    return this.db.query(`SELECT ${ITEM_COLUMNS} FROM items WHERE board_id = ? AND deleted = 0 ORDER BY z, created_at, id`, boardId).map(itemFromRow)
  }

  previewItems(boardId: string, limit: number): Item[] {
    return this.db
      .query(
        `SELECT ${ITEM_COLUMNS} FROM items WHERE board_id = ? AND deleted = 0 AND parent_item_id IS NULL\nORDER BY y, x, id LIMIT ?`,
        boardId, Math.max(0, limit),
      )
      .map(itemFromRow)
  }

  columnChildren(columnId: string): Item[] {
    return this.db
      .query(`SELECT ${ITEM_COLUMNS} FROM items WHERE parent_item_id = ? AND deleted = 0 ORDER BY sort_index, created_at, id`, columnId)
      .map(itemFromRow)
  }

  allItems(): Item[] {
    return this.db.query(`SELECT ${ITEM_COLUMNS} FROM items WHERE deleted = 0`).map(itemFromRow)
  }

  // MARK: - Connections

  connection(id: string, includeDeleted = false): Connection | null {
    const row = this.db.queryOne(`SELECT ${CONNECTION_COLUMNS} FROM connections WHERE id = ?` + (includeDeleted ? '' : ' AND deleted = 0'), id)
    return row ? connectionFromRow(row) : null
  }

  connections(boardId: string): Connection[] {
    return this.db
      .query(`SELECT ${CONNECTION_COLUMNS} FROM connections WHERE board_id = ? AND deleted = 0 ORDER BY created_at, id`, boardId)
      .map(connectionFromRow)
  }

  connectionsOf(itemId: string): Connection[] {
    return this.db
      .query(
        `SELECT ${CONNECTION_COLUMNS} FROM connections WHERE (from_id = ? OR to_id = ?) AND deleted = 0 ORDER BY created_at, id`,
        itemId, itemId,
      )
      .map(connectionFromRow)
  }

  snapshot(boardId: string): BoardSnapshot {
    return this.read(() => {
      const b = this.requireBoard(boardId)
      return { board: b, path: this.path(boardId), items: this.items(boardId), connections: this.connections(boardId) }
    })
  }

  // MARK: - Titles

  /** Title shown for a card (board/ref cards show their target's title). Fallbacks are Spanish (user-visible). */
  displayTitle(item: Item): string {
    const c = item.content
    switch (item.kind) {
      case 'board': {
        const b = c.linkedBoardId != null ? this.board(c.linkedBoardId, true) : null
        return b?.title ?? c.title ?? 'Tablero'
      }
      case 'ref': {
        const b = c.linkedBoardId != null ? this.board(c.linkedBoardId, true) : null
        if (!b) return c.title ?? 'Referencia'
        const t = c.linkedItemId != null ? this.item(c.linkedItemId, true) : null
        return t && t.id !== item.id ? `${b.title} › ${this.displayTitle(t)}` : b.title
      }
      case 'image': {
        if (c.title) return c.title
        const name = c.assetId != null ? this.asset(c.assetId)?.originalName : null
        return name ?? 'Imagen'
      }
      case 'note': return intrinsicTitle(item) ?? 'Nota sin título'
      case 'link': return intrinsicTitle(item) ?? 'Enlace'
      case 'video': return intrinsicTitle(item) ?? 'Video'
      case 'column': return intrinsicTitle(item) ?? 'Columna'
    }
  }

  /** True for a `ref` card whose target board (or target card) was deleted or no longer exists. */
  refTargetDeleted(item: Item): boolean {
    if (item.kind !== 'ref') return false
    const boardId = item.content.linkedBoardId
    if (boardId == null) return false
    if (!this.board(boardId)) return true
    const tid = item.content.linkedItemId
    return tid != null && !this.item(tid)
  }

  targetTitle(boardId: string, itemId: string | null | undefined): string {
    if (itemId != null) {
      const i = this.item(itemId, true)
      if (i) return this.displayTitle(i)
    }
    return this.board(boardId, true)?.title ?? boardId
  }

  // MARK: - Links index

  outgoingLinksFromBoard(boardId: string): Link[] {
    return this.db.query('SELECT * FROM links WHERE source_board_id = ?', boardId).map(linkFromRow)
  }

  incomingLinksToBoard(boardId: string, includeItems = false): Link[] {
    return this.db
      .query('SELECT * FROM links WHERE target_board_id = ?' + (includeItems ? '' : ' AND target_item_id IS NULL'), boardId)
      .map(linkFromRow)
  }

  incomingLinksToItem(itemId: string): Link[] {
    return this.db.query('SELECT * FROM links WHERE target_item_id = ?', itemId).map(linkFromRow)
  }

  outgoingLinksFromItem(itemId: string): Link[] {
    return this.db.query('SELECT * FROM links WHERE source_item_id = ?', itemId).map(linkFromRow)
  }

  // MARK: - Resolver

  /**
   * Resolves a reference: `/`, deep link, board path (`/A/B`, `/A/B#Card`), exact id, unique id prefix,
   * board title, `<board>#<card>`, or (with `contextBoardId`) a card title on that board.
   */
  resolve(ref: string, contextBoardId: string | null = null): ResolvedRef {
    const s = trimSwiftWhitespaceAndNewlines(ref)
    if (s.length === 0) throw LienzoError.invalid('empty reference')
    if (s === '/') return { type: 'root' }
    const link = DeepLink.parse(s)
    if (link) {
      const b = this.board(link.boardId)
      if (!b) throw LienzoError.notFound('board', link.boardId)
      if (link.itemId == null) return { type: 'board', board: b }
      const i = this.item(link.itemId)
      if (!i || i.boardId !== b.id) throw LienzoError.notFound('card', `${link.itemId} in board '${b.title}'`)
      return { type: 'item', item: i }
    }
    if (s.startsWith('/')) {
      const direct = this.resolvePathOrNull(s)
      if (direct) return direct
      // `/A/B#Card` with `#` splits, rightmost first.
      for (let idx = s.length - 1; idx >= 0; idx--) {
        if (s[idx] !== '#') continue
        const left = s.substring(0, idx)
        const right = s.substring(idx + 1)
        if (right.length === 0) continue
        const r = this.resolvePathOrNull(left)
        if (!r || r.type !== 'board') continue
        return { type: 'item', item: this.findCard(right, r.board.id) }
      }
      throw LienzoError.notFound('board path', s, 'use `lienzo tree` to see board paths')
    }
    const exact = this.exactId(s)
    if (exact) return exact
    if (IdGenerator.isPrefix(s)) {
      const matches = this.prefixMatches(s)
      if (matches.length === 1) return matches[0]
      if (matches.length > 1) {
        throw new LienzoError(
          'ambiguous', `id prefix '${s}' matches ${matches.length} entities`, 'use more characters of the id',
          matches.map((m) => this.candidate(m)),
        )
      }
    }
    const titled = this.boardsTitled(s)
    if (titled.length === 1) return { type: 'board', board: titled[0] }
    if (titled.length > 1) {
      throw new LienzoError(
        'ambiguous', `board title '${s}' matches ${titled.length} boards`, 'use the board path or id',
        titled.map((b) => this.candidate({ type: 'board', board: b })),
      )
    }
    if (s.includes('#')) {
      let firstError: LienzoError | null = null
      for (let idx = 0; idx < s.length; idx++) {
        if (s[idx] !== '#') continue
        const left = s.substring(0, idx)
        const right = s.substring(idx + 1)
        if (left.length === 0 || right.length === 0) continue
        try {
          const r = this.resolve(left)
          if (r.type !== 'board') continue
          return { type: 'item', item: this.findCard(right, r.board.id) }
        } catch (e) {
          if (!(e instanceof LienzoError)) throw e
          if (firstError == null || e.code === 'ambiguous') firstError = e
        }
      }
      if (firstError) throw firstError
    }
    if (contextBoardId != null) {
      try {
        return { type: 'item', item: this.findCard(s, contextBoardId) }
      } catch (e) {
        if (!(e instanceof LienzoError)) throw e
        if (e.code === 'ambiguous') throw e
      }
    }
    throw LienzoError.notFound(
      'reference', s, 'use a board path (/A/B), an id or id prefix, a board title, or <board>#<card title>',
    )
  }

  resolveBoard(ref: string): Board {
    const r = this.resolve(ref)
    switch (r.type) {
      case 'board': return r.board
      case 'root': throw LienzoError.invalid("'/' is not a board", 'use a board path such as /Title')
      case 'item': {
        const i = r.item
        if (i.kind !== 'board' && i.kind !== 'ref') throw LienzoError.invalid(`'${ref}' is not a board`)
        // A board/ref card stands for its target board.
        const b = i.content.linkedBoardId != null ? this.board(i.content.linkedBoardId) : null
        if (!b) throw LienzoError.notFound('board', ref)
        return b
      }
      default: throw LienzoError.invalid(`'${ref}' is not a board`)
    }
  }

  /** null for null/empty/"/" (root). */
  resolveParent(ref: string | null | undefined): Board | null {
    if (ref == null) return null
    const t = trimSwiftWhitespace(ref)
    if (t.length === 0 || t === '/') return null
    return this.resolveBoard(ref)
  }

  resolveItem(ref: string, contextBoardId: string | null = null): Item {
    const r = this.resolve(ref, contextBoardId)
    switch (r.type) {
      case 'item': return r.item
      case 'board': {
        if (contextBoardId != null) {
          const quiet = this.findCardQuietly(ref, contextBoardId)
          if (quiet) return quiet
        }
        throw LienzoError.invalid(`'${ref}' is a board (${r.board.id}), not a card`, 'use <board>#<card title> or a card id')
      }
      case 'connection': throw LienzoError.invalid(`'${ref}' is a connection, not a card`)
      case 'root': throw LienzoError.invalid("'/' is not a card")
    }
  }

  resolveConnection(ref: string): Connection {
    const r = this.resolve(ref)
    if (r.type !== 'connection') throw LienzoError.invalid(`'${ref}' is not a connection`)
    return r.connection
  }

  resolveBatch(ref: string): Batch {
    const s = trimSwiftWhitespace(ref)
    const exact = batchById(this, s)
    if (exact) return exact
    if (!IdGenerator.isPrefix(s)) throw LienzoError.notFound('batch', s)
    const rows = this.db.query('SELECT * FROM batches WHERE id LIKE ? LIMIT 20', `${s}%`).map(batchFromRow)
    if (rows.length === 1) return rows[0]
    if (rows.length === 0) throw LienzoError.notFound('batch', s)
    throw new LienzoError(
      'ambiguous', `batch prefix '${s}' matches ${rows.length} batches`, null,
      rows.map((b) => ({ id: b.id, entity: 'batch', title: b.intent ?? '', path: null })),
    )
  }

  /** A card on a board by id, unique id prefix, or display title (case-insensitive). */
  findCard(ref: string, boardId: string): Item {
    const s = trimSwiftWhitespace(ref)
    const items = this.items(boardId)
    const byId = items.find((i) => i.id === s)
    if (byId) return byId
    if (IdGenerator.isPrefix(s)) {
      const m = items.filter((i) => i.id.startsWith(s))
      if (m.length === 1) return m[0]
    }
    const key = titleKey(s)
    const matches = items.filter((i) => titleKey(this.displayTitle(i)) === key)
    if (matches.length === 1) return matches[0]
    const boardTitle = this.board(boardId)?.title ?? boardId
    if (matches.length > 1) {
      throw new LienzoError(
        'ambiguous', `card title '${s}' matches ${matches.length} cards in '${boardTitle}'`, 'use the card id',
        matches.map((i) => this.candidate({ type: 'item', item: i })),
      )
    }
    throw LienzoError.notFound('card', `'${s}' in board '${boardTitle}'`, 'use `lienzo ls <board>` to list cards')
  }

  findCardQuietly(ref: string, boardId: string): Item | null {
    try {
      return this.findCard(ref, boardId)
    } catch (e) {
      if (e instanceof LienzoError && (e.code === 'not_found' || e.code === 'ambiguous')) return null
      throw e
    }
  }

  private resolvePathOrNull(path: string): ResolvedRef | null {
    const comps = path.split('/').filter((c) => c.length > 0).map((c) => titleKey(trimSwiftWhitespace(c)))
    if (comps.length === 0) return { type: 'root' }
    const byParent = boardsByParent(this.boards())
    let current = (byParent.get(null) ?? []).filter((b) => titleKey(b.title) === comps[0])
    for (const c of comps.slice(1)) {
      current = current.flatMap((b) => byParent.get(b.id) ?? []).filter((b) => titleKey(b.title) === c)
    }
    if (current.length === 1) return { type: 'board', board: current[0] }
    if (current.length > 1) {
      throw new LienzoError(
        'ambiguous', `path '${path}' matches ${current.length} boards`, 'use the board id',
        current.map((b) => this.candidate({ type: 'board', board: b })),
      )
    }
    return null
  }

  private exactId(s: string): ResolvedRef | null {
    const b = this.board(s)
    if (b) return { type: 'board', board: b }
    const i = this.item(s)
    if (i) return { type: 'item', item: i }
    const c = this.connection(s)
    if (c) return { type: 'connection', connection: c }
    return null
  }

  private prefixMatches(p: string): ResolvedRef[] {
    const like = `${p}%`
    const r: ResolvedRef[] = []
    for (const row of this.db.query(`SELECT ${BOARD_COLUMNS} FROM boards WHERE deleted = 0 AND id LIKE ? LIMIT 20`, like)) {
      r.push({ type: 'board', board: boardFromRow(row) })
    }
    for (const row of this.db.query(`SELECT ${ITEM_COLUMNS} FROM items WHERE deleted = 0 AND id LIKE ? LIMIT 20`, like)) {
      r.push({ type: 'item', item: itemFromRow(row) })
    }
    for (const row of this.db.query(`SELECT ${CONNECTION_COLUMNS} FROM connections WHERE deleted = 0 AND id LIKE ? LIMIT 20`, like)) {
      r.push({ type: 'connection', connection: connectionFromRow(row) })
    }
    return r
  }

  private boardsTitled(title: string): Board[] {
    const key = titleKey(title)
    return this.boards().filter((b) => titleKey(b.title) === key)
  }

  candidate(r: ResolvedRef): Candidate {
    switch (r.type) {
      case 'root': return { id: '/', entity: 'root', title: '/', path: '/' }
      case 'board': return { id: r.board.id, entity: 'board', title: r.board.title, path: this.path(r.board.id) }
      case 'item': return { id: r.item.id, entity: 'item', title: this.displayTitle(r.item), path: this.path(r.item.boardId) }
      case 'connection':
        return { id: r.connection.id, entity: 'connection', title: r.connection.label ?? 'connection', path: this.path(r.connection.boardId) }
    }
  }

  // MARK: - Wiki links

  /** Board a `[[ref]]` points to; ambiguous titles prefer the board nearest to `fromBoardId`. */
  resolveWikiBoard(
    ref: string, fromBoardId: string | null, preferredBoardIds: ReadonlySet<string> = new Set(),
  ): { board: Board | null; candidates: Candidate[] | null } {
    try {
      const r = this.resolve(ref)
      return { board: r.type === 'board' ? r.board : null, candidates: null }
    } catch (e) {
      if (!(e instanceof LienzoError)) throw e
      if (e.code === 'not_found' || e.code === 'invalid') return { board: null, candidates: null }
      if (e.code === 'ambiguous') {
        const candidates = e.candidates ?? []
        const boards: Board[] = []
        for (const c of candidates) {
          if (c.entity !== 'board') continue
          const b = this.board(c.id)
          if (b) boards.push(b)
        }
        const nearest = this.nearestBoard(boards, fromBoardId, preferredBoardIds)
        return nearest ? { board: nearest, candidates: null } : { board: null, candidates }
      }
      throw e
    }
  }

  resolveWikiLink(
    boardRef: string, card: string | null, fromBoardId: string | null, preferredBoardIds: ReadonlySet<string> = new Set(),
  ): WikiLinkResolution {
    const { board, candidates } = this.resolveWikiBoard(boardRef, fromBoardId, preferredBoardIds)
    if (!board) return candidates ? { type: 'ambiguous', candidates } : { type: 'unresolved' }
    if (card == null) return { type: 'resolved', boardId: board.id, itemId: null }
    try {
      return { type: 'resolved', boardId: board.id, itemId: this.findCard(card, board.id).id }
    } catch (e) {
      if (!(e instanceof LienzoError)) throw e
      if (e.code === 'not_found') return { type: 'unresolved' }
      if (e.code === 'ambiguous') return { type: 'ambiguous', candidates: e.candidates ?? [] }
      throw e
    }
  }

  /** Resolves `Board#Card` text as typed in a wiki link. */
  resolveWikiTarget(target: string, fromBoardId: string | null): WikiLinkResolution {
    let boardPart = target
    let cardPart: string | null = null
    const hash = target.indexOf('#')
    if (hash >= 0) {
      boardPart = target.substring(0, hash)
      const c = trimSwiftWhitespace(target.substring(hash + 1))
      cardPart = c.length === 0 ? null : c
    }
    boardPart = trimSwiftWhitespace(boardPart)
    if (boardPart.length === 0) return { type: 'unresolved' }
    return this.resolveWikiLink(boardPart, cardPart, fromBoardId)
  }

  wikiLinkIssues(note: Item): WikiLinkIssue[] {
    const text = note.content.text
    if (note.kind !== 'note' || text == null || !text.includes('[[')) return []
    const preferred = this.currentWikiTargetBoards(note.id)
    const issues: WikiLinkIssue[] = []
    for (const w of MarkdownText.wikiLinks(text)) {
      const raw = text.substring(w.start, w.end)
      const r = this.resolveWikiLink(w.board, w.card, note.boardId, preferred)
      if (r.type === 'unresolved') issues.push({ text: raw, board: w.board, card: w.card, problem: 'unresolved', candidates: null })
      else if (r.type === 'ambiguous') issues.push({ text: raw, board: w.board, card: w.card, problem: 'ambiguous', candidates: r.candidates })
    }
    return issues
  }

  /** Issues of every note of a board, keyed by note id (in paint order). */
  wikiLinkIssuesInBoard(boardId: string): Map<string, WikiLinkIssue[]> {
    return this.read(() => {
      const result = new Map<string, WikiLinkIssue[]>()
      for (const item of this.items(boardId)) {
        if (item.kind !== 'note') continue
        const issues = this.wikiLinkIssues(item)
        if (issues.length > 0) result.set(item.id, issues)
      }
      return result
    })
  }

  currentWikiTargetBoards(noteId: string): Set<string> {
    const set = new Set<string>()
    for (const row of this.db.query("SELECT target_board_id FROM links WHERE kind = 'wiki' AND source_item_id = ?", noteId)) {
      const b = row.string('target_board_id')
      if (b != null) set.add(b)
    }
    return set
  }

  private nearestBoard(boards: Board[], fromBoardId: string | null, preferred: ReadonlySet<string>): Board | null {
    if (boards.length === 0) return null
    const ranked: Array<[Board, number]> = []
    const from = fromBoardId != null ? this.board(fromBoardId) : null
    if (from) {
      const ancestors = this.ancestors(from.id).reverse().map((b) => b.id) // parent first
      const liveIds = new Set(this.boards().map((b) => b.id))
      const effectiveParent = (b: Board) => (b.parentId != null && liveIds.has(b.parentId) ? b.parentId : null)
      for (const b of boards) {
        const k = ancestors.indexOf(b.id)
        let rank: number | null = null
        if (b.id === from.id) rank = 0
        else if (effectiveParent(b) === from.id) rank = 1
        else if (effectiveParent(b) === effectiveParent(from)) rank = 2
        else if (k >= 0) rank = 3 + k
        if (rank != null) ranked.push([b, rank])
      }
    }
    if (ranked.length > 0) {
      const best = Math.min(...ranked.map((r) => r[1]))
      const tied = ranked.filter((r) => r[1] === best).map((r) => r[0])
      if (tied.length === 1) return tied[0]
      const preferredTied = tied.filter((b) => preferred.has(b.id))
      return preferredTied.length === 1 ? preferredTied[0] : null
    }
    const preferredAny = boards.filter((b) => preferred.has(b.id))
    return preferredAny.length === 1 ? preferredAny[0] : null
  }

  // MARK: - Assets

  asset(id: string): Asset | null {
    const row = this.db.queryOne('SELECT * FROM assets WHERE id = ?', id)
    return row ? assetFromRow(row) : null
  }

  assets(): Asset[] {
    return this.db.query('SELECT * FROM assets ORDER BY created_at').map(assetFromRow)
  }

  /** Bytes of a stored asset (`io` when they are missing). */
  assetData(id: string): Uint8Array {
    let data: Uint8Array | null
    try {
      data = this.assetFiles.read(id)
    } catch (e) {
      throw new LienzoError('io', `cannot read asset ${id}: ${(e as Error)?.message ?? String(e)}`)
    }
    if (data == null) throw new LienzoError('io', `cannot read asset ${id}: no such file`)
    return data
  }

  /** Stores bytes content-addressed (sha256); importing the same bytes again returns the existing asset. */
  importAsset(data: Uint8Array, originalName: string | null = null, mime: string | null = null, requireImage = false): Asset {
    if (data.length === 0) throw LienzoError.invalid('empty file')
    const id = AssetInspector.sha256(data)
    if (requireImage && !AssetInspector.mimeType(data).startsWith('image/')) {
      // The bytes decide (not the name or a declared mime), and BEFORE anything is stored: a failed
      // image insert leaves no orphan asset (assets are never collected).
      const claimed = mime ?? AssetInspector.mimeType(data, originalName)
      const detail = claimed.startsWith('image/') ? 'its content is not image data' : claimed
      throw new LienzoError(
        'invalid', `${originalName ?? 'the content'} is not an image (${detail})`,
        'supported: png, jpeg, gif, webp, heic, avif, tiff, bmp, svg',
      )
    }
    if (requireImage) {
      // An image bomb (a few KB declaring billions of pixels) is refused before it is stored.
      const size = AssetInspector.imageSize(data)
      if (size && !AssetInspector.fitsImageBudget(size[0], size[1])) {
        throw new LienzoError(
          'invalid',
          `${originalName ?? 'the image'} is too large: ${size[0]}×${size[1]} pixels (at most ${Math.trunc(AssetInspector.MAX_IMAGE_PIXELS / 1_000_000)} megapixels)`,
          'scale the image down before adding it',
        )
      }
    }
    if (!this.assetFiles.has(id)) {
      try {
        this.assetFiles.write(id, data)
      } catch (e) {
        throw new LienzoError('io', `cannot write asset: ${(e as Error)?.message ?? String(e)}`)
      }
    }
    const existing = this.asset(id)
    if (existing) return existing
    const detected = mime ?? AssetInspector.mimeType(data, originalName)
    const size = detected.startsWith('image/') ? AssetInspector.imageSize(data) : null
    const asset: Asset = {
      id, mime: detected, size: data.length, originalName, width: size ? size[0] : null, height: size ? size[1] : null,
      createdAt: LienzoClock.now(),
    }
    this.db.writeTransaction(() => {
      this.db.run(
        'INSERT OR IGNORE INTO assets (id, mime, size, original_name, width, height, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
        asset.id, asset.mime, asset.size, asset.originalName, asset.width, asset.height, asset.createdAt,
      )
    })
    return this.asset(id) ?? asset
  }

  // MARK: - Search

  /** Full-text search over cards (title, body) and board titles; best matches first. */
  search(text: string, boardId: string | null = null, kind: ItemKind | null = null, limit = 50): SearchHit[] {
    const q = LienzoStore.ftsQuery(text)
    if (q == null) return []
    return this.read(() => {
      const hits: SearchHit[] = []
      const paths = new Map<string, string>()
      const pathFor = (id: string) => {
        let p = paths.get(id)
        if (p === undefined) {
          p = this.path(id)
          paths.set(id, p)
        }
        return p
      }
      let sql =
        'SELECT f.item_id AS item_id, f.board_id AS board_id, f.kind AS kind, f.title AS title,\n' +
        "       snippet(items_fts, 4, ?, ?, '…', 12) AS snip, bm25(items_fts, 0, 0, 0, 5.0, 1.0) AS rank\n" +
        'FROM items_fts f JOIN boards b ON b.id = f.board_id AND b.deleted = 0\n' +
        'WHERE items_fts MATCH ?'
      const args: SqlArg[] = [SearchHitMarks.MATCH_START, SearchHitMarks.MATCH_END, q]
      if (boardId != null) {
        sql += ' AND f.board_id = ?'
        args.push(boardId)
      }
      if (kind != null) {
        sql += ' AND f.kind = ?'
        args.push(kind)
      }
      sql += ' ORDER BY rank LIMIT ?'
      args.push(Math.max(1, limit))
      for (const row of this.db.queryList(sql, args)) {
        const id = row.string('item_id')
        const b = row.string('board_id')
        if (id == null || b == null) continue
        const snip = row.string('snip')
        hits.push({
          entity: 'item', id, boardId: b, boardPath: pathFor(b), kind: itemKindFrom(row.string('kind')),
          title: row.string('title') ?? '', snippet: snip ? snip : null, rank: row.double('rank') ?? 0,
        })
      }
      if (kind == null || kind === 'board') {
        let bsql =
          'SELECT f.board_id AS board_id, f.title AS title, bm25(boards_fts) AS rank\n' +
          'FROM boards_fts f JOIN boards b ON b.id = f.board_id AND b.deleted = 0\n' +
          'WHERE boards_fts MATCH ?'
        const bargs: SqlArg[] = [q]
        if (boardId != null) {
          bsql += ' AND b.parent_id = ?'
          bargs.push(boardId)
        }
        bsql += ' ORDER BY rank LIMIT ?'
        bargs.push(Math.max(1, limit))
        for (const row of this.db.queryList(bsql, bargs)) {
          const id = row.string('board_id')
          if (id == null) continue
          // Board title matches rank slightly ahead of equal card matches.
          hits.push({
            entity: 'board', id, boardId: id, boardPath: pathFor(id), kind: null, title: row.string('title') ?? '',
            snippet: null, rank: (row.double('rank') ?? 0) - 0.5,
          })
        }
      }
      // Stable, as the sorts of the other platforms.
      hits.sort((a, b) => (a.rank < b.rank ? -1 : a.rank > b.rank ? 1 : 0))
      return hits.slice(0, Math.max(1, limit))
    })
  }

  /** FTS5 query: every alphanumeric run as a quoted prefix term (null when there is none). */
  static ftsQuery(text: string): string | null {
    const terms: string[] = []
    let cur = ''
    for (const ch of text) {
      if (isFoundationAlphanumeric(ch.codePointAt(0)!)) cur += ch
      else if (cur.length > 0) {
        terms.push(cur)
        cur = ''
      }
    }
    if (cur.length > 0) terms.push(cur)
    if (terms.length === 0) return null
    return terms.map((t) => '"' + t.replaceAll('"', '""') + '"*').join(' ')
  }
}

/** Live boards grouped by their parent; a parent that is not a live board counts as the root (`null`). */
function boardsByParent(all: Board[]): Map<string | null, Board[]> {
  const ids = new Set(all.map((b) => b.id))
  const byParent = new Map<string | null, Board[]>()
  for (const b of all) {
    const key = b.parentId != null && ids.has(b.parentId) ? b.parentId : null
    const list = byParent.get(key)
    if (list) list.push(b)
    else byParent.set(key, [b])
  }
  return byParent
}

export function ftsQuery(text: string): string | null {
  return LienzoStore.ftsQuery(text)
}
