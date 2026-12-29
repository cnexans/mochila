// Paste, drop, file import and export (twin of AppModel+Insert.swift, AppModel+Exchange.swift,
// InsertPayload.swift and ImportProvenance.swift). Everything is local to the browser: files are read with the
// File API and exports are downloaded as files.
import * as core from '../core'
import type { ArchiveImportResult, ExportFormat, Item, ItemKind, LienzoArchive, Placement, Writer } from '../core'
import { LinkDisplay } from './canvas/cards'
import { appError, userMessage } from './errors'
import type { Point } from './geometry'
import { isModalOpen } from './keyboard'
import { VP } from './geometry'
import type { AppModel } from './model'
import type { InsertGesture } from './state'

export type InsertPayload =
  | { type: 'text'; text: string }
  | { type: 'url'; url: string }
  | { type: 'file'; file: File }
  | { type: 'imageData'; data: Uint8Array; name: string | null }
  | { type: 'ref'; boardId: string; itemId: string | null }

export type PreparedInsert =
  | { type: 'note'; text: string }
  | { type: 'link'; url: string }
  | { type: 'image'; asset: core.Asset }
  | { type: 'ref'; boardId: string; itemId: string | null }
  | { type: 'archive'; archive: LienzoArchive; fileName: string }

/** Cards per row when several cards are inserted at once. */
export const INSERT_ROW_LENGTH = 4
/** Largest image downloaded for a pasted image URL. */
const MAX_IMAGE_BYTES = 20 * 1024 * 1024
const IMAGE_FETCH_TIMEOUT_MS = 10_000
export const BOARD_DRAG_TYPE = 'application/x-lienzo-board'

const IMAGE_EXTENSIONS = ['png', 'jpg', 'jpeg', 'gif', 'webp', 'heic', 'avif', 'bmp', 'tif', 'tiff', 'svg']

// MARK: - Classification

function isLink(line: string): boolean {
  return core.DeepLink.parse(line) != null || core.URLTools.looksLikeURL(line)
}

/** Pasted or dropped text: lines that are all links become link payloads; anything else is one note. */
export function classifyText(raw: string): InsertPayload[] {
  const trimmed = raw.replace(/\r\n/g, '\n').trim()
  if (!trimmed) return []
  const lines = trimmed.split('\n').map((l) => l.replace(/^[ \t]+|[ \t]+$/g, '')).filter((l) => l.length > 0)
  if (lines.length > 0 && lines.every(isLink)) {
    return lines.map((line) => ({ type: 'url', url: core.DeepLink.parse(line) ? line : (core.URLTools.normalize(line) ?? line) }))
  }
  return [{ type: 'text', text: trimmed }]
}

export function looksLikeImageURL(url: string): boolean {
  try {
    const path = new URL(url).pathname.toLowerCase()
    return IMAGE_EXTENSIONS.some((ext) => path.endsWith(`.${ext}`))
  } catch {
    return false
  }
}

function extensionOf(name: string): string {
  const dot = name.lastIndexOf('.')
  return dot < 0 ? '' : name.slice(dot + 1).toLowerCase()
}

function isImageFile(file: File): boolean {
  return file.type.startsWith('image/') || IMAGE_EXTENSIONS.includes(extensionOf(file.name))
}

function isArchiveFile(file: File): boolean {
  const ext = extensionOf(file.name)
  return ext === 'lienzo' || (ext === 'json' && !file.type.startsWith('image/'))
}

function needsNetwork(p: InsertPayload): boolean {
  if (p.type !== 'url' || core.DeepLink.parse(p.url)) return false
  const url = core.URLTools.normalize(p.url)
  return url != null && core.YouTube.videoId(url) == null && looksLikeImageURL(url)
}

function pendingLabel(p: InsertPayload): string {
  switch (p.type) {
    case 'url': return LinkDisplay.domain(p.url) ?? p.url
    case 'file': return p.file.name
    case 'imageData': return p.name ?? 'Imagen'
    case 'text': return 'Nota'
    case 'ref': return 'Referencia'
  }
}

