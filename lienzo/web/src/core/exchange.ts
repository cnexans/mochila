// Port of LienzoCore `Exchange.swift` / `Exchange.kt` (+ the whole-buffer half of `ArchiveStream.kt`): the `.lienzo`
// exchange format, Markdown outlines and archive import. Archives are encoded and decoded in memory.
import { TextScale } from './elements'
import { LienzoError } from './errors'
import { Geometry, Rect } from './geometry'
import type { Placement } from './geometry'
import { IdGenerator } from './identifiers'
import type { JsonObject, JsonValue } from './json'
import {
  arrayValue, encodeJson, jsonGet, jsonSet, parseJson, parseJsonBytes, requireInt, requireTypedDbl, requireTypedStr, strictInt,
  typedStr,
} from './json'
import { MarkdownText } from './markdownText'
import type { Board, Connection, Item } from './models'
import {
  boardFromJson, boardToJson, connectionFromJson, connectionToJson, copyItem, itemFromJson, itemKindDefaultWidth, itemToJson,
} from './models'
import type { LienzoStore, WikiLinkIssue } from './store'
import { INT_MAX, LienzoClock, splitLines, trimSwiftWhitespace } from './swiftText'
import type { Writer } from './writer'
import { addBoardCard, addRef, contentWith, sanitizeBoardTitle } from './writerOps'

export type ExportFormat = 'md' | 'json' | 'lienzo'
export function exportFormatFrom(raw: string | null | undefined): ExportFormat | null {
  return raw === 'md' || raw === 'json' || raw === 'lienzo' ? raw : null
}

/** An asset embedded in a `.lienzo` archive (`data` = base64 bytes, absent in plain JSON exports). */
export interface ArchiveAsset {
  id: string
  mime: string
  originalName: string | null
  size: number | null
  width: number | null
  height: number | null
  data: string | null
}

export function archiveAssetToJson(a: ArchiveAsset): JsonObject {
  const o: JsonObject = { id: a.id, mime: a.mime }
  if (a.originalName != null) o.originalName = a.originalName
  if (a.size != null) o.size = a.size
  if (a.width != null) o.width = a.width
  if (a.height != null) o.height = a.height
  if (a.data != null) o.data = a.data
  return o
}

export function archiveAssetFromJson(v: JsonValue): ArchiveAsset {
  return {
    id: requireTypedStr(v, 'id'), mime: requireTypedStr(v, 'mime'), originalName: typedStr(v, 'originalName'),
    size: strictInt(v, 'size'), width: strictInt(v, 'width'), height: strictInt(v, 'height'), data: typedStr(v, 'data'),
  }
}

/**
 * The `.lienzo` exchange format (version 1): a board subtree with its cards, connections and assets.
 * It is how content moves between this app and the other Lienzo apps (export on one, import on another).
 */
export interface LienzoArchive {
  root: string
  boards: Board[]
  items: Item[]
  connections: Connection[]
  assets: ArchiveAsset[]
  exportedAt: number
  format: string
  version: number
}

export function archiveToJson(a: LienzoArchive): JsonObject {
  return {
    format: a.format, version: a.version, exportedAt: a.exportedAt, root: a.root, boards: a.boards.map(boardToJson),
    items: a.items.map(itemToJson), connections: a.connections.map(connectionToJson), assets: a.assets.map(archiveAssetToJson),
  }
}

/** Compact (`.lienzo`) or pretty-printed (`json` export) JSON text with sorted keys. */
export function encodeArchive(archive: LienzoArchive, pretty = false): string {
  return encodeJson(archiveToJson(archive), pretty)
}

/** `encodeArchive` as UTF-8 bytes (the contents of a `.lienzo` file). */
export function encodeArchiveBytes(archive: LienzoArchive, pretty = false): Uint8Array {
  return new TextEncoder().encode(encodeArchive(archive, pretty))
}

/**
 * Decodes and validates an archive (format, version ≤ 1, root board present) from the bytes of a `.lienzo` file
 * (the text encoding is detected, as on the other platforms) or from its text.
 */
