// Port of LienzoCore `Models.swift` / `Models.kt`.
//
// Enums are string unions of the raw values. Entities are plain objects (structured-clone friendly): nullable
// entity fields are `T | null`; `ItemContent` fields are optional (absent, never null). The `*ToJson` functions
// give the same JSON as the Swift `Codable` encoding (null fields omitted).
import { LienzoError } from './errors'
import { IdGenerator } from './identifiers'
import type { JsonObject, JsonValue } from './json'
import { arrayValue, jsonGet, requireBool, requireInt, requireTypedDbl, requireTypedStr, typedBool, typedDbl, typedStr } from './json'
import { MarkdownText } from './markdownText'
import { ElementLook, itemFontScale, itemLook } from './elements'
import { LienzoClock, clampToInt, graphemeCount, splitLines, trimSwiftWhitespace, trimSwiftWhitespaceAndNewlines } from './swiftText'

// MARK: - Enums (raw values identical to LienzoCore)

/** Kind of a card on a board. */
export type ItemKind = 'note' | 'link' | 'video' | 'image' | 'board' | 'ref' | 'column'
export const ItemKinds: readonly ItemKind[] = ['note', 'link', 'video', 'image', 'board', 'ref', 'column']
export const itemKindDefaultWidth: Record<ItemKind, number> = {
  note: 220, link: 260, video: 320, image: 240, board: 220, ref: 220, column: 260,
}
export function itemKindFrom(raw: string | null | undefined): ItemKind | null {
  return (ItemKinds as readonly string[]).includes(raw as string) ? (raw as ItemKind) : null
}

/** Named card/connection colors (null = default). */
export type ItemColor = 'white' | 'yellow' | 'green' | 'blue' | 'red' | 'purple'
export const ItemColors: readonly ItemColor[] = ['white', 'yellow', 'green', 'blue', 'red', 'purple']
export function itemColorFrom(raw: string | null | undefined): ItemColor | null {
  return (ItemColors as readonly string[]).includes(raw as string) ? (raw as ItemColor) : null
}
/** null/""/`default`/`none`/`null` -> clear; valid name -> color; unknown -> invalid (`valid` false). */
export function itemColorParse(raw: string | null | undefined): { valid: boolean; color: ItemColor | null } {
  if (raw == null) return { valid: true, color: null }
  const s = trimSwiftWhitespace(raw).toLowerCase()
  if (s.length === 0 || s === 'default' || s === 'none' || s === 'null') return { valid: true, color: null }
  const c = itemColorFrom(s)
  return c ? { valid: true, color: c } : { valid: false, color: null }
}

/** Board permission for agent writes. */
export type BoardPermission = 'free' | 'confirm' | 'readonly'
export const BoardPermissions: readonly BoardPermission[] = ['free', 'confirm', 'readonly']
export const boardPermissionStrictness: Record<BoardPermission, number> = { free: 0, confirm: 1, readonly: 2 }
export function boardPermissionFrom(raw: string | null | undefined): BoardPermission | null {
  return (BoardPermissions as readonly string[]).includes(raw as string) ? (raw as BoardPermission) : null
}

export type ConnectionStyle = 'solid' | 'dashed' | 'dotted'
export const ConnectionStyles: readonly ConnectionStyle[] = ['solid', 'dashed', 'dotted']
export function connectionStyleFrom(raw: string | null | undefined): ConnectionStyle | null {
  return (ConnectionStyles as readonly string[]).includes(raw as string) ? (raw as ConnectionStyle) : null
}

/** How a connection is drawn: one segment, a smooth curve, or straight stretches with rounded corners (`ConnectionRoute`). */
export type ConnectionShape = 'straight' | 'curved' | 'elbow'
export const ConnectionShapes: readonly ConnectionShape[] = ['straight', 'curved', 'elbow']
export function connectionShapeFrom(raw: string | null | undefined): ConnectionShape | null {
  return (ConnectionShapes as readonly string[]).includes(raw as string) ? (raw as ConnectionShape) : null
}

/** A bend point, relative to the midpoint between the centers of the two cards: the bend follows them when they move. */
export interface ConnectionPoint {
  x: number
  y: number
}
/** Most bend points a connection keeps. */
export const MAX_CONNECTION_POINTS = 32