function estimatedKind(p: InsertPayload): ItemKind {
  switch (p.type) {
    case 'text': return 'note'
    case 'imageData': return 'image'
    case 'ref': return 'ref'
    case 'file': return extensionOf(p.file.name) === 'lienzo' ? 'ref' : isImageFile(p.file) ? 'image' : 'note'
    case 'url':
      if (core.DeepLink.parse(p.url)) return 'ref'
      return core.YouTube.videoId(p.url) != null ? 'video' : 'link'
  }
}

function preparedKind(p: PreparedInsert): string {
  switch (p.type) {
    case 'note': return 'note'
    case 'link': return core.YouTube.videoId(p.url) != null ? 'video' : 'link'
    case 'image': return 'image'
    case 'ref': return 'ref'
    case 'archive': return 'archive'
  }
}

/** Spanish intent of the batch ("Pegar enlace", "Soltar 5 imágenes", "Importar tablero"). */
export function insertTitle(prepared: PreparedInsert[], gesture: InsertGesture): string {
  const n = prepared.length
  const noun = (singular: string, plural: string) => (n === 1 ? singular : `${n} ${plural}`)
  const kinds = new Set(prepared.map(preparedKind))
  let object: string
  if (kinds.size === 1) {
    switch ([...kinds][0]) {
      case 'note': object = noun('nota', 'notas'); break
      case 'video': object = noun('video', 'videos'); break
      case 'link': object = noun('enlace', 'enlaces'); break
      case 'image': object = noun('imagen', 'imágenes'); break
      case 'ref': object = noun('referencia', 'referencias'); break
      default: object = noun('tablero', 'tableros')
    }
  } else object = `${n} tarjetas`
  const verb = gesture === 'paste' ? 'Pegar' : gesture === 'drop' ? 'Soltar' : 'Importar'
  return `${verb} ${object}`
}

// MARK: - Reading the clipboard and drops

/** Payloads of a paste or drop. Files win over URLs, URLs over text (as the native pasteboard reader). */
export function payloadsFromTransfer(data: DataTransfer): InsertPayload[] {
  const board = data.getData(BOARD_DRAG_TYPE)
  if (board) return [{ type: 'ref', boardId: board, itemId: null }]
  const files = [...data.files]
  if (files.length > 0) {
    // Content copied from a document or spreadsheet carries a picture of itself next to its text: the text wins,
    // unless it is just the address of the image (as the native pasteboard reader decides).
    const text = data.getData('text/plain').trim()
    const singleURL = text.length > 0 && !/\s/.test(text) && core.URLTools.looksLikeURL(text)
    if (text.length > 0 && !singleURL && files.every((f) => f.type.startsWith('image/'))) return classifyText(text)
    return files.map((file) => ({ type: 'file', file }))
  }
  const uriList = data.getData('text/uri-list')
  if (uriList) {
    const urls = uriList.split(/\r?\n/).map((l) => l.trim()).filter((l) => l && !l.startsWith('#'))
    const payloads = urls.flatMap((u) => classifyText(u))
    if (payloads.length > 0 && payloads.every((p) => p.type === 'url')) return payloads
  }
  return classifyText(data.getData('text/plain'))
}

async function payloadsFromClipboardApi(): Promise<InsertPayload[]> {
  const clipboard = navigator.clipboard
  if (!clipboard) throw appError('El navegador no permite leer el portapapeles: usa ⌘V / Ctrl+V')
  if (typeof clipboard.read === 'function') {
    try {
      const out: InsertPayload[] = []
      for (const entry of await clipboard.read()) {
        const image = entry.types.find((t) => t.startsWith('image/'))
        if (image) {
          const blob = await entry.getType(image)
          out.push({ type: 'imageData', data: new Uint8Array(await blob.arrayBuffer()), name: null })
        } else if (entry.types.includes('text/plain')) {
          out.push(...classifyText(await (await entry.getType('text/plain')).text()))
        }
      }
      if (out.length > 0) return out
    } catch {
      // Fall through to plain text (Firefox, or permission for rich content denied).
    }
  }
  return classifyText(await clipboard.readText())
}

// MARK: - Preparing

function decodeArchiveFile(bytes: Uint8Array, name: string): LienzoArchive {
  try {
    return core.decodeArchive(bytes)
  } catch (e) {
    throw appError(`No se pudo importar «${name}»: ${userMessage(e)}`)
  }
}

