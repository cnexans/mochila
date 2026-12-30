// Port of LienzoCore `Writer+Ops.swift` / `WriterOps.kt`: the board, card and connection operations of a write.
import type { ElementPreset } from './elements'
import { TextScale, itemElement } from './elements'
import { LienzoError } from './errors'
import { Geometry, Rect, compareDouble } from './geometry'
import type { Placement, PlacementDirection, Point } from './geometry'
import { IdGenerator } from './identifiers'
import type { JsonObject } from './json'
import { LayoutEngine, swiftRound } from './layout'
import type { LayoutMode, LayoutNode } from './layout'
import type { LinkMetadata } from './links'
import { ParsedUrl, URLTools, YouTube } from './links'
import type {
  Board, BoardPermission, Connection, ConnectionPoint, ConnectionShape, ConnectionStyle, Item, ItemColor, ItemContent, ItemKind,
} from './models'
import {
  boardToJson, copyItem, estimatedHeight, itemKindDefaultWidth, itemToJson, makeBoard, makeConnection, makeItem,
} from './models'
import { LienzoClock, containsLineBreak, normalizeLineEndings, trimSwiftWhitespaceAndNewlines } from './swiftText'
import { keepingWikiLinks } from './wikiRewrite'
import type { Some, Writer } from './writer'

/** A board created by `createBoard`, with the card added to its parent (if any). */
export interface BoardCreation {
  board: Board
  card: Item | null
}

export function boardCreationToJson(c: BoardCreation): JsonObject {
  const o: JsonObject = { board: boardToJson(c.board) }
  if (c.card) o.card = itemToJson(c.card)
  return o
}

/** Specification of a new card. */
export interface NewItem {
  kind: ItemKind
  content: ItemContent
  color?: ItemColor | null
  w?: number | null
  h?: number | null
  /** Default: `auto`. */
  placement?: Placement
  columnId?: string | null
  columnIndex?: number | null
}

const AUTO: Placement = { type: 'auto' }

export const NewItem = {
  note(text: string, color: ItemColor | null = null, placement: Placement = AUTO): NewItem {
    return { kind: 'note', content: { text }, color, placement }
  },
  column(title: string, placement: Placement = AUTO): NewItem {
    return { kind: 'column', content: { title }, placement }
  },
  link(url: string, title: string | null = null, metadata: LinkMetadata | null = null, placement: Placement = AUTO): NewItem {
    return {
      kind: 'link',
      content: contentWith({ url }, {
        title: title ?? metadata?.title, summary: metadata?.summary, imageURL: metadata?.imageURL,
        siteName: metadata?.siteName, channel: metadata?.channel, contentType: metadata?.contentType,
      }),
      placement,
    }
  },
  image(assetId: string, title: string | null = null, placement: Placement = AUTO): NewItem {
    return { kind: 'image', content: contentWith({ assetId }, { title }), placement }
  },
  ref(boardId: string, itemId: string | null = null, placement: Placement = AUTO): NewItem {
    return { kind: 'ref', content: contentWith({ linkedBoardId: boardId }, { linkedItemId: itemId }), placement }
  },
}

/** A content patch: `null`/`undefined` removes the field. */
type ContentPatch = { [K in keyof ItemContent]?: ItemContent[K] | null }

/** Copy of `c` with the fields of `patch` set (null or undefined values clear the field). */
export function contentWith(c: ItemContent, patch: ContentPatch): ItemContent {
  const out: { [k: string]: unknown } = { ...c }
  for (const k of Object.keys(patch)) {
    const v = (patch as { [k: string]: unknown })[k]
    if (v == null) delete out[k]
    else out[k] = v
  }
  return out as ItemContent
}

/** Changes to a card; absent (or null) fields are left unchanged (`{ value: null }` clears a nullable field). */
export interface ItemPatch {
  text?: string | null
  title?: string | null
  url?: string | null
  summary?: string | null
  imageURL?: string | null
  siteName?: string | null
  color?: Some<ItemColor | null> | null
  x?: number | null
  y?: number | null
  w?: number | null
  h?: Some<number | null> | null
  z?: number | null
  linkedBoardId?: string | null
  linkedItemId?: Some<string | null> | null
  /** link/video: stored preview image asset (must exist; `""` clears). */
  imageAssetId?: string | null
  /** link: stored site icon asset (must exist; `""` clears). */
  iconAssetId?: string | null
  /** link: mime type of the page (`""` clears). */
  contentType?: string | null
  /** video: channel name (`""` clears). */
  channel?: string | null
  /**
   * note only: turns it into this element (`note` = the plain card). When the look changes, the card takes the element's
   * width and an automatic height, unless the patch sets them.
   */
  element?: ElementPreset | null
  /**
   * text elements only: size of the letters (`TextScale`); `{ value: null }` back to the default. Unless the patch sets
   * them, the width and a stored height scale with the letters. A note that stops being a text element loses its size.
   */
  fontSize?: Some<number | null> | null
}

export function itemPatchIsEmpty(p: ItemPatch): boolean {
  return p.text == null && p.title == null && p.url == null && p.summary == null && p.imageURL == null && p.siteName == null &&
    p.imageAssetId == null && p.iconAssetId == null && p.contentType == null && p.channel == null &&
    p.color == null && p.x == null && p.y == null && p.w == null && p.h == null && p.z == null && p.linkedBoardId == null &&
    p.linkedItemId == null && p.element == null && p.fontSize == null
}

/** Where `moveItems` puts cards. */
export type MoveTarget =
  | { type: 'to'; x: number; y: number }
  | { type: 'by'; dx: number; dy: number }
  | { type: 'near'; itemId: string; direction: PlacementDirection }
  | { type: 'intoColumn'; columnId: string; index: number | null }
  | { type: 'outOfColumn' }
  | { type: 'toBoard'; boardId: string; placement: Placement }

export const MoveTarget = {
  to: (x: number, y: number): MoveTarget => ({ type: 'to', x, y }),
  by: (dx: number, dy: number): MoveTarget => ({ type: 'by', dx, dy }),
  near: (itemId: string, direction: PlacementDirection = 'right'): MoveTarget => ({ type: 'near', itemId, direction }),
  intoColumn: (columnId: string, index: number | null = null): MoveTarget => ({ type: 'intoColumn', columnId, index }),
  outOfColumn: { type: 'outOfColumn' } as MoveTarget,
  toBoard: (boardId: string, placement: Placement = { type: 'auto' }): MoveTarget => ({ type: 'toBoard', boardId, placement }),
}

