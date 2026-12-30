// Port of LienzoCore `Trash.swift` / `Trash.kt`: the recoverable trash (schema v2) over soft deletion.
import { LienzoError } from './errors'
import type { SqlRow } from './database'
import { IdGenerator } from './identifiers'
import type { Board, Connection, EntityType, Folder, Item } from './models'
import { copyItem, entityTypeFrom } from './models'
import type { LienzoStore } from './store'
import { CONNECTION_COLUMNS, connectionFromRow } from './store'
import { LienzoClock, graphemePrefix, trimSwiftWhitespace } from './swiftText'
import type { Writer } from './writer'
import { addBoardCard } from './writerOps'

export type TrashEntity = 'board' | 'item' | 'folder'

/**
 * A recoverable deletion (schema v2 `trash`): a board with its whole subtree, one card with its connections, or a
 * folder with the folders and boards inside it, as one delete removed them. `boardId` is the board itself (entity
 * board), the card's board, or the folder itself (entity folder); `parentId` the parent board of a deleted board, the
 * column of a deleted card, or the parent folder of a deleted folder, at deletion time.
 */
export interface TrashEntry {
  id: string
  entity: TrashEntity
  entityId: string
  boardId: string
  parentId: string | null
  cardId: string | null
  title: string
  batchId: string
  actor: string
  deletedAt: number
  restoredAt: number | null
  purgedAt: number | null
}

function connectionRow(w: Writer, id: string): Connection | null {
  const row = w.db.queryOne(`SELECT ${CONNECTION_COLUMNS} FROM connections WHERE id = ?`, id)
  return row ? connectionFromRow(row) : null
}