export function decodeArchive(data: Uint8Array | string): LienzoArchive {
  let v: JsonValue
  try {
    v = typeof data === 'string' ? parseJson(data) : parseJsonBytes(data)
  } catch (e) {
    if (!(e instanceof LienzoError)) throw e
    throw LienzoError.invalid(`not a valid .lienzo file: ${e.message}`)
  }
  return buildArchive(v)
}

/** Validates a parsed archive. */
export function buildArchive(v: JsonValue): LienzoArchive {
  let a: LienzoArchive
  try {
    const list = (key: string): JsonValue[] => {
      const l = arrayValue(jsonGet(v, key))
      if (!l) throw LienzoError.invalid(`missing "${key}"`)
      return l
    }
    // Fields are decoded in this order on every platform (the first invalid one is the error reported).
    const root = requireTypedStr(v, 'root')
    const boards = list('boards').map(boardFromJson)
    const items = list('items').map(itemFromJson)
    const connections = list('connections').map(connectionFromJson)
    const assets = list('assets').map(archiveAssetFromJson)
    const exportedAt = requireTypedDbl(v, 'exportedAt')
    const format = requireTypedStr(v, 'format')
    const version = requireInt(v, 'version')
    a = { root, boards, items, connections, assets, exportedAt, format, version }
  } catch (e) {
    if (!(e instanceof LienzoError)) throw e
    throw LienzoError.invalid(`not a valid .lienzo file: ${e.message}`)
  }
  if (a.format !== 'lienzo') throw LienzoError.invalid(`unexpected format '${a.format}'`)
  if (a.version > 1) throw LienzoError.invalid(`unsupported .lienzo version ${a.version}`)
  if (!a.boards.some((b) => b.id === a.root)) throw LienzoError.invalid('archive root board missing')
  return a
}

export const LienzoArchive = {
  decode: decodeArchive,
  build: buildArchive,
  encoded: encodeArchiveBytes,
  toJson: archiveToJson,
}

/** Result of importing a `.lienzo` archive; `idMap` maps archive ids to the new library ids. */
export interface ArchiveImportResult {
  rootBoardId: string
  idMap: Map<string, string>
  boardCount: number
  itemCount: number
  connectionCount: number
  assetCount: number
  rootCardId: string | null
  refCardId: string | null
}

export function archiveImportResultToJson(r: ArchiveImportResult): JsonObject {
  const idMap: JsonObject = {}
  for (const [k, v] of r.idMap) jsonSet(idMap, k, v)
  const o: JsonObject = {
    rootBoardId: r.rootBoardId, idMap, boardCount: r.boardCount, itemCount: r.itemCount, connectionCount: r.connectionCount,
    assetCount: r.assetCount,
  }
  if (r.rootCardId != null) o.rootCardId = r.rootCardId
  if (r.refCardId != null) o.refCardId = r.refCardId
  return o
}

// MARK: - Base64

const B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
const B64_VALUES = (() => {
  const t = new Int16Array(128).fill(-1)
  for (let i = 0; i < 64; i++) t[B64.charCodeAt(i)] = i
  return t
})()

/**
 * Base64 accepted in `.lienzo` assets, identical on every platform: the standard alphabet, a length that is a
 * multiple of 4, and `=` padding only at the end (at most two).
 */