export function connectionPointsFromJson(v: JsonValue): ConnectionPoint[] {
  const list = arrayValue(v)
  if (!list) throw LienzoError.invalid('points must be an array')
  return list.map((p) => ({ x: requireTypedDbl(p, 'x'), y: requireTypedDbl(p, 'y') }))
}

export type BatchStatus = 'applied' | 'pending' | 'undone' | 'discarded'
export function batchStatusFrom(raw: string | null | undefined): BatchStatus | null {
  return raw === 'applied' || raw === 'pending' || raw === 'undone' || raw === 'discarded' ? raw : null
}

/** Entity type recorded in the change log. `folder` (schema v4): a sidebar folder; its changes carry no board id. */
export type EntityType = 'board' | 'item' | 'connection' | 'folder'
export function entityTypeFrom(raw: string | null | undefined): EntityType | null {
  return raw === 'board' || raw === 'item' || raw === 'connection' || raw === 'folder' ? raw : null
}

/** Change-log operation; restoring a soft-deleted entity is recorded as `create`. */
export type ChangeOp = 'create' | 'update' | 'delete'
export function changeOpFrom(raw: string | null | undefined): ChangeOp | null {
  return raw === 'create' || raw === 'update' || raw === 'delete' ? raw : null
}

/** Edge kinds of the links index. */
export type LinkKind = 'child' | 'ref' | 'wiki' | 'connection'
export function linkKindFrom(raw: string | null | undefined): LinkKind | null {
  return raw === 'child' || raw === 'ref' || raw === 'wiki' || raw === 'connection' ? raw : null
}

// MARK: - Content

/** Kind-specific card payload stored as JSON in `items.content` (absent fields omitted). */
export interface ItemContent {
  text?: string
  url?: string
  title?: string
  summary?: string
  /** link: preview image source (og:image), kept as the origin of `imageAssetId`. video: thumbnail URL. */
  imageURL?: string
  siteName?: string
  assetId?: string
  videoId?: string
  linkedBoardId?: string
  linkedItemId?: string
  /** link/video: stored copy of the preview image (asset id). Apps draw it before `imageURL`. */
  imageAssetId?: string
  /** link: site icon (asset id), stored only when there is no preview image; drawn next to the title. */
  iconAssetId?: string
  /** link: mime type of the page or file, set by the preview. */
  contentType?: string
  /** video: YouTube channel name. */
  channel?: string
  /** link/video: `true` when the title was typed by the user or an agent, not fetched. */
  titleEdited?: boolean
  /** note: how it is drawn (`ElementLook`); absent = the plain card. Any text: a look of a later version survives edits. */
  look?: string
  /** note: icon drawn above the text of a shape (`ElementIcon`). */
  icon?: string
  /** note with look `text` only: size of its letters in board units (`TextScale`, 8…400, one decimal); absent = 18. */
  fontSize?: number
}

/** Field order of the Swift/Kotlin encoders (encoding sorts keys anyway). */
const CONTENT_STRING_KEYS = [
  'text', 'url', 'title', 'summary', 'imageURL', 'siteName', 'assetId', 'videoId', 'linkedBoardId', 'linkedItemId',
  'imageAssetId', 'iconAssetId', 'contentType', 'channel', 'look', 'icon',
] as const

export function contentAssetIds(c: ItemContent): string[] {
  return [c.assetId, c.imageAssetId, c.iconAssetId].filter((x): x is string => x != null)
}

export function contentToJson(c: ItemContent): JsonObject {
  const o: JsonObject = {}
  for (const k of CONTENT_STRING_KEYS) {
    const v = c[k]
    if (v != null) o[k] = v
  }
  if (c.titleEdited != null) o.titleEdited = c.titleEdited
  if (c.fontSize != null) o.fontSize = c.fontSize
  return o
}

export function contentFromJson(v: JsonValue | null | undefined): ItemContent {
  const c: ItemContent = {}
  if (v == null || typeof v !== 'object' || Array.isArray(v)) return c
  for (const k of CONTENT_STRING_KEYS) {
    const s = typedStr(v, k)
    if (s != null) c[k] = s
  }
  const edited = typedBool(v, 'titleEdited')
  if (edited != null) c.titleEdited = edited
  const size = typedDbl(v, 'fontSize')
  if (size != null) c.fontSize = size
  return c
}