/** Groups this write's deletions into trash entries. */
export function recordTrash(w: Writer): void {
  if (w.deletedInWrite.length === 0) return
  const store = w.store
  const deleted = w.deletedInWrite
  w.deletedInWrite = []
  const boards: Board[] = []
  const items: Item[] = []
  const connections: Connection[] = []
  const folders: Folder[] = []
  for (const [entity, id] of deleted) {
    if (entity === 'folder') {
      const f = store.folder(id, true)
      if (f && f.deleted) folders.push(f)
    } else if (entity === 'board') {
      const b = store.board(id, true)
      if (b && b.deleted) boards.push(b)
    } else if (entity === 'item') {
      const i = store.item(id, true)
      if (i && i.deleted) items.push(i)
    } else {
      const c = connectionRow(w, id)
      if (c && c.deleted) connections.push(c)
    }
  }
  const deletedBoards = new Set(boards.map((b) => b.id))
  const topBoard = (id: string): string | null => {
    if (!deletedBoards.has(id)) return null
    let current = id
    const seen = new Set<string>([id])
    for (;;) {
      const p = boards.find((b) => b.id === current)?.parentId
      if (p == null || !deletedBoards.has(p) || seen.has(p)) break
      seen.add(p)
      current = p
    }
    return current
  }
  const deletedFolders = new Set(folders.map((f) => f.id))
  const topFolder = (id: string): string | null => {
    if (!deletedFolders.has(id)) return null
    let current = id
    const seen = new Set<string>([id])
    for (;;) {
      const p = folders.find((f) => f.id === current)?.parentId
      if (p == null || !deletedFolders.has(p) || seen.has(p)) break
      seen.add(p)
      current = p
    }
    return current
  }
  interface Entry {
    id: string
    entity: TrashEntity
    entityId: string
    boardId: string
    parentId: string | null
    cardId: string | null
    title: string
  }
  const entries: Entry[] = []
  const members = new Map<string, Array<[EntityType, string]>>()
  const addMember = (tid: string, entity: EntityType, id: string) => {
    const list = members.get(tid)
    if (list) list.push([entity, id])
    else members.set(tid, [[entity, id]])
  }
  const entryOfRoot = new Map<string, string>()
  // A folder deleted with its parent folder belongs to the parent's entry; so does a top-level board in it.
  const entryOfFolder = new Map<string, string>()
  for (const f of folders) {
    if (topFolder(f.id) !== f.id) continue
    const tid = IdGenerator.make()
    entries.push({ id: tid, entity: 'folder', entityId: f.id, boardId: f.id, parentId: f.parentId, cardId: null, title: f.title })
    entryOfFolder.set(f.id, tid)
  }
  for (const f of folders) {
    const top = topFolder(f.id)
    const tid = top != null ? entryOfFolder.get(top) : undefined
    if (tid != null) addMember(tid, 'folder', f.id)
  }
  for (const b of boards) {
    if (topBoard(b.id) !== b.id) continue
    if (b.parentId == null && b.folderId != null) {
      const top = topFolder(b.folderId)
      const folderEntry = top != null ? entryOfFolder.get(top) : undefined
      if (folderEntry != null) {
        entryOfRoot.set(b.id, folderEntry)
        continue
      }
    }
    const tid = IdGenerator.make()
    const card = items.find((i) => i.kind === 'board' && i.content.linkedBoardId === b.id && i.boardId === b.parentId)
    entries.push({ id: tid, entity: 'board', entityId: b.id, boardId: b.id, parentId: b.parentId, cardId: card?.id ?? null, title: b.title })
    entryOfRoot.set(b.id, tid)
  }
  const entryOf = (boardId: string | null | undefined): string | null => {
    if (boardId == null) return null
    const top = topBoard(boardId)
    return top != null ? entryOfRoot.get(top) ?? null : null
  }
  const entryOfItem = new Map<string, string>()
  for (const i of items) {
    const viaBoard = entryOf(i.boardId)
      ?? (i.kind === 'board' && i.content.linkedBoardId != null ? entryOfRoot.get(i.content.linkedBoardId) ?? null : null)
    if (viaBoard != null) {
      addMember(viaBoard, 'item', i.id)
      entryOfItem.set(i.id, viaBoard)
      continue
    }
    const tid = IdGenerator.make()
    entries.push({ id: tid, entity: 'item', entityId: i.id, boardId: i.boardId, parentId: i.parentItemId, cardId: null, title: trashTitle(i) })
    addMember(tid, 'item', i.id)
    entryOfItem.set(i.id, tid)
  }
  for (const b of boards) {
    const tid = entryOf(b.id)
    if (tid != null) addMember(tid, 'board', b.id)
  }
  for (const c of connections) {
    const tid = entryOf(c.boardId) ?? entryOfItem.get(c.fromId) ?? entryOfItem.get(c.toId)
    if (tid == null) continue
    addMember(tid, 'connection', c.id)
  }
  const now = LienzoClock.now()
  for (const e of entries) {
    w.db.run(
      'INSERT INTO trash (id, entity, entity_id, board_id, parent_id, card_id, title, batch_id, actor, deleted_at)\nVALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      e.id, e.entity, e.entityId, e.boardId, e.parentId, e.cardId, e.title, w.batchId, w.actor, now,
    )
    for (const [entity, id] of members.get(e.id) ?? []) {
      w.db.run('INSERT OR IGNORE INTO trash_members (trash_id, entity, entity_id) VALUES (?, ?, ?)', e.id, entity, id)
    }
  }
}

export function trashTitle(i: Item): string {
  if (i.content.title) return i.content.title
  const text = i.content.text
  if (text != null) {
    // First non-empty line (Swift `split(whereSeparator: \.isNewline)`), trimmed, at most 80 characters.
    const first = text.split(/\r\n|[\n\r\u000B\u000C\u0085\u2028\u2029]/).find((l) => l.length > 0)
    const line = trimSwiftWhitespace(first ?? '')
    if (line.length > 0) return graphemePrefix(line, 80)
  }
  return i.content.url ?? i.kind
}

/**
 * Restores a trash entry: a board returns under its old parent with its `board` card when that parent is live, else
 * at the root; a card needs its board live. Throws `not_found` for an unknown, restored or purged entry.
 */