export const Base64Text = {
  isAlphabet(c: string): boolean {
    const code = c.charCodeAt(0)
    return c.length === 1 && code < 128 && B64_VALUES[code] >= 0
  },

  isCanonical(s: string): boolean {
    if (s.length % 4 !== 0) return false
    let end = s.length
    while (end > 0 && s[end - 1] === '=') end--
    if (s.length - end > 2) return false
    for (let i = 0; i < end; i++) {
      const code = s.charCodeAt(i)
      if (code >= 128 || B64_VALUES[code] < 0) return false
    }
    return true
  },

  /** Standard base64 with padding. */
  encode(data: Uint8Array): string {
    const parts: string[] = []
    const CHUNK = 3 * 8192
    for (let start = 0; start < data.length; start += CHUNK) {
      const end = Math.min(data.length, start + CHUNK)
      let s = ''
      let i = start
      for (; i + 2 < end; i += 3) {
        const n = (data[i] << 16) | (data[i + 1] << 8) | data[i + 2]
        s += B64[n >> 18] + B64[(n >> 12) & 63] + B64[(n >> 6) & 63] + B64[n & 63]
      }
      if (i < end) {
        const rest = end - i
        const n = (data[i] << 16) | (rest === 2 ? data[i + 1] << 8 : 0)
        s += B64[n >> 18] + B64[(n >> 12) & 63] + (rest === 2 ? B64[(n >> 6) & 63] : '=') + '='
      }
      parts.push(s)
    }
    return parts.join('')
  },

  /** Bytes of canonical base64 text; null when it is not canonical (see `isCanonical`) or its last group has stray bits. */
  decode(s: string): Uint8Array | null {
    if (!Base64Text.isCanonical(s)) return null
    let end = s.length
    while (end > 0 && s[end - 1] === '=') end--
    const padding = s.length - end
    // "x===" style groups (one symbol) cannot occur: canonical text has at most two '='.
    const out = new Uint8Array((s.length / 4) * 3 - padding)
    let o = 0
    for (let i = 0; i < s.length; i += 4) {
      const a = B64_VALUES[s.charCodeAt(i)]
      const b = B64_VALUES[s.charCodeAt(i + 1)]
      const c = i + 2 < end ? B64_VALUES[s.charCodeAt(i + 2)] : 0
      const d = i + 3 < end ? B64_VALUES[s.charCodeAt(i + 3)] : 0
      const n = (a << 18) | (b << 12) | (c << 6) | d
      if (o < out.length) out[o++] = (n >> 16) & 255
      if (o < out.length) out[o++] = (n >> 8) & 255
      if (o < out.length) out[o++] = n & 255
    }
    return out
  },
}

// MARK: - Export

/** Archive of a board (and its descendants with `withChildren`); outside board/ref cards keep their target's title. */
export function exportArchive(store: LienzoStore, boardId: string, withChildren = false, includeAssetData = true): LienzoArchive {
  return store.read(() => {
    const root = store.requireBoard(boardId)
    const boardIds = [root.id]
    if (withChildren) boardIds.push(...store.descendantIds(root.id))
    const included = new Set(boardIds)
    const boards: Board[] = []
    const items: Item[] = []
    const connections: Connection[] = []
    for (const id of boardIds) {
      const b = store.board(id)
      if (!b) continue
      // Folders are local organization: archives never carry them.
      boards.push({ ...b, parentId: b.id === root.id ? null : b.parentId, folderId: null })
      for (const i of store.items(id)) {
        const t = i.content.linkedBoardId
        if ((i.kind === 'board' || i.kind === 'ref') && t != null && !included.has(t)) {
          const n = copyItem(i)
          n.content.title = store.targetTitle(t, i.content.linkedItemId)
          items.push(n)
        } else items.push(i)
      }
      connections.push(...store.connections(id))
    }
    const assets: ArchiveAsset[] = []
    const seen = new Set<string>()
    // Image cards' pictures, then link/video preview images and site icons, in card order.
    const ids: string[] = []
    for (const i of items) {
      if (i.kind === 'image') {
        if (i.content.assetId != null) ids.push(i.content.assetId)
      } else if (i.kind === 'link' || i.kind === 'video') {
        if (i.content.imageAssetId != null) ids.push(i.content.imageAssetId)
        if (i.content.iconAssetId != null) ids.push(i.content.iconAssetId)
      }
    }
    for (const aid of ids) {
      if (seen.has(aid)) continue
      const a = store.asset(aid)
      if (!a) continue
      seen.add(aid)
      let data: string | null = null
      if (includeAssetData) {
        try {
          data = Base64Text.encode(store.assetData(aid))
        } catch {
          data = null
        }
      }
      assets.push({ id: a.id, mime: a.mime, originalName: a.originalName, size: a.size, width: a.width, height: a.height, data })
    }
    return { root: root.id, boards, items, connections, assets, exportedAt: LienzoClock.now(), format: 'lienzo', version: 1 }
  })
}