async function fileBytes(file: File): Promise<Uint8Array> {
  try {
    return new Uint8Array(await file.arrayBuffer())
  } catch {
    throw appError(`No se pudo leer «${file.name}»`)
  }
}

const baseName = (name: string) => (name.lastIndexOf('.') > 0 ? name.slice(0, name.lastIndexOf('.')) : name)

async function downloadImage(url: string): Promise<{ data: Uint8Array; name: string | null; mime: string | null } | null> {
  const controller = new AbortController()
  const timer = setTimeout(() => controller.abort(), IMAGE_FETCH_TIMEOUT_MS)
  try {
    const response = await fetch(url, { credentials: 'omit', referrerPolicy: 'no-referrer', signal: controller.signal })
    if (!response.ok) return null
    const length = Number(response.headers.get('content-length') ?? '0')
    if (length > MAX_IMAGE_BYTES) return null
    const data = new Uint8Array(await response.arrayBuffer())
    if (data.length === 0 || data.length > MAX_IMAGE_BYTES) return null
    const type = response.headers.get('content-type')?.split(';')[0].trim().toLowerCase() ?? null
    let name: string | null = null
    try {
      const final = new URL(response.url || url)
      name = decodeURIComponent(final.pathname.split('/').filter(Boolean).pop() ?? '') || final.hostname
    } catch { /* keep null */ }
    return { data, name, mime: type && type.startsWith('image/') ? type : null }
  } catch {
    // Blocked by CORS, offline or too slow: the URL becomes a link card.
    return null
  } finally {
    clearTimeout(timer)
  }
}

async function prepare(app: AppModel, payload: InsertPayload, splitLines: boolean): Promise<PreparedInsert[]> {
  try {
    switch (payload.type) {
      case 'text':
        if (!splitLines) return [{ type: 'note', text: payload.text }]
        return payload.text.replace(/\r\n/g, '\n').split('\n').map((l) => l.replace(/^[ \t]+|[ \t]+$/g, ''))
          .filter((l) => l.length > 0).map((text) => ({ type: 'note', text }))
      case 'ref':
        return [{ type: 'ref', boardId: payload.boardId, itemId: payload.itemId }]
      case 'imageData':
        try {
          return [{ type: 'image', asset: app.store.importAsset(payload.data, payload.name, null, true) }]
        } catch (e) {
          if (e instanceof core.LienzoError && e.code === 'invalid') throw appError('El contenido pegado no es una imagen')
          throw e
        }
      case 'file': {
        const file = payload.file
        if (extensionOf(file.name) === 'lienzo') {
          return [{ type: 'archive', archive: decodeArchiveFile(await fileBytes(file), file.name), fileName: baseName(file.name) }]
        }
        if (isImageFile(file)) {
          try {
            return [{ type: 'image', asset: app.store.importAsset(await fileBytes(file), file.name, null, true) }]
          } catch (e) {
            if (!(e instanceof core.LienzoError && e.code === 'invalid')) throw e
          }
        }
        if (extensionOf(file.name) === 'json') {
          return [{ type: 'archive', archive: decodeArchiveFile(await fileBytes(file), file.name), fileName: baseName(file.name) }]
        }
        if (/^text\/(plain|markdown)/.test(file.type) || ['md', 'markdown', 'txt'].includes(extensionOf(file.name))) {
          const text = new TextDecoder().decode(await fileBytes(file)).trim()
          if (text) return [{ type: 'note', text }]
        }
        // A browser cannot link to a local file: other files become a note naming them.
        return [{ type: 'note', text: file.name }]
      }
      case 'url': {
        const link = core.DeepLink.parse(payload.url)
        if (link) return [{ type: 'ref', boardId: link.boardId, itemId: link.itemId }]
        const url = core.URLTools.normalize(payload.url)
        if (!url) return [{ type: 'note', text: payload.url }]
        if (core.YouTube.videoId(url) == null && looksLikeImageURL(url)) {
          const image = await downloadImage(url)
          if (image) {
            try {
              return [{ type: 'image', asset: app.store.importAsset(image.data, image.name, image.mime, true) }]
            } catch { /* not an image after all: a link card */ }
          }
        }
        return [{ type: 'link', url }]
      }
    }
  } catch (e) {
    app.report(e)
    return []
  }
}