/** Structural equality of two contents (Kotlin data-class `==`). */
export function contentEquals(a: ItemContent, b: ItemContent): boolean {
  for (const k of CONTENT_STRING_KEYS) if ((a[k] ?? null) !== (b[k] ?? null)) return false
  return (a.titleEdited ?? null) === (b.titleEdited ?? null) && (a.fontSize ?? null) === (b.fontSize ?? null)
}

// MARK: - Entities

/** A board. Boards form a tree via `parentId` (null = root). Timestamps are unix seconds. */
export interface Board {
  id: string
  title: string
  parentId: string | null
  permission: BoardPermission
  /**
   * Folder holding this board in the sidebar (schema v4). Only top-level boards (no `parentId`) are in a folder: the
   * writer clears it whenever the board gets a parent. A folder that is missing or deleted means the root. Local
   * organization: never in `.lienzo` archives or sync documents.
   */
  folderId: string | null
  createdAt: number
  updatedAt: number
  updatedBy: string
  version: number
  deleted: boolean
}

export function makeBoard(p: Partial<Board> & { title: string }): Board {
  const createdAt = p.createdAt ?? LienzoClock.now()
  return {
    id: p.id ?? IdGenerator.make(), title: p.title, parentId: p.parentId ?? null, permission: p.permission ?? 'free',
    folderId: p.folderId ?? null, createdAt, updatedAt: p.updatedAt ?? createdAt, updatedBy: p.updatedBy ?? 'user',
    version: p.version ?? 1, deleted: p.deleted ?? false,
  }
}

/**
 * A sidebar folder (schema v4): an organization-only container with no canvas. It holds boards (top-level ones, which
 * have no board card anywhere) and other folders, at the library root or inside another folder; never inside a
 * board. Folders are not part of board paths, wiki links, deep links, search or permissions.
 */
export interface Folder {
  id: string
  title: string
  /** Parent folder (null = library root). */
  parentId: string | null
  createdAt: number
  updatedAt: number
  updatedBy: string
  version: number
  deleted: boolean
}

export function makeFolder(p: Partial<Folder> & { title: string }): Folder {
  const createdAt = p.createdAt ?? LienzoClock.now()
  return {
    id: p.id ?? IdGenerator.make(), title: p.title, parentId: p.parentId ?? null, createdAt,
    updatedAt: p.updatedAt ?? createdAt, updatedBy: p.updatedBy ?? 'user', version: p.version ?? 1, deleted: p.deleted ?? false,
  }
}

function put(o: JsonObject, k: string, v: JsonValue | undefined) {
  if (v != null) o[k] = v
}

export function boardToJson(b: Board): JsonObject {
  const o: JsonObject = { id: b.id, title: b.title }
  put(o, 'parentId', b.parentId)
  o.permission = b.permission
  put(o, 'folderId', b.folderId)
  o.createdAt = b.createdAt
  o.updatedAt = b.updatedAt
  o.updatedBy = b.updatedBy
  o.version = b.version
  o.deleted = b.deleted
  return o
}

export function boardFromJson(v: JsonValue): Board {
  const permission = boardPermissionFrom(typedStr(v, 'permission'))
  if (!permission) throw LienzoError.invalid('bad permission')
  return {
    id: requireTypedStr(v, 'id'), title: requireTypedStr(v, 'title'), parentId: typedStr(v, 'parentId'), permission,
    folderId: typedStr(v, 'folderId'), createdAt: requireTypedDbl(v, 'createdAt'), updatedAt: requireTypedDbl(v, 'updatedAt'),
    updatedBy: requireTypedStr(v, 'updatedBy'), version: requireInt(v, 'version'), deleted: requireBool(v, 'deleted'),
  }
}

export function folderToJson(f: Folder): JsonObject {
  const o: JsonObject = { id: f.id, title: f.title }
  put(o, 'parentId', f.parentId)
  o.createdAt = f.createdAt
  o.updatedAt = f.updatedAt
  o.updatedBy = f.updatedBy
  o.version = f.version
  o.deleted = f.deleted
  return o
}

export function folderFromJson(v: JsonValue): Folder {
  return {
    id: requireTypedStr(v, 'id'), title: requireTypedStr(v, 'title'), parentId: typedStr(v, 'parentId'),
    createdAt: requireTypedDbl(v, 'createdAt'), updatedAt: requireTypedDbl(v, 'updatedAt'),
    updatedBy: requireTypedStr(v, 'updatedBy'), version: requireInt(v, 'version'), deleted: requireBool(v, 'deleted'),
  }
}