/** Exports as Markdown outline, pretty JSON (no asset bytes) or `.lienzo`: the bytes of the file to download. */
export function exportBoard(store: LienzoStore, boardId: string, format: ExportFormat, withChildren = false): Uint8Array {
  switch (format) {
    case 'md': return new TextEncoder().encode(renderMarkdown(store, boardId, withChildren ? INT_MAX : 0))
    case 'json': return encodeArchiveBytes(exportArchive(store, boardId, withChildren, false), true)
    case 'lienzo': return encodeArchiveBytes(exportArchive(store, boardId, withChildren, true))
  }
}

/**
 * The bytes of `archive` as a `.lienzo` file, with the data of every asset that has none (an archive from
 * `exportArchive(…, includeAssetData = false)`) read from the asset store. Assets whose bytes are missing are written
 * without data (as `exportArchive` does).
 */
export function writeArchive(store: LienzoStore, archive: LienzoArchive): Uint8Array {
  const assets = archive.assets.map((a): ArchiveAsset => {
    if (a.data != null || !store.assetFiles.has(a.id)) return a
    return { ...a, data: Base64Text.encode(store.assetData(a.id)) }
  })
  return encodeArchiveBytes({ ...archive, assets })
}

// MARK: - Markdown outline

/** Markdown outline of a board (and linked sub-boards down to `depth`; `INT_MAX` = all). */
export function renderMarkdown(store: LienzoStore, boardId: string, depth = 0, wikiIssues = false): string {
  return store.read(() => {
    const out: string[] = []
    renderBoard(store, boardId, depth, 1, wikiIssues, out, new Set())
    return out.join('')
  })
}

export function wikiIssueLine(issue: WikiLinkIssue): string {
  if (issue.problem === 'unresolved') return `⚠ wiki link ${issue.text} unresolved`
  const options = (issue.candidates ?? []).map(
    (c) => (c.entity === 'board' ? (c.path ?? c.title) : `${c.path ?? ''}#${c.title}`) + ` \`${c.id}\``,
  )
  return `⚠ wiki link ${issue.text} ambiguous: ` + options.join(', ')
}

function cardLine(store: LienzoStore, i: Item, conns: Connection[], titles: Map<string, string>, wikiIssues: boolean): string[] {
  const fallback = store.displayTitle(i)
  const title = titles.get(i.id) ?? fallback
  let head = `- [${i.kind}] **${title}** \`${i.id}\``
  if (i.color != null) head += ` (${i.color})`
  const lines: string[] = []
  const c = i.content
  switch (i.kind) {
    case 'note': {
      lines.push(head)
      const body = splitLines(c.text ?? '', false)
      const firstContent = body.findIndex((l) => MarkdownText.strip(l).length > 0)
      const rest = firstContent < 0 ? [] : body.slice(firstContent + 1)
      for (const l of rest) {
        const blank = trimSwiftWhitespace(l).length === 0
        if (blank && rest.length === 1) continue
        // Blank lines keep the paragraph break as a bare quote marker (no trailing space).
        lines.push(blank ? '  >' : `  > ${l}`)
      }
      if (wikiIssues) for (const issue of store.wikiLinkIssues(i)) lines.push('  ' + wikiIssueLine(issue))
      break
    }
    case 'link':
      head += ` — ${c.url ?? ''}`
      lines.push(head)
      if (c.summary != null) lines.push('  > ' + MarkdownText.snippet(c.summary, 200))
      break
    case 'video':
      lines.push(head + ` — ▶ ${c.url ?? ''}`)
      break
    case 'image': {
      let extra = ''
      const a = c.assetId != null ? store.asset(c.assetId) : null
      if (a) extra = ` — image ${a.width ?? 0}×${a.height ?? 0} ${a.mime}`
      lines.push(head + extra)
      break
    }
    case 'board': {
      const t = c.linkedBoardId
      lines.push(t != null ? head + ` — ▸ sub-board · ${store.itemCount(t)} cards · ${store.path(t)}` : head)
      break
    }
    case 'ref': {
      const t = c.linkedBoardId
      if (t != null) {
        let target = store.path(t)
        if (c.linkedItemId != null) target += `#${c.linkedItemId}`
        if (store.refTargetDeleted(i)) target += ' (deleted)'
        lines.push(`${head} — ↗ ${target}`)
      } else lines.push(head)
      break
    }
    case 'column':
      lines.push(head)
      break
  }
  for (const conn of conns) {
    if (conn.fromId !== i.id) continue
    const label = conn.label != null ? ` "${conn.label}"` : ''
    lines.push(`  → ${titles.get(conn.toId) ?? conn.toId} \`${conn.toId}\`${label}`)
  }
  return lines
}