function create(w: Writer, entry: PreparedInsert, boardId: string, placement: Placement, imports: ImportedArchive[]): Item {
  switch (entry.type) {
    case 'note': return core.addNote(w, boardId, entry.text, null, null, placement)
    case 'link': return core.addLink(w, boardId, entry.url, null, null, null, placement)
    case 'image': return core.addImage(w, boardId, entry.asset.id, null, null, placement)
    case 'ref': return core.addRef(w, boardId, entry.boardId, entry.itemId, null, placement)
    case 'archive': {
      const result = core.importArchive(w, entry.archive, null, boardId)
      imports.push({ archive: entry.archive, result })
      if (!result.refCardId) throw appError('No se pudo crear la referencia al tablero importado')
      if (placement.type === 'at') return core.moveItems(w, [result.refCardId], core.MoveTarget.to(placement.x, placement.y))[0]
      if (placement.type === 'near') return core.moveItems(w, [result.refCardId], core.MoveTarget.near(placement.itemId, placement.direction))[0]
      return w.store.requireItem(result.refCardId)
    }
  }
}

function creationSize(app: AppModel, entry: PreparedInsert): { width: number; height: number } {
  switch (entry.type) {
    case 'note': return { width: core.itemKindDefaultWidth.note, height: 120 }
    case 'link': {
      const video = core.YouTube.videoId(entry.url) != null
      const width = video ? core.itemKindDefaultWidth.video : core.itemKindDefaultWidth.link
      return { width, height: app.linkCreationHeight(entry.url) }
    }
    case 'image': {
      const width = core.itemKindDefaultWidth.image
      const a = entry.asset
      return { width, height: a.width && a.height ? Math.round((width * a.height) / a.width) : width * 0.75 }
    }
    default: return { width: core.itemKindDefaultWidth.ref, height: 90 }
  }
}

/**
 * Turns payloads into cards in ONE batch: the first at `worldPoint` (or free space near the center), the others in
 * rows of `INSERT_ROW_LENGTH` (stacked with `splitLines`). Returns the created cards.
 */
export async function insert(app: AppModel, payloads: InsertPayload[], worldPoint: Point | null, splitLines: boolean, gesture: InsertGesture): Promise<Item[]> {
  const boardId = app.currentBoardId.value
  if (!boardId || payloads.length === 0) return []
  const firstWidth = core.itemKindDefaultWidth[estimatedKind(payloads[0])]
  let origin = worldPoint
    ? { x: Math.round(worldPoint.x - firstWidth / 2), y: Math.round(worldPoint.y - 20) }
    : app.creationOrigin({ width: firstWidth, height: 120 })

  let pendingId: string | null = null
  const slow = payloads.find(needsNetwork) ?? payloads.find((p) => p.type === 'file' && p.file.size > 4 * 1024 * 1024)
  if (slow) {
    pendingId = `pending-${Date.now()}-${Math.random().toString(36).slice(2)}`
    app.pendingCards.value = [...app.pendingCards.value, {
      id: pendingId, boardId, frame: { x: origin.x, y: origin.y, width: Math.max(firstWidth, 240), height: 96 }, label: pendingLabel(slow),
    }]
  }
  let prepared: PreparedInsert[]
  try {
    prepared = (await Promise.all(payloads.map((p) => prepare(app, p, splitLines)))).flat()
  } finally {
    if (pendingId) app.pendingCards.value = app.pendingCards.value.filter((p) => p.id !== pendingId)
  }
  if (prepared.length === 0) return []
  if (!worldPoint && app.currentBoardId.value === boardId) origin = app.creationOrigin(creationSize(app, prepared[0]))
  if (!app.store.board(boardId)) {
    app.show('El tablero ya no existe', 'error')
    return []
  }

  const rowLength = splitLines ? 1 : INSERT_ROW_LENGTH
  let imports: ImportedArchive[] = []
  const result = app.perform(insertTitle(prepared, gesture), (w) => {
    imports = []
    const created: Item[] = []
    let rowStart: Item | null = null
    prepared.forEach((entry, index) => {
      let placement: Placement
      if (index === 0) placement = { type: 'at', x: origin.x, y: origin.y }
      else if (index % rowLength === 0 && rowStart) placement = { type: 'near', itemId: rowStart.id, direction: 'below' }
      else placement = { type: 'near', itemId: created[created.length - 1].id, direction: 'right' }
      const item = create(w, entry, boardId, placement, imports)
      if (index % rowLength === 0) rowStart = item
      created.push(item)
    })
    return created
  })
  if (!result) return []
  const created = result.value
  if (app.currentBoardId.value === boardId) app.setSelection(created.map((i) => i.id))
  app.onLinksCreated?.(created.filter((i) => i.kind === 'link' || i.kind === 'video'), result.batch?.id ?? null)
  if (imports.length > 0) noteImportedArchives(app, imports, result.batch?.id ?? null)
  const archives = prepared.flatMap((entry) =>
    entry.type === 'archive' ? [entry.archive.boards.find((b) => b.id === entry.archive.root)?.title ?? entry.fileName] : [])
  if (archives.length > 0) app.show(archives.length === 1 ? `Se importó «${archives[0]}»` : `Se importaron ${archives.length} tableros`)
  return created
}