/** Ids removed by a delete. */
export interface DeleteResult {
  items: string[]
  connections: string[]
  boards: string[]
}

function mergeDeleteResult(into: DeleteResult, o: DeleteResult): void {
  for (const id of o.items) if (!into.items.includes(id)) into.items.push(id)
  for (const id of o.connections) if (!into.connections.includes(id)) into.connections.push(id)
  for (const id of o.boards) if (!into.boards.includes(id)) into.boards.push(id)
}

export function deleteResultToJson(r: DeleteResult): JsonObject {
  return { items: [...r.items], connections: [...r.connections], boards: [...r.boards] }
}

/** Changes to a connection (absent = unchanged; `{ value: null }` clears). */
export interface ConnectionPatch {
  label?: Some<string | null> | null
  color?: Some<ItemColor | null> | null
  style?: Some<ConnectionStyle | null> | null
  /** Changing the shape without `points` drops the bend points of the previous shape. */
  shape?: Some<ConnectionShape | null> | null
  points?: Some<ConnectionPoint[] | null> | null
}

// MARK: - Boards

export function validateBoardTitle(raw: string): string {
  const t = trimSwiftWhitespaceAndNewlines(raw)
  if (t.length === 0) throw LienzoError.invalid('board title cannot be empty')
  if (t.includes('/')) throw LienzoError.invalid("board titles cannot contain '/' (it separates path components)")
  if (containsLineBreak(t)) throw LienzoError.invalid('board titles must be a single line')
  return t
}

export function sanitizeBoardTitle(raw: string): string {
  const t = trimSwiftWhitespaceAndNewlines(normalizeLineEndings(raw).replaceAll('/', '-').replaceAll('\n', ' '))
  return t.length === 0 ? 'Sin título' : t
}

/**
 * Creates a board (and its card on the parent board). With `folderId` (only without a parent: `invalid` otherwise)
 * the new top-level board goes in that live folder.
 */
export function createBoard(
  w: Writer, title: string, parentId: string | null = null, placement: Placement = AUTO,
  permission: BoardPermission = 'free', cardColor: ItemColor | null = null, folderId: string | null = null,
): BoardCreation {
  const t = validateBoardTitle(title)
  if (parentId != null) {
    w.store.requireBoard(parentId)
    w.checkWritable(parentId)
  }
  if (folderId != null) {
    if (parentId != null) {
      throw LienzoError.invalid('a board inside another board cannot be in a folder', 'give a parent board or a folder, not both')
    }
    w.store.requireFolder(folderId)
  }
  const board = w.commitBoard(makeBoard({ title: t, parentId, permission, folderId, updatedBy: w.actor }), null)
  const card = parentId != null ? addBoardCard(w, board.id, parentId, placement, cardColor) : null
  return { board, card }
}

export function addBoardCard(w: Writer, boardId: string, parentId: string, placement: Placement, color: ItemColor | null): Item {
  const item = makeItem({
    boardId: parentId, kind: 'board', z: w.nextZ(parentId), color, content: { linkedBoardId: boardId }, updatedBy: w.actor,
  })
  const pos = position(w, item.w, estimatedHeight(item), parentId, placement, new Set())
  item.x = pos.x
  item.y = pos.y
  return w.commitItem(item, null)
}

/** Renames a board; `[[wiki links]]` naming it (or a descendant by path, or its board/ref cards) are rewritten. */
export function renameBoard(w: Writer, id: string, title: string): Board {
  const before = w.store.requireBoard(id)
  const renamed: Board = { ...before, title: validateBoardTitle(title) }
  if (renamed.title === before.title) return w.commitBoard(renamed, before)
  const boards = new Set<string>([id, ...w.store.descendantIds(id)])
  const cards = new Set<string>(w.cardsLinking(id).map((c) => c.id))
  return keepingWikiLinks(w, boards, cards, () => w.commitBoard(renamed, before))
}

/** Agents may only make a board stricter; relaxing is reserved to the user. */
export function setPermission(w: Writer, id: string, permission: BoardPermission): Board {
  const before = w.store.requireBoard(id)
  const changed: Board = { ...before, permission }
  w.checkPermissionChange(before, changed)
  return w.commitBoard(changed, before)
}

/** Soft-deletes a board, its descendants, their cards and connections, and its card on the parent. */
export function deleteBoard(w: Writer, id: string): DeleteResult {
  const store = w.store
  const root = store.requireBoard(id)
  const result: DeleteResult = { items: [], connections: [], boards: [] }
  const ids = [root.id, ...store.descendantIds(root.id)]
  // Deepest first so children are gone before their parents.
  for (const boardId of ids.reverse()) {
    const board = store.board(boardId)
    if (!board) continue
    for (const c of store.connections(boardId)) {
      deleteConnection(w, c)
      result.connections.push(c.id)
    }
    for (const item of store.items(boardId)) {
      w.commitItem(copyItem(item, { deleted: true }), item)
      result.items.push(item.id)
    }
    w.commitBoard({ ...board, deleted: true }, board)
    result.boards.push(board.id)
  }
  if (root.parentId != null) {
    for (const card of w.cardsLinking(root.id)) {
      if (card.kind === 'board' && card.boardId === root.parentId) mergeDeleteResult(result, deleteItem(w, card, false))
    }
  }
  return result
}

/**
 * Reparents a board (null = top level: a board that already is keeps its folder; use `moveBoardTo` to choose the
 * folder or the root); its board card moves to the new parent. `[[wiki links]]` that stop resolving
 * to the board, a descendant (paths change) or its board card are rewritten in the same batch.
 */
export function moveBoard(w: Writer, id: string, parentId: string | null, placement: Placement = AUTO): Board {
  const held = wikiTargetsOfBoardMove(w, id)
  return keepingWikiLinks(w, held.boards, held.items, () => reparentBoard(w, id, parentId, placement))
}