/** A card on a board. Positions are top-left in board coordinates (y grows downward). */
export interface Item {
  id: string
  boardId: string
  kind: ItemKind
  x: number
  y: number
  w: number
  /** null = auto height (use `estimatedHeight`). */
  h: number | null
  z: number
  color: ItemColor | null
  /** Column containing this item (null = free on the canvas). */
  parentItemId: string | null
  /** Order inside the column (ascending). */
  sortIndex: number
  content: ItemContent
  createdAt: number
  updatedAt: number
  updatedBy: string
  version: number
  deleted: boolean
}

export function makeItem(p: Partial<Item> & { boardId: string; kind: ItemKind }): Item {
  const createdAt = p.createdAt ?? LienzoClock.now()
  return {
    id: p.id ?? IdGenerator.make(), boardId: p.boardId, kind: p.kind, x: p.x ?? 0, y: p.y ?? 0,
    w: p.w ?? itemKindDefaultWidth[p.kind], h: p.h ?? null, z: p.z ?? 0, color: p.color ?? null,
    parentItemId: p.parentItemId ?? null, sortIndex: p.sortIndex ?? 0, content: p.content ?? {},
    createdAt, updatedAt: p.updatedAt ?? createdAt, updatedBy: p.updatedBy ?? 'user', version: p.version ?? 1,
    deleted: p.deleted ?? false,
  }
}

/** Deep copy (the content object is not shared). */
export function copyItem(item: Item, patch: Partial<Item> = {}): Item {
  return { ...item, content: { ...item.content }, ...patch }
}

/** Title derivable from the item alone (board/ref cards need the store: use `displayTitle`). */
export function intrinsicTitle(item: Item): string | null {
  const c = item.content
  switch (item.kind) {
    case 'note': return MarkdownText.firstLineTitle(c.text ?? '')
    case 'link':
    case 'video': return c.title ? c.title : (c.url ?? null)
    case 'image': return c.title ? c.title : null
    default: return c.title ?? null
  }
}

/** Height used for layout when the rendered height is unknown (`h == null`). */
export function estimatedHeight(item: Item): number {
  if (item.h != null) return item.h
  const c = item.content
  switch (item.kind) {
    case 'note': {
      const look = itemLook(item)
      if (look) return ElementLook.estimatedHeight(look, c.text ?? '', item.w, c.icon != null, itemFontScale(item))
      const charsPerLine = Math.max(10, (item.w - 24) / 7.2)
      let lines = 0
      for (const line of splitLines(c.text ?? '', false)) lines += Math.max(1, Math.ceil(graphemeCount(line) / charsPerLine))
      return 24 + lines * 19
    }
    // Room for the preview image when the card has one (its source URL or the stored copy).
    case 'link': return c.imageURL == null && c.imageAssetId == null ? 90 : 90 + item.w * 0.52
    case 'video': return (item.w * 9) / 16 + 56
    case 'image': return item.w * 0.75
    case 'board': return 140
    case 'ref': return 90
    case 'column': return 120
  }
}

export function itemToJson(i: Item): JsonObject {
  const o: JsonObject = { id: i.id, boardId: i.boardId, kind: i.kind, x: i.x, y: i.y, w: i.w }
  put(o, 'h', i.h)
  o.z = i.z
  put(o, 'color', i.color)
  put(o, 'parentItemId', i.parentItemId)
  o.sortIndex = i.sortIndex
  o.content = contentToJson(i.content)
  o.createdAt = i.createdAt
  o.updatedAt = i.updatedAt
  o.updatedBy = i.updatedBy
  o.version = i.version
  o.deleted = i.deleted
  return o
}