const cmp = (a: number, b: number) => (a < b ? -1 : a > b ? 1 : 0)

function renderBoard(
  store: LienzoStore, boardId: string, depth: number, level: number, wikiIssues: boolean, out: string[], visited: Set<string>,
): void {
  if (visited.has(boardId)) return
  visited.add(boardId)
  const snap = store.snapshot(boardId)
  const h = '#'.repeat(Math.min(level, 6))
  out.push(`${h} ${snap.board.title}\n\n`)
  out.push(
    `\`${snap.board.id}\` · ${snap.path} · permission: ${snap.board.permission} · ${snap.items.length} cards · ${snap.connections.length} connections\n\n`,
  )
  const titles = new Map<string, string>()
  for (const i of snap.items) titles.set(i.id, store.displayTitle(i))
  const ids = new Set(snap.items.map((i) => i.id))
  const top = snap.items.filter((i) => i.parentItemId == null || !ids.has(i.parentItemId))
  const columns = top.filter((i) => i.kind === 'column').sort((a, b) => cmp(a.x, b.x) || cmp(a.y, b.y))
  const free = top.filter((i) => i.kind !== 'column').sort((a, b) => cmp(a.y, b.y) || cmp(a.x, b.x))
  const sub = '#'.repeat(Math.min(level + 1, 6))
  for (const col of columns) {
    let head = `${sub} Column: ${titles.get(col.id) ?? ''} \`${col.id}\``
    if (col.color != null) head += ` (${col.color})`
    out.push(head, '\n\n')
    const kids = snap.items.filter((i) => i.parentItemId === col.id).sort((a, b) => cmp(a.sortIndex, b.sortIndex))
    if (kids.length === 0) out.push('_(empty)_\n')
    for (const k of kids) out.push(cardLine(store, k, snap.connections, titles, wikiIssues).join('\n'), '\n')
    out.push('\n')
  }
  if (free.length > 0) {
    if (columns.length > 0) out.push(`${sub} Cards\n\n`)
    for (const i of free) out.push(cardLine(store, i, snap.connections, titles, wikiIssues).join('\n'), '\n')
    out.push('\n')
  }
  if (snap.items.length === 0) out.push('_(empty board)_\n\n')
  if (snap.connections.length > 0) {
    out.push(`${sub} Connections\n\n`)
    for (const c of snap.connections) {
      const label = c.label != null ? ` — "${c.label}"` : ''
      out.push(`- ${titles.get(c.fromId) ?? c.fromId} \`${c.fromId}\` → ${titles.get(c.toId) ?? c.toId} \`${c.toId}\`${label} \`${c.id}\`\n`)
    }
    out.push('\n')
  }
  if (depth <= 0) return
  const linked: string[] = []
  for (const i of [...free, ...columns]) {
    if (i.kind !== 'board' && i.kind !== 'ref') continue
    const t = i.content.linkedBoardId
    if (t == null) continue
    if (!linked.includes(t) && !visited.has(t) && store.board(t)) linked.push(t)
  }
  for (const t of linked) renderBoard(store, t, depth === INT_MAX ? depth : depth - 1, level + 1, wikiIssues, out, visited)
}

// MARK: - Import

export function clampCoordinate(v: number): number {
  return Number.isFinite(v) ? Math.min(Math.max(v, -Geometry.MAX_COORDINATE), Geometry.MAX_COORDINATE) : 0.0
}