/**
 * Imports `.lienzo` files (and `.json` exports). With a board open, a reference card per archive goes near the
 * center of the canvas; otherwise the first imported board is opened.
 */
export async function importArchives(app: AppModel, files: File[]): Promise<void> {
  if (files.length === 0) return
  if (app.hasBoard) {
    const payloads: InsertPayload[] = files.map((file) => ({ type: 'file', file: isArchiveFile(file) ? file : renamedAsArchive(file) }))
    await insert(app, payloads, null, false, 'importFile')
    return
  }
  let firstRoot: string | null = null
  for (const file of files) {
    try {
      const archive = decodeArchiveFile(await fileBytes(file), file.name)
      const result = app.perform(`Importar ${file.name}`, (w) => core.importArchive(w, archive, null))
      if (!result) continue
      firstRoot = firstRoot ?? result.value.rootBoardId
      noteImportedArchives(app, [{ archive, result: result.value }], result.batch?.id ?? null)
    } catch (e) {
      app.report(e)
    }
  }
  if (firstRoot) app.navigate(firstRoot)
}

/** Every file chosen in "Importar…" is decoded as an archive, whatever its extension. */
function renamedAsArchive(file: File): File {
  return new File([file], `${file.name}.lienzo`, { type: 'application/octet-stream' })
}

// MARK: - Import provenance (agent authorship survives import → export)

interface ImportedArchive { archive: LienzoArchive; result: ArchiveImportResult }
interface Mark { actor: string; version: number; batchId: string }
export interface ProvenanceLedger { boards: Record<string, Mark>; items: Record<string, Mark>; connections: Record<string, Mark> }

const LEDGER_KEY = 'provenance'
let ledger: ProvenanceLedger = { boards: {}, items: {}, connections: {} }

export async function loadProvenance(app: AppModel): Promise<void> {
  const stored = (await app.storage?.getSetting(LEDGER_KEY).catch(() => null)) as ProvenanceLedger | null | undefined
  if (stored && typeof stored === 'object' && stored.items && stored.boards && stored.connections) ledger = stored
}

function pruneLedger(app: AppModel): void {
  const keep = <T extends { version: number }>(marks: Record<string, Mark>, find: (id: string) => T | null) => {
    for (const [id, mark] of Object.entries(marks)) if (find(id)?.version !== mark.version) delete marks[id]
  }
  keep(ledger.boards, (id) => app.store.board(id))
  keep(ledger.items, (id) => app.store.item(id))
  keep(ledger.connections, (id) => app.store.connection(id))
}