export function itemFromJson(v: JsonValue): Item {
  const kind = itemKindFrom(typedStr(v, 'kind'))
  if (!kind) throw LienzoError.invalid(`bad item kind ${String(jsonGet(v, 'kind'))}`)
  const colorRaw = typedStr(v, 'color')
  let color: ItemColor | null = null
  if (colorRaw != null) {
    color = itemColorFrom(colorRaw)
    if (!color) throw LienzoError.invalid(`bad color ${colorRaw}`)
  }
  const content = jsonGet(v, 'content')
  if (content == null || typeof content !== 'object' || Array.isArray(content)) throw LienzoError.invalid('missing "content"')
  return {
    id: requireTypedStr(v, 'id'), boardId: requireTypedStr(v, 'boardId'), kind,
    x: requireTypedDbl(v, 'x'), y: requireTypedDbl(v, 'y'), w: requireTypedDbl(v, 'w'), h: typedDbl(v, 'h'),
    z: requireInt(v, 'z'), color, parentItemId: typedStr(v, 'parentItemId'), sortIndex: requireTypedDbl(v, 'sortIndex'),
    content: contentFromJson(content),
    createdAt: requireTypedDbl(v, 'createdAt'), updatedAt: requireTypedDbl(v, 'updatedAt'),
    updatedBy: requireTypedStr(v, 'updatedBy'), version: requireInt(v, 'version'), deleted: requireBool(v, 'deleted'),
  }
}

/** A connection (arrow) between two items of the same board. */
export interface Connection {
  id: string
  boardId: string
  fromId: string
  toId: string
  label: string | null
  color: ItemColor | null
  style: ConnectionStyle | null
  /** Null: never chosen (drawn straight). */
  shape: ConnectionShape | null
  /** Bend points from the source to the target (null when there are none; unused by `straight`). */
  points: ConnectionPoint[] | null
  createdAt: number
  updatedAt: number
  updatedBy: string
  version: number
  deleted: boolean
}

export function makeConnection(p: Partial<Connection> & { boardId: string; fromId: string; toId: string }): Connection {
  const createdAt = p.createdAt ?? LienzoClock.now()
  return {
    id: p.id ?? IdGenerator.make(), boardId: p.boardId, fromId: p.fromId, toId: p.toId, label: p.label ?? null,
    color: p.color ?? null, style: p.style ?? null, shape: p.shape ?? null, points: p.points ?? null, createdAt, updatedAt: p.updatedAt ?? createdAt,
    updatedBy: p.updatedBy ?? 'user', version: p.version ?? 1, deleted: p.deleted ?? false,
  }
}

export function connectionToJson(c: Connection): JsonObject {
  const o: JsonObject = { id: c.id, boardId: c.boardId, fromId: c.fromId, toId: c.toId }
  put(o, 'label', c.label)
  put(o, 'color', c.color)
  put(o, 'style', c.style)
  put(o, 'shape', c.shape)
  put(o, 'points', c.points ? c.points.map((p) => ({ x: p.x, y: p.y })) : null)
  o.createdAt = c.createdAt
  o.updatedAt = c.updatedAt
  o.updatedBy = c.updatedBy
  o.version = c.version
  o.deleted = c.deleted
  return o
}

export function connectionFromJson(v: JsonValue): Connection {
  const colorRaw = typedStr(v, 'color')
  const styleRaw = typedStr(v, 'style')
  let color: ItemColor | null = null
  let style: ConnectionStyle | null = null
  if (colorRaw != null) {
    color = itemColorFrom(colorRaw)
    if (!color) throw LienzoError.invalid(`bad color ${colorRaw}`)
  }
  if (styleRaw != null) {
    style = connectionStyleFrom(styleRaw)
    if (!style) throw LienzoError.invalid(`bad style ${styleRaw}`)
  }
  const shapeRaw = typedStr(v, 'shape')
  const shape = connectionShapeFrom(shapeRaw)
  if (shapeRaw != null && !shape) throw LienzoError.invalid(`bad shape ${shapeRaw}`)
  const pointsRaw = jsonGet(v, 'points')
  const points = pointsRaw == null ? null : connectionPointsFromJson(pointsRaw)
  return {
    id: requireTypedStr(v, 'id'), boardId: requireTypedStr(v, 'boardId'), fromId: requireTypedStr(v, 'fromId'),
    toId: requireTypedStr(v, 'toId'), label: typedStr(v, 'label'), color, style, shape, points,
    createdAt: requireTypedDbl(v, 'createdAt'), updatedAt: requireTypedDbl(v, 'updatedAt'),
    updatedBy: requireTypedStr(v, 'updatedBy'), version: requireInt(v, 'version'), deleted: requireBool(v, 'deleted'),
  }
}

/** Stored binary asset (image). `id` is the sha256 hex of the bytes. */
export interface Asset {
  id: string
  mime: string
  size: number
  originalName: string | null
  width: number | null
  height: number | null
  createdAt: number
}

export function assetIsImage(a: Asset): boolean {
  return a.mime.startsWith('image/')
}