/** What a move of `boardId` can break: links to the board or its descendants and to its board cards. */
export function wikiTargetsOfBoardMove(w: Writer, boardId: string): { boards: Set<string>; items: Set<string> } {
  if (!w.store.board(boardId)) return { boards: new Set(), items: new Set() }
  const boards = new Set<string>([boardId, ...w.store.descendantIds(boardId)])
  const items = new Set<string>(w.cardsLinking(boardId).filter((c) => c.kind === 'board').map((c) => c.id))
  return { boards, items }
}

/**
 * `moveBoard` without the wiki link rewrite (the caller holds the links). Without a parent the board goes to the top
 * level: in `folderId` when given (`{ value: null }` = the root, outside any folder); when omitted, a board that is
 * already top-level keeps its folder and one leaving a board goes to the root.
 */
export function reparentBoard(
  w: Writer, id: string, parentId: string | null, placement: Placement = AUTO, folderId: Some<string | null> | null = null,
): Board {
  const store = w.store
  const before = store.requireBoard(id)
  if (parentId != null) {
    store.requireBoard(parentId)
    const descendants = store.descendantIds(id)
    if (parentId === id || descendants.includes(parentId)) {
      const path = store.path(parentId)
      throw new LienzoError(
        'cycle', `cannot move '${before.title}' into ${path}: it would become its own ancestor`,
        "choose a parent outside the board's subtree",
      )
    }
  }
  const folder: string | null =
    parentId != null ? null : folderId != null ? folderId.value : before.parentId == null ? before.folderId : null
  if (before.parentId === parentId) {
    if (parentId != null || before.folderId === folder) return before
    return w.commitBoard({ ...before, folderId: folder }, before)
  }
  const moved = w.commitBoard({ ...before, parentId, folderId: folder }, before)
  const oldCards = w.cardsLinking(id).filter((c) => c.kind === 'board')
  if (parentId != null) {
    const card = oldCards[0]
    if (card) {
      const n = copyItem(card, { boardId: parentId, parentItemId: null, z: w.nextZ(parentId) })
      for (const c of store.connectionsOf(card.id)) deleteConnection(w, c)
      const pos = position(w, n.w, estimatedHeight(n), parentId, placement, new Set([card.id]))
      n.x = pos.x
      n.y = pos.y
      w.commitItem(n, card)
      w.untrashed(() => {
        for (const extra of oldCards.slice(1)) deleteItem(w, extra, false)
      })
    } else {
      addBoardCard(w, id, parentId, placement, null)
    }
  } else {
    // The board card leaves with the move: not a deletion to restore from the trash.
    w.untrashed(() => {
      for (const card of oldCards) deleteItem(w, card, false)
    })
  }
  w.reindexChildLink(id)
  return moved
}

// MARK: - Connections

/** Bend points belong to the shape they were drawn for. */
function changeShape(c: Connection, shape: ConnectionShape | null): void {
  if (shape === c.shape) return
  c.shape = shape
  c.points = null
}

/** Connects two cards of the same board (updates the existing from→to connection if there is one). */
export function connect(
  w: Writer, fromId: string, toId: string, label: string | null = null, color: ItemColor | null = null,
  style: ConnectionStyle | null = null, shape: ConnectionShape | null = null,
): Connection {
  const from = w.store.requireItem(fromId)
  const to = w.store.requireItem(toId)
  if (from.id === to.id) throw LienzoError.invalid('cannot connect a card to itself')
  if (from.boardId !== to.boardId) {
    throw LienzoError.invalid('connections must join cards of the same board', 'use a ref card (`lienzo link`) to point across boards')
  }
  const cleanLabel = label ? label : null
  const existing = w.store.connectionsOf(from.id).find((c) => c.fromId === from.id && c.toId === to.id)
  if (existing) {
    const n: Connection = { ...existing }
    if (cleanLabel != null) n.label = cleanLabel
    if (color != null) n.color = color
    if (style != null) n.style = style
    if (shape != null) changeShape(n, shape)
    return w.commitConnection(n, existing)
  }
  return w.commitConnection(
    makeConnection({ boardId: from.boardId, fromId: from.id, toId: to.id, label: cleanLabel, color, style, shape, updatedBy: w.actor }), null,
  )
}

export function updateConnection(w: Writer, id: string, patch: ConnectionPatch): Connection {
  const before = w.store.connection(id)
  if (!before) throw LienzoError.notFound('connection', id)
  const c: Connection = { ...before }
  if (patch.label != null) c.label = patch.label.value ? patch.label.value : null
  if (patch.color != null) c.color = patch.color.value
  if (patch.style != null) c.style = patch.style.value
  if (patch.shape != null) changeShape(c, patch.shape.value)
  if (patch.points != null) c.points = patch.points.value
  return w.commitConnection(c, before)
}

/** Removes a connection by id. */
export function disconnect(w: Writer, id: string): Connection {
  const c = w.store.connection(id)
  if (!c) throw LienzoError.notFound('connection', id)
  deleteConnection(w, c)
  return c
}

/** Removes from→to connections (or to→from when there is none in that direction). */
export function disconnectBetween(w: Writer, fromId: string, toId: string): Connection[] {
  const all = w.store.connectionsOf(fromId)
  let matches = all.filter((c) => c.fromId === fromId && c.toId === toId)
  if (matches.length === 0) matches = all.filter((c) => c.fromId === toId && c.toId === fromId)
  if (matches.length === 0) throw new LienzoError('not_found', `no connection between ${fromId} and ${toId}`)
  for (const c of matches) deleteConnection(w, c)
  return matches
}

// MARK: - Items: add