function recordAuthorship(app: AppModel, imports: ImportedArchive[], batchId: string): void {
  for (const { archive, result } of imports) {
    for (const board of archive.boards) {
      if (board.deleted || !core.Actor.isAgent(board.updatedBy)) continue
      const id = result.idMap.get(board.id)
      const current = id ? app.store.board(id) : null
      if (id && current) ledger.boards[id] = { actor: board.updatedBy, version: current.version, batchId }
    }
    for (const item of archive.items) {
      if (item.deleted || !core.Actor.isAgent(item.updatedBy)) continue
      const id = result.idMap.get(item.id)
      const current = id ? app.store.item(id) : null
      if (id && current) ledger.items[id] = { actor: item.updatedBy, version: current.version, batchId }
    }
    for (const connection of archive.connections) {
      if (connection.deleted || !core.Actor.isAgent(connection.updatedBy)) continue
      const id = result.idMap.get(connection.id)
      const current = id ? app.store.connection(id) : null
      if (id && current) ledger.connections[id] = { actor: connection.updatedBy, version: current.version, batchId }
    }
  }
  pruneLedger(app)
  void app.storage?.setSetting(LEDGER_KEY, ledger).catch(() => {
    app.show('No se pudo guardar la autoría de las tarjetas importadas', 'error')
  })
}

/** `archive` with `updatedBy` of untouched imported agent cards restored to the agent. */
export function restoringAuthorship(archive: LienzoArchive, marks: ProvenanceLedger = ledger): LienzoArchive {
  const restore = <T extends { id: string; version: number; updatedBy: string }>(entities: T[], of: Record<string, Mark>): T[] =>
    entities.map((e) => {
      const mark = of[e.id]
      return mark && mark.version === e.version ? { ...e, updatedBy: mark.actor } : e
    })
  return {
    ...archive,
    boards: restore(archive.boards, marks.boards),
    items: restore(archive.items, marks.items),
    connections: restore(archive.connections, marks.connections),
  }
}

/** Agent that wrote most of an archive's live content, with the archive ids of its cards. */
export function scanProvenance(archive: LienzoArchive): { actor: string; itemIds: string[] } | null {
  const agent = <T extends { deleted: boolean; updatedBy: string }>(list: T[]) => list.filter((e) => !e.deleted && core.Actor.isAgent(e.updatedBy))
  const items = agent(archive.items)
  const actors = [...items, ...agent(archive.connections), ...agent(archive.boards)].map((e) => e.updatedBy)
  if (actors.length === 0) return null
  const counts = new Map<string, number>()
  for (const a of actors) counts.set(a, (counts.get(a) ?? 0) + 1)
  const actor = [...counts.entries()].sort((a, b) => (b[1] - a[1]) || (a[0] < b[0] ? -1 : 1))[0][0]
  return { actor, itemIds: items.map((i) => i.id) }
}

function noteImportedArchives(app: AppModel, imports: ImportedArchive[], batchId: string | null): void {
  if (!batchId) return
  try {
    recordAuthorship(app, imports, batchId)
  } catch {
    app.show('No se pudo guardar la autoría de las tarjetas importadas', 'error')
  }
  for (const { archive, result } of imports) {
    const provenance = scanProvenance(archive)
    if (!provenance) continue
    const ids = provenance.itemIds.map((id) => result.idMap.get(id)).filter((id): id is string => id != null)
    app.markAgentEdits(ids, provenance.actor, true)
  }
}

// MARK: - Export

export function exportFormatTitle(format: ExportFormat): string {
  return format === 'md' ? 'Markdown' : format === 'json' ? 'JSON' : 'Archivo Lienzo'
}

const EXPORT_BASE_NAME_MAX_BYTES = 200
const utf8Size = (s: string) => Math.max(new TextEncoder().encode(s).length, new TextEncoder().encode(s.normalize('NFD')).length)

/** `name` cut to `maxBytes` UTF-8 bytes on a grapheme boundary, with "…". */
export function truncatedFileBaseName(name: string, maxBytes: number): string {
  if (utf8Size(name) <= maxBytes) return name
  const budget = maxBytes - 3
  const graphemes = typeof Intl !== 'undefined' && 'Segmenter' in Intl
    ? [...new Intl.Segmenter(undefined, { granularity: 'grapheme' }).segment(name)].map((s) => s.segment)
    : [...name]
  let prefix = ''
  let used = 0
  for (const g of graphemes) {
    const size = utf8Size(g)
    if (used + size > budget) break
    prefix += g
    used += size
  }
  return `${prefix.replace(/^ +| +$/g, '')}…`
}