export function restoreTrash(w: Writer, trashId: string): TrashEntry {
  const store = w.store
  const found = trashEntry(store, trashId)
  if (!found || found.restoredAt != null || found.purgedAt != null) {
    throw new LienzoError('not_found', `trash entry ${trashId} not found or no longer restorable`)
  }
  const entry = found
  const memberIds: Array<[EntityType, string]> = []
  for (const r of w.db.query('SELECT entity, entity_id FROM trash_members WHERE trash_id = ?', trashId)) {
    const e = entityTypeFrom(r.string('entity'))
    const id = r.string('entity_id')
    if (e != null && id != null) memberIds.push([e, id])
  }
  w.maintenance(() => {
    if (entry.entity === 'folder') {
      const parentLive = entry.parentId != null && store.folder(entry.parentId) != null
      const all: Folder[] = []
      for (const [e, id] of memberIds) {
        if (e !== 'folder') continue
        const f = store.folder(id, true)
        if (f) all.push(f)
      }
      for (const f of [...all.filter((x) => x.id === entry.entityId), ...all.filter((x) => x.id !== entry.entityId)]) {
        if (!f.deleted) continue
        const n: Folder = { ...f, deleted: false }
        if (f.id === entry.entityId) n.parentId = parentLive ? entry.parentId : null
        w.commitFolder(n, f)
      }
      const boardRows: Board[] = []
      for (const [e, id] of memberIds) {
        if (e !== 'board') continue
        const b = store.board(id, true)
        if (b) boardRows.push(b)
      }
      // Top-level boards first, then the boards inside them.
      const boards = [...boardRows.filter((b) => b.parentId == null), ...boardRows.filter((b) => b.parentId != null)]
      for (const b of boards) {
        if (!b.deleted) continue
        const n: Board = { ...b, deleted: false }
        if (n.parentId != null && !store.board(n.parentId)) n.parentId = null
        if (n.parentId == null && n.folderId != null && !store.folder(n.folderId)) n.folderId = null
        w.commitBoard(n, b)
      }
      restoreItems(w, memberIds, new Set())
      for (const b of boards) w.reindexChildLink(b.id)
    } else if (entry.entity === 'board') {
      const parentLive = entry.parentId != null && store.board(entry.parentId) != null
      const all: Board[] = []
      for (const [e, id] of memberIds) {
        if (e !== 'board') continue
        const b = store.board(id, true)
        if (b) all.push(b)
      }
      const boards = [...all.filter((b) => b.id === entry.entityId), ...all.filter((b) => b.id !== entry.entityId)]
      for (const b of boards) {
        if (!b.deleted) continue
        const n: Board = { ...b, deleted: false }
        if (b.id === entry.entityId) {
          n.parentId = parentLive ? entry.parentId : null
          // Back in its folder when that folder is live, else at the root.
          if (n.parentId == null && n.folderId != null && !store.folder(n.folderId)) n.folderId = null
        }
        w.commitBoard(n, b)
      }
      restoreItems(w, memberIds, new Set(parentLive || entry.cardId == null ? [] : [entry.cardId]))
      const parent = entry.parentId
      if (parentLive && parent != null && !w.cardsLinking(entry.entityId).some((c) => c.kind === 'board' && c.boardId === parent)) {
        addBoardCard(w, entry.entityId, parent, { type: 'auto' }, null)
      }
      for (const b of boards) w.reindexChildLink(b.id)
    } else {
      if (!store.board(entry.boardId)) {
        throw new LienzoError('not_found', `the board of trash entry ${trashId} is deleted; restore it first`)
      }
      restoreItems(w, memberIds, new Set())
    }
  })
  w.db.run('UPDATE trash SET restored_at = ? WHERE id = ?', LienzoClock.now(), trashId)
  return trashEntry(store, trashId)!
}