/** Adds a card; normalizes content per kind and places it (free slot, near a card, at a point, or in a column). */
export function addItem(w: Writer, boardId: string, spec: NewItem): Item {
  const store = w.store
  const board = store.requireBoard(boardId)
  let kind = spec.kind
  let content: ItemContent = { ...spec.content }
  let h = spec.h ?? null
  const placement = spec.placement ?? AUTO
  if (spec.w != null) Geometry.validateSize(spec.w, 'width')
  if (h != null) Geometry.validateSize(h, 'height')
  switch (kind) {
    case 'note':
    {
      let size: number | null = null
      if (content.fontSize != null) {
        if (content.look !== 'text') throw LienzoError.invalid('fontSize only applies to text elements', 'add it with element text')
        size = TextScale.validated(content.fontSize)
      }
      content = contentWith({ text: content.text ?? '' }, content.look != null ? { look: content.look, icon: content.icon, fontSize: size } : {})
      break
    }
    case 'link':
    case 'video': {
      const raw = content.url ?? (content.videoId != null ? `https://www.youtube.com/watch?v=${content.videoId}` : '')
      const url = URLTools.normalize(raw)
      if (url == null) throw LienzoError.invalid(`a ${kind} needs a valid URL (got '${raw}')`)
      content = contentWith(content, { url })
      const vid = YouTube.videoId(url)
      if (vid != null) {
        kind = 'video'
        content = contentWith(content, {
          videoId: vid, imageURL: content.imageURL ?? YouTube.thumbnailURL(vid), summary: null, siteName: null,
          iconAssetId: null, contentType: null,
        })
      } else if (kind === 'video') {
        throw LienzoError.invalid(`not a YouTube URL: ${url}`, 'add it as a link instead')
      } else {
        if (content.siteName == null) content = contentWith(content, { siteName: ParsedUrl.parse(url)?.host ?? null })
        content = contentWith(content, { videoId: null, channel: null })
      }
      // Preview assets must exist in this library.
      if (content.imageAssetId != null && !store.asset(content.imageAssetId)) content = contentWith(content, { imageAssetId: null })
      if (content.iconAssetId != null && !store.asset(content.iconAssetId)) content = contentWith(content, { iconAssetId: null })
      content = contentWith(content, { text: null, assetId: null, linkedBoardId: null, linkedItemId: null })
      break
    }
    case 'image': {
      const asset = content.assetId != null ? store.asset(content.assetId) : null
      if (!asset) throw new LienzoError('not_found', `asset not found: ${content.assetId ?? '(none)'}`, 'import the file first')
      content = contentWith({ assetId: asset.id }, { title: content.title })
      break
    }
    case 'ref': {
      const target = content.linkedBoardId != null && store.board(content.linkedBoardId) ? content.linkedBoardId : null
      if (target == null) throw new LienzoError('not_found', `target board not found: ${content.linkedBoardId ?? '(none)'}`)
      const tid = content.linkedItemId
      if (tid != null) {
        const t = store.item(tid)
        if (!t || t.boardId !== target) throw new LienzoError('not_found', `target card not found in board ${target}: ${tid}`)
      }
      content = contentWith({ linkedBoardId: target }, { linkedItemId: tid })
      break
    }
    case 'column': {
      const title = trimSwiftWhitespaceAndNewlines(content.title ?? '')
      if (title.length === 0) throw LienzoError.invalid('a column needs a title')
      content = { title }
      break
    }
    case 'board':
      throw LienzoError.invalid('board cards are created with createBoard', 'use `board new` / `add board`')
  }
  const width = spec.w ?? itemKindDefaultWidth[kind]
  if (kind === 'image' && spec.h == null) {
    const asset = content.assetId != null ? store.asset(content.assetId) : null
    const aw = asset?.width
    const ah = asset?.height
    if (aw != null && ah != null && aw > 0) h = swiftRound((width * ah) / aw)
  }
  const item = makeItem({
    boardId: board.id, kind, w: width, h, z: w.nextZ(board.id), color: spec.color ?? null, content, updatedBy: w.actor,
  })
  if (spec.columnId != null) {
    const column = requireColumn(w, spec.columnId, board.id)
    if (kind === 'column') throw LienzoError.invalid('columns cannot be nested')
    item.parentItemId = column.id
    item.sortIndex = sortIndexInColumn(w, column.id, spec.columnIndex ?? null, new Set())
    const pos = columnSlot(w, column, item.sortIndex)
    item.x = pos.x
    item.y = pos.y
  } else {
    const pos = position(w, item.w, estimatedHeight(item), board.id, placement, new Set())
    item.x = pos.x
    item.y = pos.y
  }
  const committed = w.commitItem(item, null)
  // Cards added to it later in this write grow it: it is re-placed if it would overlap.
  if (committed.kind === 'column' && placement.type !== 'at') {
    w.autoPlacedColumns.set(committed.id, { placement, x: committed.x, y: committed.y })
  }
  return committed
}

export function addNote(
  w: Writer, boardId: string, text: string, color: ItemColor | null = null, width: number | null = null,
  placement: Placement = AUTO, columnId: string | null = null,
): Item {
  return addItem(w, boardId, { kind: 'note', content: { text }, color, w: width, placement, columnId })
}

export function addLink(
  w: Writer, boardId: string, url: string, title: string | null = null, metadata: LinkMetadata | null = null,
  color: ItemColor | null = null, placement: Placement = AUTO, columnId: string | null = null,
): Item {
  return addItem(w, boardId, { ...NewItem.link(url, title, metadata, placement), color, columnId })
}

export function addColumn(w: Writer, boardId: string, title: string, color: ItemColor | null = null, placement: Placement = AUTO): Item {
  return addItem(w, boardId, { kind: 'column', content: { title }, color, placement })
}

export function addImage(
  w: Writer, boardId: string, assetId: string, title: string | null = null, width: number | null = null,
  placement: Placement = AUTO, columnId: string | null = null,
): Item {
  return addItem(w, boardId, { kind: 'image', content: contentWith({ assetId }, { title }), w: width, placement, columnId })
}

export function addRef(
  w: Writer, boardId: string, targetBoardId: string, targetItemId: string | null = null, color: ItemColor | null = null,
  placement: Placement = AUTO,
): Item {
  return addItem(w, boardId, { ...NewItem.ref(targetBoardId, targetItemId, placement), color })
}

// MARK: - Items: edit

/** Edits a card; a title change keeps the `[[Board#Card]]` links naming it working (board cards: `renameBoard`). */
export function editItem(w: Writer, id: string, patch: ItemPatch): Item {
  const current = w.store.requireItem(id)
  if (current.kind === 'board' || (patch.text == null && patch.title == null && patch.url == null)) return applyEdit(w, id, patch)
  return keepingWikiLinks(w, new Set(), new Set([id]), () => applyEdit(w, id, patch))
}