const DEEP_LINK_PREFIX = 'lienzo://b/'

function idRun(s: string, from: number): string {
  let end = from
  while (end < s.length && IdGenerator.ALPHABET.includes(s[end])) end++
  return s.substring(from, end)
}

/** Rewrites `lienzo://b/<board>[#<item>]` ids found in `map` (ids not in the map stay). */
export function remapDeepLinks(text: string, map: ReadonlyMap<string, string>): string {
  if (!text.includes(DEEP_LINK_PREFIX)) return text
  let out = ''
  let rest = text
  for (;;) {
    const r = rest.indexOf(DEEP_LINK_PREFIX)
    if (r < 0) break
    out += rest.substring(0, r + DEEP_LINK_PREFIX.length)
    rest = rest.substring(r + DEEP_LINK_PREFIX.length)
    const board = idRun(rest, 0)
    out += map.get(board) ?? board
    rest = rest.substring(board.length)
    if (rest.startsWith('#')) {
      const item = idRun(rest, 1)
      if (item.length > 0) {
        out += '#' + (map.get(item) ?? item)
        rest = rest.substring(1 + item.length)
      }
    }
  }
  return out + rest
}

/** Spacing of the creation times of imported entities, in archive order (10 µs; 100 000 entities span 1 s). */
export const IMPORT_TIME_STEP = 1e-5
/** Space left between what a board holds and the cards inserted below it (`importArchive` with `into`). */
export const INSERT_GAP = 80

/**
 * Imports an archive with fresh ids under `parentId` (null = root board), optionally adding a ref card on
 * `linkFrom`. Crafted files are tolerated: parent cycles are detached under the root, coordinates clamped,
 * cards pointing outside the archive become refs/notes, missing images become notes.
 */