export function assetToJson(a: Asset): JsonObject {
  const o: JsonObject = { id: a.id, mime: a.mime, size: a.size }
  put(o, 'originalName', a.originalName)
  put(o, 'width', a.width)
  put(o, 'height', a.height)
  o.createdAt = a.createdAt
  return o
}

/** A batch groups the changes of one logical operation. */
export interface Batch {
  id: string
  actor: string
  intent: string | null
  status: BatchStatus
  createdAt: number
  /** When this batch is the undo of another batch, that batch's id. */
  undoOf: string | null
}

export function batchToJson(b: Batch): JsonObject {
  const o: JsonObject = { id: b.id, actor: b.actor }
  put(o, 'intent', b.intent)
  o.status = b.status
  o.createdAt = b.createdAt
  put(o, 'undoOf', b.undoOf)
  return o
}

/** One row of the change log. `before`/`after` are the full entity JSON. */
export interface Change {
  seq: number
  batchId: string
  boardId: string | null
  entity: EntityType
  entityId: string
  op: ChangeOp
  actor: string
  before: JsonValue | null
  after: JsonValue | null
  at: number
}

/** Version of the entity after this change. */
export function changeAfterVersion(c: Change): number | null {
  const v = c.after == null ? undefined : jsonGet(c.after, 'version')
  if (typeof v === 'number') return clampToInt(v)
  return null
}

/** `boardId` ∪ previous `boardId` (moves) ∪ board parents (old/new). */
export function changeAffectedBoardIds(c: Change): Set<string> {
  const s = new Set<string>()
  const str = (v: JsonValue | null, k: string) => {
    const x = v == null ? undefined : jsonGet(v, k)
    if (typeof x === 'string') s.add(x)
  }
  if (c.boardId != null) s.add(c.boardId)
  str(c.before, 'boardId')
  if (c.entity === 'board') {
    str(c.after, 'parentId')
    str(c.before, 'parentId')
  }
  return s
}

export function changeToJson(c: Change): JsonObject {
  const o: JsonObject = { seq: c.seq, batchId: c.batchId }
  put(o, 'boardId', c.boardId)
  o.entity = c.entity
  o.entityId = c.entityId
  o.op = c.op
  o.actor = c.actor
  if (c.before != null) o.before = c.before
  if (c.after != null) o.after = c.after
  o.at = c.at
  return o
}

/** A row of the links index. */
export interface Link {
  sourceBoardId: string
  sourceItemId: string | null
  targetBoardId: string
  targetItemId: string | null
  kind: LinkKind
}

export function linkToJson(l: Link): JsonObject {
  const o: JsonObject = { sourceBoardId: l.sourceBoardId }
  put(o, 'sourceItemId', l.sourceItemId)
  o.targetBoardId = l.targetBoardId
  put(o, 'targetItemId', l.targetItemId)
  o.kind = l.kind
  return o
}

/** Full read of a board. */
export interface BoardSnapshot {
  board: Board
  path: string
  items: Item[]
  connections: Connection[]
}

export function boardSnapshotToJson(s: BoardSnapshot): JsonObject {
  return { board: boardToJson(s.board), path: s.path, items: s.items.map(itemToJson), connections: s.connections.map(connectionToJson) }
}

/** (entity, id) pair. */
export interface EntityRef {
  entity: EntityType
  id: string
}

// MARK: - Deep links

export const DeepLink = {
  SCHEME: 'lienzo',

  board(id: string): string {
    return `lienzo://b/${id}`
  },
  item(boardId: string, itemId: string): string {
    return `lienzo://b/${boardId}#${itemId}`
  },

  /** Parses `lienzo://b/<boardId>` or `lienzo://b/<boardId>#<itemId>`. */
  parse(s: string): { boardId: string; itemId: string | null } | null {
    const trimmed = trimSwiftWhitespaceAndNewlines(s)
    if (!trimmed.toLowerCase().startsWith('lienzo://b/')) return null
    const rest = trimmed.substring('lienzo://b/'.length)
    const hash = rest.indexOf('#')
    const board = (hash >= 0 ? rest.substring(0, hash) : rest).replace(/^\/+|\/+$/g, '')
    if (board.length === 0) return null
    const item = hash >= 0 && hash + 1 < rest.length ? rest.substring(hash + 1) : null
    return { boardId: board, itemId: item }
  },
}