function applyEdit(w: Writer, id: string, patch: ItemPatch): Item {
  const store = w.store
  const before = store.requireItem(id)
  const item = copyItem(before)
  const set = (p: ContentPatch) => {
    item.content = contentWith(item.content, p)
  }
  if (patch.text != null) {
    if (item.kind !== 'note') throw LienzoError.invalid(`--text only applies to notes (card is a ${item.kind})`, 'use --title')
    set({ text: patch.text })
  }
  if (patch.element != null) {
    const element = patch.element
    if (item.kind !== 'note') throw LienzoError.invalid(`only notes can become an element (card is a ${item.kind})`)
    if ((item.content.look ?? null) !== element.look) {
      if (patch.w == null) item.w = element.width
      if (patch.h == null) item.h = null
    }
    set({ look: element.look, icon: element.icon })
  }
  if (item.kind === 'note' && item.content.look === 'text') {
    if (patch.fontSize != null) {
      const old = item.content.fontSize
      const v = patch.fontSize.value
      set({ fontSize: v == null ? null : TextScale.validated(v) })
      const k = TextScale.factor(item.content.fontSize) / TextScale.factor(old)
      if (k !== 1) {
        if (patch.w == null) item.w = Math.min(Math.max(swiftRound(item.w * k), 1), Geometry.MAX_SIZE)
        if (patch.h == null && item.h != null) item.h = Math.min(Math.max(swiftRound(item.h * k), 1), Geometry.MAX_SIZE)
      }
    }
  } else {
    if (patch.fontSize?.value != null) {
      throw LienzoError.invalid(`fontSize only applies to text elements (card is ${itemElement(item)?.id ?? item.kind})`, 'turn it into text first (element text)')
    }
    if (item.content.fontSize != null) set({ fontSize: null })
  }
  if (patch.title != null) {
    const title = patch.title
    switch (item.kind) {
      // A typed link/video title survives a refresh.
      case 'link':
      case 'video':
        set({ title: title.length === 0 ? null : title, titleEdited: title.length === 0 ? null : true })
        break
      case 'image':
        set({ title: title.length === 0 ? null : title })
        break
      case 'column': {
        const t = trimSwiftWhitespaceAndNewlines(title)
        if (t.length === 0) throw LienzoError.invalid('a column needs a title')
        set({ title: t })
        break
      }
      case 'board': {
        const target = item.content.linkedBoardId
        if (target == null) throw LienzoError.invalid('board card has no board')
        renameBoard(w, target, title)
        break
      }
      case 'note': throw LienzoError.invalid('notes have no separate title', 'edit the first line with --text')
      case 'ref': throw LienzoError.invalid("a reference card shows its target's title")
    }
  }
  if (patch.url != null) {
    const raw = patch.url
    if (item.kind !== 'link' && item.kind !== 'video') throw LienzoError.invalid('--url only applies to links and videos')
    const url = URLTools.normalize(raw)
    if (url == null) throw LienzoError.invalid(`invalid URL: ${raw}`)
    if (item.kind === 'video') {
      const vid = YouTube.videoId(url)
      if (vid == null) throw LienzoError.invalid(`not a YouTube URL: ${url}`, 'add it as a new link card instead')
      if (vid !== item.content.videoId) {
        // The preview described the previous video (its title too, unless this patch gives one).
        if (patch.title == null) set({ title: null, titleEdited: null })
        set({ imageURL: YouTube.thumbnailURL(vid), imageAssetId: null, channel: null })
      }
      set({ videoId: vid })
    } else {
      const vid = YouTube.videoId(url)
      if (vid != null) {
        // A link pointing at a YouTube video becomes a playable video card (as `addItem` does).
        item.kind = 'video'
        const sameUrl = url === item.content.url
        set({ videoId: vid })
        if (patch.title == null && !sameUrl) set({ title: null, titleEdited: null })
        set({
          summary: null, siteName: null, imageURL: YouTube.thumbnailURL(vid), imageAssetId: null, iconAssetId: null,
          contentType: null,
        })
        if (patch.w == null && item.w === itemKindDefaultWidth.link) item.w = itemKindDefaultWidth.video
        if (patch.h == null) item.h = null
      } else if (url !== item.content.url) {
        // Metadata described the previous URL.
        if (patch.title == null) set({ title: null, titleEdited: null })
        set({
          summary: null, imageURL: null, imageAssetId: null, iconAssetId: null, contentType: null,
          siteName: ParsedUrl.parse(url)?.host ?? null,
        })
      }
    }
    set({ url })
  }
  if (patch.summary != null) {
    if (item.kind !== 'link') throw LienzoError.invalid('summary only applies to links')
    set({ summary: patch.summary.length === 0 ? null : patch.summary })
  }
  if (patch.siteName != null) {
    if (item.kind !== 'link') throw LienzoError.invalid('siteName only applies to links')
    set({ siteName: patch.siteName.length === 0 ? null : patch.siteName })
  }
  if (patch.imageURL != null) {
    if (item.kind !== 'link' && item.kind !== 'video') throw LienzoError.invalid('imageURL only applies to links and videos')
    set({ imageURL: patch.imageURL.length === 0 ? null : patch.imageURL })
  }
  if (patch.imageAssetId != null) {
    const a = patch.imageAssetId
    if (item.kind !== 'link' && item.kind !== 'video') throw LienzoError.invalid('imageAssetId only applies to links and videos')
    if (a.length > 0 && !store.asset(a)) throw LienzoError.notFound('asset', a)
    set({ imageAssetId: a.length === 0 ? null : a })
  }
  if (patch.iconAssetId != null) {
    const a = patch.iconAssetId
    if (item.kind !== 'link') throw LienzoError.invalid('iconAssetId only applies to links')
    if (a.length > 0 && !store.asset(a)) throw LienzoError.notFound('asset', a)
    set({ iconAssetId: a.length === 0 ? null : a })
  }
  if (patch.contentType != null) {
    if (item.kind !== 'link') throw LienzoError.invalid('contentType only applies to links')
    set({ contentType: patch.contentType.length === 0 ? null : patch.contentType })
  }
  if (patch.channel != null) {
    if (item.kind !== 'video') throw LienzoError.invalid('channel only applies to videos')
    set({ channel: patch.channel.length === 0 ? null : patch.channel })
  }
  if (patch.linkedBoardId != null) {
    const target = patch.linkedBoardId
    if (item.kind !== 'ref') throw LienzoError.invalid('only reference cards can be retargeted')
    if (!store.board(target)) throw LienzoError.notFound('board', target)
    set({ linkedBoardId: target })
    if (patch.linkedItemId == null) set({ linkedItemId: null })
  }
  if (patch.linkedItemId != null) {
    if (item.kind !== 'ref') throw LienzoError.invalid('only reference cards can be retargeted')
    const tid = patch.linkedItemId.value
    if (tid != null) {
      const t = store.item(tid)
      if (!t || t.boardId !== item.content.linkedBoardId) throw LienzoError.notFound('card in target board', tid)
    }
    set({ linkedItemId: tid })
  }
  if (patch.color != null) item.color = patch.color.value
  if (patch.w != null) {
    Geometry.validateSize(patch.w, 'width')
    const oldH = item.h
    if (item.kind === 'image' && patch.h == null && oldH != null && item.w > 0) item.h = swiftRound((oldH * patch.w) / item.w)
    item.w = patch.w
  }
  if (patch.h != null) {
    if (patch.h.value != null) Geometry.validateSize(patch.h.value, 'height')
    item.h = patch.h.value
  }
  if (patch.z != null) item.z = patch.z
  if (patch.x != null || patch.y != null) {
    if (patch.x != null) Geometry.validateCoordinate(patch.x, 'x')
    if (patch.y != null) Geometry.validateCoordinate(patch.y, 'y')
    item.x = patch.x ?? item.x
    item.y = patch.y ?? item.y
    item.parentItemId = null
  }
  return w.commitItem(item, before)
}