function restoreItems(w: Writer, memberIds: Array<[EntityType, string]>, skipping: ReadonlySet<string>): void {
  const store = w.store
  const items: Item[] = []
  for (const [e, id] of memberIds) {
    if (e !== 'item' || skipping.has(id)) continue
    const i = store.item(id, true)
    if (i) items.push(i)
  }
  items.sort((a, b) => (a.kind === 'column' ? 0 : 1) - (b.kind === 'column' ? 0 : 1))
  const columns = new Set<string>()
  for (const i of items) {
    if (!i.deleted || !store.board(i.boardId)) continue
    const n = copyItem(i, { deleted: false })
    if (i.parentItemId != null) {
      const column = store.item(i.parentItemId)
      if (column && column.kind === 'column' && column.boardId === i.boardId) columns.add(i.parentItemId)
      else n.parentItemId = null
    }
    w.commitItem(n, i)
    if (i.kind === 'column') columns.add(i.id)
  }
  for (const [entity, id] of memberIds) {
    if (entity !== 'connection') continue
    const c = connectionRow(w, id)
    if (!c || !c.deleted) continue
    const from = store.item(c.fromId)
    const to = store.item(c.toId)
    if (!from || !to) continue
    if (from.boardId !== c.boardId || to.boardId !== c.boardId) continue
    w.commitConnection({ ...c, deleted: false }, c)
  }
  for (const column of [...columns].sort()) w.layoutColumn(column)
}

/** Ends a trash entry's restorability (retention): rows stay soft-deleted as markers. */
export function purgeTrash(w: Writer, trashId: string): void {
  w.db.run('UPDATE trash SET purged_at = ? WHERE id = ? AND purged_at IS NULL', LienzoClock.now(), trashId)
  w.modifiedOtherRows = true
}

function trashEntityFrom(raw: string | null): TrashEntity {
  return raw === 'board' || raw === 'folder' ? raw : 'item'
}

const TRASH_COLUMNS = 'id, entity, entity_id, board_id, parent_id, card_id, title, batch_id, actor, deleted_at, restored_at, purged_at'

function trashEntryFromRow(r: SqlRow): TrashEntry {
  return {
    id: r.string('id') ?? '', entity: trashEntityFrom(r.string('entity')),
    entityId: r.string('entity_id') ?? '', boardId: r.string('board_id') ?? '', parentId: r.string('parent_id'),
    cardId: r.string('card_id'), title: r.string('title') ?? '', batchId: r.string('batch_id') ?? '',
    actor: r.string('actor') ?? '', deletedAt: r.double('deleted_at') ?? 0, restoredAt: r.double('restored_at'),
    purgedAt: r.double('purged_at'),
  }
}

/** Restorable entries, newest first. */
export function trashList(store: LienzoStore): TrashEntry[] {
  return store.db
    .query(
      `SELECT ${TRASH_COLUMNS} FROM trash t\n` +
        'WHERE restored_at IS NULL AND purged_at IS NULL\n' +
        "  AND ((entity = 'board' AND EXISTS (SELECT 1 FROM boards b WHERE b.id = t.entity_id AND b.deleted = 1))\n" +
        "    OR (entity = 'item' AND EXISTS (SELECT 1 FROM items i WHERE i.id = t.entity_id AND i.deleted = 1))\n" +
        "    OR (entity = 'folder' AND EXISTS (SELECT 1 FROM folders f WHERE f.id = t.entity_id AND f.deleted = 1)))\n" +
        'ORDER BY deleted_at DESC, rowid DESC',
    )
    .map(trashEntryFromRow)
}

export function trashEntry(store: LienzoStore, id: string): TrashEntry | null {
  const row = store.db.queryOne(`SELECT ${TRASH_COLUMNS} FROM trash WHERE id = ?`, id)
  return row ? trashEntryFromRow(row) : null
}

export function trashEntryForEntity(store: LienzoStore, entityId: string): TrashEntry | null {
  return trashList(store).find((e) => e.entityId === entityId) ?? null
}