/** File name for an export: the board title without characters invalid in file names, plus the extension. */
export function exportFileName(title: string, format: ExportFormat): string {
  // eslint-disable-next-line no-control-regex
  const cleaned = title.split(/[/:\\?%*|"<>\n\r\u2028\u2029\u0000-\u001f\u007f-\u009f]/u).join('-').replace(/^ +| +$/g, '')
  const base = cleaned.length === 0 ? 'Tablero' : truncatedFileBaseName(cleaned, EXPORT_BASE_NAME_MAX_BYTES)
  return `${base}.${format}`
}

/** Exported bytes of a board. `.lienzo` embeds the assets; JSON omits their bytes; Markdown is text. */
export async function exportData(app: AppModel, boardId: string, format: ExportFormat, withChildren: boolean): Promise<Uint8Array> {
  if (format === 'md') return core.exportBoard(app.store, boardId, 'md', withChildren)
  const includeAssetData = format === 'lienzo'
  let release = () => {}
  if (includeAssetData) {
    const outline = core.exportArchive(app.store, boardId, withChildren, false)
    release = await app.assets.pin(outline.assets.map((a) => a.id))
  }
  try {
    const archive = restoringAuthorship(core.exportArchive(app.store, boardId, withChildren, includeAssetData))
    // An image that is in the library but could not be read must not be dropped from the file silently.
    const missing = includeAssetData ? archive.assets.filter((a) => a.data == null && app.assets.has(a.id)) : []
    if (missing.length > 0) throw appError('No se pudieron leer las imágenes del tablero: vuelve a intentarlo')
    return core.encodeArchiveBytes(archive, format === 'json')
  } finally {
    release()
  }
}

export function downloadBytes(bytes: Uint8Array, fileName: string, mime: string): void {
  const url = URL.createObjectURL(new Blob([bytes as BlobPart], { type: mime }))
  const a = document.createElement('a')
  a.href = url
  a.download = fileName
  a.rel = 'noopener'
  a.style.display = 'none'
  document.body.appendChild(a)
  a.click()
  a.remove()
  setTimeout(() => URL.revokeObjectURL(url), 30_000)
}

const EXPORT_MIME: Record<ExportFormat, string> = { md: 'text/markdown;charset=utf-8', json: 'application/json', lienzo: 'application/octet-stream' }

export async function exportBoard(app: AppModel, boardId: string, format: ExportFormat, withChildren: boolean): Promise<void> {
  app.commitEditing()
  const board = app.store.board(boardId)
  if (!board) return app.show('El tablero ya no existe', 'error')
  try {
    const bytes = await exportData(app, boardId, format, withChildren)
    const name = exportFileName(board.title, format)
    downloadBytes(bytes, name, EXPORT_MIME[format])
    app.show(`Exportado a ${name}`)
  } catch (e) {
    app.report(e)
  }
}

// MARK: - File pickers and downloads

function pickFiles(accept: string, multiple: boolean): Promise<File[]> {
  return new Promise((resolve) => {
    const input = document.createElement('input')
    input.type = 'file'
    input.accept = accept
    input.multiple = multiple
    input.style.display = 'none'
    input.setAttribute('data-testid', 'file.input')
    let settled = false
    const finish = (files: File[]) => {
      if (settled) return
      settled = true
      input.remove()
      resolve(files)
    }
    input.addEventListener('change', () => finish([...(input.files ?? [])]))
    input.addEventListener('cancel', () => finish([]))
    document.body.appendChild(input)
    input.click()
  })
}

const MIME_EXTENSION: Record<string, string> = {
  'image/png': 'png', 'image/jpeg': 'jpg', 'image/gif': 'gif', 'image/webp': 'webp', 'image/bmp': 'bmp', 'image/tiff': 'tiff',
  'image/heic': 'heic', 'image/avif': 'avif', 'image/svg+xml': 'svg',
}

async function downloadAsset(app: AppModel, assetId: string): Promise<void> {
  const asset = app.store.asset(assetId)
  if (!asset) return app.show('No se encuentra el archivo', 'error')
  const release = await app.assets.pin([assetId])
  const bytes = app.assets.read(assetId)?.slice() ?? null
  release()
  if (!bytes) return app.show('No se encuentra el archivo', 'error')
  const ext = MIME_EXTENSION[asset.mime] ?? 'bin'
  const name = asset.originalName && asset.originalName.includes('.') ? asset.originalName : `${asset.originalName ?? 'imagen'}.${ext}`
  // Downloaded as an attachment, never opened as a document.
  downloadBytes(bytes, name.replace(/[/\\]/g, '-'), 'application/octet-stream')
}

/** Wires paste, drop, import and export into the model. Returns a disposer. */
export function installInsert(app: AppModel): () => void {
  const typing = (t: EventTarget | null) =>
    t instanceof HTMLElement && (t.tagName === 'INPUT' || t.tagName === 'TEXTAREA' || t.tagName === 'SELECT' || t.isContentEditable)

  const pasteAt = (): Point | null => (app.pointer ? VP.toWorld(app.viewport.value, app.pointer) : null)

  const onPaste = (e: ClipboardEvent) => {
    if (typing(e.target) || isModalOpen(app) || !e.clipboardData || !app.hasBoard) return
    const payloads = payloadsFromTransfer(e.clipboardData)
    if (payloads.length === 0) return
    e.preventDefault()
    app.commitEditing()
    app.commitLabelEditing()
    void insert(app, payloads, pasteAt(), false, 'paste')
  }

  const onCopy = (e: ClipboardEvent) => {
    if (typing(e.target) || isModalOpen(app) || !e.clipboardData) return
    if ((window.getSelection()?.toString() ?? '').length > 0) return
    const ids = app.selection.value
    if (ids.length === 0) return
    const text = ids.map((id) => {
      const item = app.item(id)
      if (!item) return null
      if (item.kind === 'note') return item.content.text ?? ''
      if (item.kind === 'link' || item.kind === 'video') return item.content.url ?? ''
      return `lienzo://b/${item.boardId}#${item.id}`
    }).filter((t): t is string => t != null).join('\n\n')
    e.clipboardData.setData('text/plain', text)
    e.preventDefault()
    if (e.type === 'cut') app.deleteSelection()
  }

  app.pasteFromClipboard = (splitLines) => {
    if (!app.hasBoard) return
    app.commitEditing()
    void payloadsFromClipboardApi().then(
      (payloads) => {
        if (payloads.length === 0) app.show('El portapapeles está vacío')
        else void insert(app, payloads, pasteAt(), splitLines, 'paste')
      },
      (e) => app.report(e instanceof core.LienzoError ? e : appError('No se pudo leer el portapapeles: usa ⌘V / Ctrl+V')),
    )
  }
  app.dropOnCanvas = (data, canvasPoint) => {
    if (!app.hasBoard) return
    app.commitEditing()
    app.commitLabelEditing()
    const payloads = payloadsFromTransfer(data)
    if (payloads.length === 0) return app.show('No se pudo usar lo que soltaste en el tablero', 'error')
    void insert(app, payloads, VP.toWorld(app.viewport.value, canvasPoint), false, 'drop')
  }
  app.chooseImages = () => {
    if (!app.hasBoard) return
    void pickFiles('image/*', true).then((files) => insert(app, files.map((file) => ({ type: 'file', file })), null, false, 'importFile'))
  }
  app.chooseArchive = () => {
    void pickFiles('.lienzo,.json,application/json', true).then((files) => importArchives(app, files))
  }
  app.exportBoard = (boardId, format, withChildren) => { void exportBoard(app, boardId, format, withChildren) }
  app.downloadAsset = (assetId) => { void downloadAsset(app, assetId) }
  app.downloadImage = (itemId) => {
    const assetId = app.doc.value?.images.get(itemId)?.assetId
    if (assetId) void downloadAsset(app, assetId)
    else app.show('No se encuentra el archivo', 'error')
  }

  document.addEventListener('paste', onPaste)
  document.addEventListener('copy', onCopy)
  document.addEventListener('cut', onCopy)
  return () => {
    document.removeEventListener('paste', onPaste)
    document.removeEventListener('copy', onCopy)
    document.removeEventListener('cut', onCopy)
  }
}