// MARK: - Items: move

export function moveItems(w: Writer, ids: readonly string[], target: MoveTarget): Item[] {
  if (ids.length === 0) return []
  const store = w.store
  const items = ids.map((id) => store.requireItem(id))
  const idSet = new Set(items.map((i) => i.id))
  switch (target.type) {
    case 'to':
      Geometry.validateCoordinate(target.x, 'x')
      Geometry.validateCoordinate(target.y, 'y')
      return translate(w, items, target.x - items[0].x, target.y - items[0].y)
    case 'by':
      return translate(w, items, target.dx, target.dy)
    case 'near': {
      const anchor = store.requireItem(target.itemId)
      if (idSet.has(anchor.id)) throw LienzoError.invalid('cannot place an item next to itself')
      const result: Item[] = []
      for (const i of items) {
        if (i.boardId !== anchor.boardId) {
          throw LienzoError.invalid(`item ${i.id} is on another board than ${anchor.id}`, 'move it to the board first')
        }
        const n = copyItem(i, { parentItemId: null })
        const h = frameHeight(w, n)
        const excluding = new Set(idSet)
        for (const r of result) excluding.delete(r.id)
        const pos = position(w, n.w, h, n.boardId, { type: 'near', itemId: anchor.id, direction: target.direction }, excluding)
        n.x = pos.x
        n.y = pos.y
        result.push(w.commitItem(n, i))
      }
      return result
    }
    case 'intoColumn': {
      const column = requireColumn(w, target.columnId, items[0].boardId)
      const result: Item[] = []
      let insertAt = target.index
      for (const i of items) {
        if (i.boardId !== column.boardId) throw LienzoError.invalid(`item ${i.id} is on another board than the column`)
        if (i.kind === 'column') throw LienzoError.invalid('columns cannot be nested')
        if (i.id === column.id) throw LienzoError.invalid('cannot put a column inside itself')
        const n = copyItem(i, { parentItemId: column.id })
        n.sortIndex = sortIndexInColumn(w, column.id, insertAt, new Set([i.id]))
        const pos = columnSlot(w, column, n.sortIndex)
        n.x = pos.x
        n.y = pos.y
        result.push(w.commitItem(n, i))
        if (insertAt != null) insertAt += 1
      }
      return result
    }
    case 'outOfColumn': {
      const result: Item[] = []
      for (const i of items) {
        const colId = i.parentItemId
        if (colId == null) {
          result.push(i)
          continue
        }
        const n = copyItem(i, { parentItemId: null })
        const anchor = store.item(colId)
        const placement: Placement = anchor ? { type: 'near', itemId: anchor.id, direction: 'right' } : AUTO
        const pos = position(w, n.w, estimatedHeight(n), n.boardId, placement, new Set([i.id]))
        n.x = pos.x
        n.y = pos.y
        result.push(w.commitItem(n, i))
      }
      return result
    }
    case 'toBoard': {
      // `[[Board#Card]]` links to the moved cards (and path links to boards reparented through their
      // board cards) follow them, rewritten in this batch (see `keepingWikiLinks`).
      const heldBoards = new Set<string>()
      const heldItems = new Set<string>()
      for (const i of items) {
        if (i.boardId === target.boardId) continue
        const linked = i.content.linkedBoardId
        if (i.kind === 'board' && linked != null) {
          const t = wikiTargetsOfBoardMove(w, linked)
          for (const b of t.boards) heldBoards.add(b)
          for (const c of t.items) heldItems.add(c)
        } else {
          heldItems.add(i.id)
          if (i.kind === 'column') for (const c of store.columnChildren(i.id)) heldItems.add(c.id)
        }
      }
      return keepingWikiLinks(w, heldBoards, heldItems, () => moveItemsToBoard(w, items, idSet, target.boardId, target.placement))
    }
  }
}