export function importArchive(
  w: Writer, archive: LienzoArchive, parentId: string | null, linkFrom: string | null = null, placement: Placement = { type: 'auto' },
  into: string | null = null,
): ArchiveImportResult {
  const store = w.store
  if (parentId != null) {
    store.requireBoard(parentId)
    w.checkWritable(parentId)
  }
  if (linkFrom != null) store.requireBoard(linkFrom)
  // `into`: the cards of the archive's root land on that board, below what it holds, instead of on a new board
  // (templates); the archive's other boards become its sub-boards.
  let shiftX = 0
  let shiftY = 0
  if (into != null) {
    if (parentId != null || linkFrom != null) throw LienzoError.invalid('`into` cannot be combined with a parent or a link')
    store.requireBoard(into)
    w.checkWritable(into)
    const incoming = Rect.boundingBox([...Geometry.frames(archive.items.filter((i) => i.boardId === archive.root)).values()])
    const existing = Rect.boundingBox([...Geometry.frames(store.items(into)).values()])
    if (incoming != null) {
      shiftX = (existing ? existing.x : 0) - incoming.x
      shiftY = (existing ? Rect.maxY(existing) + INSERT_GAP : 0) - incoming.y
    }
  }
  let assetCount = 0
  for (const a of archive.assets) {
    const b64 = a.data
    if (b64 == null) continue
    const data = Base64Text.decode(b64)
    if (!data) throw LienzoError.invalid(`asset ${a.id} has invalid base64 data`)
    store.importAsset(data, a.originalName, a.mime)
    assetCount++
  }
  const map = new Map<string, string>()
  for (const b of archive.boards) map.set(b.id, into != null && b.id === archive.root ? into : IdGenerator.make())
  for (const i of archive.items) map.set(i.id, IdGenerator.make())
  for (const c of archive.connections) map.set(c.id, IdGenerator.make())
  const newId = (id: string): string => map.get(id)!
  const boardIds = new Set(archive.boards.map((b) => b.id))
  // Boards: parents before children.
  const ordered: Board[] = []
  const placed = new Set<string>()
  let remaining = [...archive.boards]
  while (remaining.length > 0) {
    const before = remaining.length
    const next: Board[] = []
    for (const b of remaining) {
      const p = b.parentId
      const ready = b.id === archive.root || p == null || !boardIds.has(p) || placed.has(p)
      if (ready) {
        ordered.push(b)
        placed.add(b.id)
      } else next.push(b)
    }
    remaining = next
    if (remaining.length === before) {
      // Parent cycle among non-root boards (crafted file): hang them under the imported root.
      for (const b of remaining) ordered.push({ ...b, parentId: archive.root })
      break
    }
  }
  // Creation times follow the archive order (the exporter lists boards, items and connections in creation
  // order), so lists ordered by creation read like the original instead of following the random new ids.
  // Parent of every imported board, in archive ids (the root's parent is outside the archive). A parent that
  // is not a board of the archive (missing, a card id, the board itself) becomes the imported root.
  const archiveParent = new Map<string, string>()
  for (const b of ordered) {
    if (b.id === archive.root) continue
    const p = b.parentId
    archiveParent.set(b.id, p != null && p !== b.id && boardIds.has(p) ? p : archive.root)
  }
  const now = LienzoClock.now()
  const createdAt = (index: number | undefined): number => now + (index ?? 0) * IMPORT_TIME_STEP
  const boardIndex = new Map<string, number>()
  const itemIndex = new Map<string, number>()
  archive.boards.forEach((b, k) => {
    if (!boardIndex.has(b.id)) boardIndex.set(b.id, k)
  })
  archive.items.forEach((i, k) => {
    if (!itemIndex.has(i.id)) itemIndex.set(i.id, k)
  })
  for (const b of ordered) {
    if (into != null && b.id === archive.root) continue
    const n: Board = {
      ...b, id: newId(b.id), title: sanitizeBoardTitle(b.title),
      parentId: b.id === archive.root ? parentId : map.get(archiveParent.get(b.id) ?? archive.root) ?? null,
      // A folder named by a crafted archive means nothing here (folders are local).
      folderId: null,
      deleted: false, createdAt: createdAt(boardIndex.get(b.id)), version: 0,
    }
    w.commitBoard(n, null)
  }
  let itemCount = 0
  // First occurrence of every archive card id (structure checks below look cards up by their old id).
  const archiveItems = new Map<string, Item>()
  for (const i of archive.items) if (!archiveItems.has(i.id)) archiveItems.set(i.id, i)
  // Child boards that already got their `board` card (a board has one parent and one card in it).
  const boardsWithCard = new Set<string>()
  // Columns first so membership targets exist.
  const sorted = [...archive.items].sort((a, b) => (a.kind === 'column' ? 0 : 1) - (b.kind === 'column' ? 0 : 1))
  const maxInt = Geometry.MAX_INTEGER_FIELD
  const onRoot = (i: Item): boolean => into != null && i.boardId === archive.root
  // Inserted cards stack above the cards the board already has.
  const baseZ = into != null ? store.items(into).reduce((top, i) => Math.max(top, i.z), 0) : 0
  for (const i of sorted) {
    const newBoard = map.get(i.boardId)
    if (newBoard == null || !boardIds.has(i.boardId)) continue
    // Column membership only into a column of the same board; columns are never nested and a card is never
    // its own column (crafted files would otherwise hide cards that are drawn nowhere).
    const column = i.parentItemId != null && i.parentItemId !== i.id ? archiveItems.get(i.parentItemId) ?? null : null
    const member = i.kind !== 'column' && column != null && column.kind === 'column' && column.boardId === i.boardId
    const n = copyItem(i, {
      id: newId(i.id), boardId: newBoard, parentItemId: member ? map.get(column!.id) ?? null : null,
      x: clampCoordinate(onRoot(i) ? i.x + shiftX : i.x), y: clampCoordinate(onRoot(i) ? i.y + shiftY : i.y),
      // Stacking order within the integer range of every other entry point.
      z: Math.min(Math.max(onRoot(i) ? i.z + baseZ : i.z, -maxInt), maxInt),
      w: Number.isFinite(i.w) && i.w > 0 ? Math.min(i.w, Geometry.MAX_SIZE) : itemKindDefaultWidth[i.kind],
      deleted: false, createdAt: createdAt(itemIndex.get(i.id)), version: 0,
    })
    if (i.h != null) n.h = Number.isFinite(i.h) && i.h > 0 ? Math.min(i.h, Geometry.MAX_SIZE) : null
    const noteText = i.content.text
    if (i.kind === 'note' && noteText != null) n.content = contentWith(n.content, { text: remapDeepLinks(noteText, map) })
    // Only text elements have a size, kept within its range.
    n.content = contentWith(n.content, { fontSize: i.kind === 'note' ? TextScale.sanitized(i.content.fontSize, i.content.look) : null })
    const t = i.content.linkedBoardId
    if ((i.kind === 'board' || i.kind === 'ref') && t != null) {
      if (boardIds.has(t)) {
        let linkedItem: string | null = null
        if (i.kind === 'board') {
          // A `board` card must sit on its board's parent (one card per board); any other (a card on a
          // descendant pointing back up, a second card) is a reference instead, so `rm --with-board`
          // can never delete the board the card is on.
          if (t !== archive.root && archiveParent.get(t) === i.boardId && !boardsWithCard.has(t)) {
            boardsWithCard.add(t)
          } else {
            n.kind = 'ref'
          }
        } else {
          // A card target must be a card of the target board.
          const tid = i.content.linkedItemId
          if (tid != null && archiveItems.get(tid)?.boardId === t) linkedItem = map.get(tid) ?? null
        }
        n.content = contentWith(n.content, { linkedBoardId: map.get(t), linkedItemId: linkedItem, title: null })
      } else if (store.board(t)) {
        // A board has a single parent; point at it with a reference instead.
        if (i.kind === 'board') n.kind = 'ref'
        const tid = i.content.linkedItemId
        if (tid != null && !store.item(tid)) n.content = contentWith(n.content, { linkedItemId: null })
        n.content = contentWith(n.content, { title: null })
      } else if (i.kind === 'ref') {
        n.kind = 'note'
        n.content = { text: '↗ ' + (i.content.title ?? t) }
      } else {
        continue
      }
    }
    // Preview image / site icon the archive did not carry: the card keeps its URLs without them.
    if (i.kind === 'link' || i.kind === 'video') {
      if (n.content.imageAssetId != null && !store.asset(n.content.imageAssetId)) n.content = contentWith(n.content, { imageAssetId: null })
      if (n.content.iconAssetId != null && !store.asset(n.content.iconAssetId)) n.content = contentWith(n.content, { iconAssetId: null })
    }
    const a = i.content.assetId
    if (i.kind === 'image' && a != null && !store.asset(a)) {
      n.kind = 'note'
      n.content = { text: '🖼 ' + (i.content.title ?? `imagen no disponible (${a.substring(0, 8)})`) }
      n.h = null
    }
    w.commitItem(n, null)
    itemCount++
  }
  let connectionCount = 0
  archive.connections.forEach((c, index) => {
    // Both ends must be distinct cards imported on the connection's own board.
    if (!boardIds.has(c.boardId)) return
    const b = map.get(c.boardId)
    const f = map.get(c.fromId)
    const t = map.get(c.toId)
    if (b == null || f == null || t == null) return
    if (f === t) return
    if (store.item(f)?.boardId !== b || store.item(t)?.boardId !== b) return
    w.commitConnection({ ...c, id: newId(c.id), boardId: b, fromId: f, toId: t, deleted: false, createdAt: createdAt(index), version: 0 }, null)
    connectionCount++
  })
  const newRoot = newId(archive.root)
  const rootCard = parentId != null ? addBoardCard(w, newRoot, parentId, placement, null) : null
  if (into == null) w.reindexChildLink(newRoot)
  const refCard = linkFrom != null ? addRef(w, linkFrom, newRoot) : null
  return {
    rootBoardId: newRoot, idMap: map, boardCount: into != null ? ordered.length - 1 : ordered.length, itemCount, connectionCount, assetCount,
    rootCardId: rootCard?.id ?? null, refCardId: refCard?.id ?? null,
  }
}