/** `moveItems` to a board without the wiki link rewrite (the caller holds the links). */
function moveItemsToBoard(w: Writer, input: Item[], idSet: Set<string>, boardId: string, placement: Placement): Item[] {
  const store = w.store
  const dest = store.requireBoard(boardId)
  const result: Item[] = []
  // Stable: top-level cards first.
  const items = [...input].sort((a, b) => (a.parentItemId == null ? 0 : 1) - (b.parentItemId == null ? 0 : 1))
  // Everything that travels: the given cards plus the cards inside moved columns (board cards
  // reparent their board instead and stay out of this set).
  const moving = new Set<string>()
  const followers = new Map<string, Item[]>()
  for (const i of items) {
    if (i.boardId === dest.id || i.kind === 'board') continue
    moving.add(i.id)
    if (i.kind === 'column') {
      const kids = store.columnChildren(i.id).filter((c) => !idSet.has(c.id))
      followers.set(i.id, kids)
      for (const k of kids) moving.add(k.id)
    }
  }
  // Connections cannot span boards: drop those whose other end stays behind.
  const moved: Item[] = []
  const columnDelta = new Map<string, [number, number]>()
  for (const id of moving) {
    for (const c of store.connectionsOf(id)) {
      const other = c.fromId === id ? c.toId : c.fromId
      if (!moving.has(other)) deleteConnection(w, c)
    }
  }
  for (const i of items) {
    if (i.boardId === dest.id) {
      result.push(i)
      continue
    }
    const linked = i.content.linkedBoardId
    if (i.kind === 'board' && linked != null) {
      // Moving a board card reparents its board.
      reparentBoard(w, linked, dest.id, placement)
      const now = store.item(i.id)
      if (now) result.push(now)
      continue
    }
    const n = copyItem(i, { boardId: dest.id })
    if (i.parentItemId != null && !idSet.has(i.parentItemId)) n.parentItemId = null
    n.z = w.nextZ(dest.id)
    const p = n.parentItemId
    const d = p != null ? columnDelta.get(p) : undefined
    if (d) {
      n.x += d[0]
      n.y += d[1]
    } else if (p == null) {
      // Cards moved before this one are already on the destination: they are obstacles too.
      const pos = position(w, n.w, frameHeight(w, n), dest.id, placement, new Set())
      n.x = pos.x
      n.y = pos.y
    }
    const committed = w.commitItem(n, i)
    result.push(committed)
    moved.push(committed)
    if (i.kind === 'column') columnDelta.set(i.id, [committed.x - i.x, committed.y - i.y])
    // Children of a moved column follow it, keeping their offset from the column.
    for (const child of followers.get(i.id) ?? []) {
      const c = copyItem(child, { boardId: dest.id })
      c.x += committed.x - i.x
      c.y += committed.y - i.y
      moved.push(w.commitItem(c, child))
    }
  }
  // Connections whose both ends moved follow them to the destination board.
  const seen = new Set<string>()
  for (const item of moved) {
    for (const c of store.connectionsOf(item.id)) {
      if (c.boardId === dest.id || seen.has(c.id)) continue
      seen.add(c.id)
      const f = store.item(c.fromId)
      const t = store.item(c.toId)
      if (f && t && f.boardId === dest.id && t.boardId === dest.id) w.commitConnection({ ...c, boardId: dest.id }, c)
    }
  }
  return result
}

function translate(w: Writer, items: Item[], dx: number, dy: number): Item[] {
  if (!Number.isFinite(dx) || !Number.isFinite(dy)) throw LienzoError.invalid('the offset must be finite')
  return items.map((i) => {
    const n = copyItem(i, { x: i.x + dx, y: i.y + dy, parentItemId: null })
    Geometry.validateCoordinate(n.x, 'x')
    Geometry.validateCoordinate(n.y, 'y')
    return w.commitItem(n, i)
  })
}

// MARK: - Items: duplicate / delete

/** Copies cards (columns bring their children; board cards become refs), with their inner connections. */
export function duplicateItems(w: Writer, ids: readonly string[], dx = 30.0, dy = 30.0): Item[] {
  const store = w.store
  const originals = ids.map((id) => store.requireItem(id))
  for (const o of [...originals]) {
    if (o.kind !== 'column') continue
    for (const c of store.columnChildren(o.id)) if (!originals.some((x) => x.id === c.id)) originals.push(c)
  }
  const map = new Map<string, string>()
  for (const o of originals) map.set(o.id, IdGenerator.make())
  const created: Item[] = []
  const ordered = [...originals].sort((a, b) => (a.kind === 'column' ? 0 : 1) - (b.kind === 'column' ? 0 : 1))
  for (const o of ordered) {
    const n = copyItem(o, {
      id: map.get(o.id)!, createdAt: LienzoClock.now(), x: o.x + dx, y: o.y + dy, z: w.nextZ(o.boardId), deleted: false,
    })
    if (o.parentItemId != null) n.parentItemId = map.get(o.parentItemId) ?? o.parentItemId
    if (o.kind === 'board') {
      n.kind = 'ref'
      n.content = contentWith({}, { linkedBoardId: o.content.linkedBoardId })
    }
    n.version = 0
    created.push(w.commitItem(n, null))
  }
  for (const o of originals) {
    for (const c of store.connectionsOf(o.id)) {
      if (c.fromId !== o.id) continue
      const f = map.get(c.fromId)
      const t = map.get(c.toId)
      if (f == null || t == null) continue
      w.commitConnection({ ...c, id: IdGenerator.make(), fromId: f, toId: t, createdAt: LienzoClock.now() }, null)
    }
  }
  const order = new Map(created.map((c) => [c.id, c]))
  const out: Item[] = []
  for (const id of ids) {
    const n = map.get(id)
    const item = n != null ? order.get(n) : undefined
    if (item) out.push(item)
  }
  return out
}

/** Deletes cards and/or connections by id (`withBoards`: board cards also delete their boards). */
export function deleteEntities(w: Writer, ids: readonly string[], withBoards = false): DeleteResult {
  const store = w.store
  const result: DeleteResult = { items: [], connections: [], boards: [] }
  for (const id of ids) {
    const item = store.item(id)
    if (item) {
      mergeDeleteResult(result, deleteItem(w, item, withBoards))
      continue
    }
    const c = store.connection(id)
    if (c) {
      deleteConnection(w, c)
      result.connections.push(c.id)
    } else if (store.item(id, true) || store.connection(id, true)) {
      continue // already deleted (e.g. a connection removed with its item)
    } else {
      throw LienzoError.notFound('item or connection', id)
    }
  }
  return result
}

export function deleteItem(w: Writer, item: Item, withBoard: boolean): DeleteResult {
  const store = w.store
  const result: DeleteResult = { items: [], connections: [], boards: [] }
  for (const c of store.connectionsOf(item.id)) {
    deleteConnection(w, c)
    result.connections.push(c.id)
  }
  if (item.kind === 'column') {
    const children = store.columnChildren(item.id)
    for (const p of Geometry.columnChildPositions(item, children)) {
      const child = children.find((c) => c.id === p.id)
      if (!child) continue
      w.commitItem(copyItem(child, { parentItemId: null, x: p.x, y: p.y }), child)
    }
  }
  w.commitItem(copyItem(item, { deleted: true }), item)
  result.items.push(item.id)
  const linked = item.content.linkedBoardId
  if (withBoard && item.kind === 'board' && linked != null && store.board(linked)) mergeDeleteResult(result, deleteBoard(w, linked))
  return result
}

export function deleteConnection(w: Writer, c: Connection): void {
  w.commitConnection({ ...c, deleted: true }, c)
}

// MARK: - Placement helpers

export function requireColumn(w: Writer, id: string, boardId: string): Item {
  const c = w.store.item(id)
  if (!c) throw LienzoError.notFound('column', id)
  if (c.kind !== 'column') throw LienzoError.invalid(`${id} is a ${c.kind}, not a column`)
  if (c.boardId !== boardId) throw LienzoError.invalid(`column ${id} is on another board`)
  return c
}

export function sortIndexInColumn(w: Writer, columnId: string, index: number | null, excluding: ReadonlySet<string>): number {
  const children = w.store.columnChildren(columnId).filter((c) => !excluding.has(c.id))
  if (children.length === 0) return 0.0
  if (index == null || index >= children.length) return Math.floor(children[children.length - 1].sortIndex) + 1
  if (index <= 0) return children[0].sortIndex - 1
  return (children[index - 1].sortIndex + children[index].sortIndex) / 2
}

export function columnSlot(w: Writer, column: Item, sortIndex: number): Point {
  const before = w.store.columnChildren(column.id).filter((c) => c.sortIndex < sortIndex)
  let y = column.y + Geometry.COLUMN_HEADER
  for (const c of before) y = y + Geometry.childHeight(c, column) + Geometry.COLUMN_SPACING
  return { x: column.x + Geometry.COLUMN_INSET, y }
}

export function frameHeight(w: Writer, item: Item): number {
  return item.kind === 'column' ? Geometry.columnHeight(item, w.store.columnChildren(item.id)) : estimatedHeight(item)
}

export function position(w: Writer, width: number, h: number, boardId: string, placement: Placement, excluding: ReadonlySet<string>): Point {
  if (placement.type === 'at') {
    Geometry.validateCoordinate(placement.x, 'x')
    Geometry.validateCoordinate(placement.y, 'y')
    return { x: placement.x, y: placement.y }
  }
  const frames = Geometry.frames(w.store.items(boardId))
  const occupied: Rect[] = []
  for (const [id, r] of frames) if (!excluding.has(id)) occupied.push(r)
  if (placement.type === 'auto') return Geometry.findSlot(width, h, occupied)
  const anchor = w.store.item(placement.itemId)
  if (!anchor) throw LienzoError.notFound('item', placement.itemId)
  if (anchor.boardId !== boardId) throw LienzoError.invalid(`--near item ${placement.itemId} is on another board`)
  const anchorFrame = frames.get(anchor.parentItemId ?? anchor.id) ?? { x: anchor.x, y: anchor.y, w: anchor.w, h: estimatedHeight(anchor) }
  return Geometry.findSlot(width, h, occupied, anchorFrame, placement.direction)
}

// MARK: - Auto layout

/** Arranges a board's top-level cards (or `itemIds`) as grid, tree (by connections) or color clusters. */
export function autoLayout(w: Writer, boardId: string, mode: LayoutMode, itemIds: readonly string[] | null = null): Item[] {
  const store = w.store
  store.requireBoard(boardId)
  const all = store.items(boardId)
  const byId = new Map(all.map((i) => [i.id, i]))
  const frames = Geometry.frames(all)
  let selected: Item[]
  if (itemIds != null) {
    // The same card may be named twice (id and prefix, id and title): it moves once.
    const seen = new Set<string>()
    selected = []
    for (const id of itemIds) {
      const i = byId.get(id)
      if (!i) throw LienzoError.notFound('item on this board', id)
      if (!frames.has(i.id) || seen.has(i.id)) continue
      seen.add(i.id)
      selected.push(i)
    }
  } else {
    selected = all.filter((i) => frames.has(i.id))
  }
  if (selected.length === 0) return []
  selected = [...selected].sort((a, b) => compareDouble(a.y, b.y) || compareDouble(a.x, b.x))
  const nodes: LayoutNode[] = selected.map((i) => ({ id: i.id, w: frames.get(i.id)!.w, h: frames.get(i.id)!.h, color: i.color }))
  const selectedIds = new Set(selected.map((i) => i.id))
  let positions: Map<string, Point>
  switch (mode) {
    case 'grid':
      positions = LayoutEngine.grid(nodes)
      break
    case 'cluster':
      positions = LayoutEngine.cluster(nodes)
      break
    case 'tree': {
      const edges = store.connections(boardId)
        .filter((c) => selectedIds.has(c.fromId) && selectedIds.has(c.toId))
        .map((c) => [c.fromId, c.toId] as const)
      positions = LayoutEngine.tree(nodes, edges)
      break
    }
  }
  const currentBox = Rect.boundingBox(selected.map((i) => frames.get(i.id)!)) ?? { x: 0, y: 0, w: 0, h: 0 }
  let ox = currentBox.x
  let oy = currentBox.y
  const others: Rect[] = []
  for (const [id, r] of frames) if (!selectedIds.has(id)) others.push(r)
  const laidOut = nodes.map((n) => ({ x: ox + positions.get(n.id)!.x, y: oy + positions.get(n.id)!.y, w: n.w, h: n.h }))
  if (others.length > 0 && laidOut.some((r) => Geometry.overlaps(r, others) != null)) {
    const ob = Rect.boundingBox(others)
    if (ob) {
      ox = ob.x
      oy = Rect.maxY(ob) + 80
    }
  }
  const moved: Item[] = []
  for (const i of selected) {
    const p = positions.get(i.id)
    if (!p) continue
    const n = copyItem(i, { x: swiftRound(ox + p.x), y: swiftRound(oy + p.y) })
    const dx = n.x - i.x
    const dy = n.y - i.y
    moved.push(w.commitItem(n, i))
    if (i.kind === 'column' && (dx !== 0 || dy !== 0)) {
      for (const c of store.columnChildren(i.id)) w.commitItem(copyItem(c, { x: c.x + dx, y: c.y + dy }), c)
    }
  }
  return moved
}
