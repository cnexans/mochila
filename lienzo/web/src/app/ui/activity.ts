// Activity panel data: batches described in Spanish (twin of App/Shared/Model/ActivityDescriber.swift and the
// labels of AppModel+Agents.swift / ActivityToolbarLabel.swift). Pure: reads the store, never writes.
import {
  Actor, MarkdownText, activity, batchActivity, batches, boardPermissionFrom, encodeJson, graphemeCount, graphemePrefix,
  intrinsicTitle, itemKindFrom, jsonGet, objectValue, stringValue,
} from '../../core'
import type {
  Batch, BatchActivity, BoardPermission, Change, ExportFormat, ItemKind, JsonValue, LienzoStore,
} from '../../core'

export type ActivityIcon = ItemKind | 'connection' | 'folder' | 'more'

/** One readable line of a batch in the activity panel ("Añadió nota «Idea»"). */
export interface ActivityLine {
  id: number
  icon: ActivityIcon
  text: string
  /** Card to focus when the line is clicked (live cards only). */
  itemId: string | null
  boardId: string | null
}

/** A batch prepared for the activity panel. */
export interface ActivityEntry {
  id: string
  batch: Batch
  lines: ActivityLine[]
  /** "+3 tarjetas · 2 conexiones · 1 tarjeta editada". */
  summary: string
  boardIds: string[]
  /** Agent that authored the content of an imported archive, when known. */
  importedFrom: string | null
  isAgent: boolean
  /** "Claude", "cli", "Otro dispositivo" for a synced change, or "Tú" for the user. */
  actorName: string
}

/** Lines shown per batch before "y N cambios más". */
export const MAX_LINES = 40
/** Most pending batches the activity panel pins (a library never has that many waiting for confirmation). */
export const MAX_PINNED_PENDING = 500
/** Batches listed by the panel besides the pending ones. */
export const ACTIVITY_LIMIT = 50

/** "Claude" for `agent:claude-code`, the actor name otherwise. */
export function agentDisplayName(actor: string): string {
  const name = Actor.displayName(actor)
  return name.toLowerCase().startsWith('claude') ? 'Claude' : name
}

export function actorName(actor: string): string {
  if (Actor.isSync(actor)) return 'Otro dispositivo'
  return Actor.isAgent(actor) ? agentDisplayName(actor) : 'Tú'
}

export function permissionTitle(permission: BoardPermission): string {
  switch (permission) {
    case 'free': return 'Editar libremente'
    case 'confirm': return 'Pedir confirmación por lote'
    case 'readonly': return 'Sólo lectura'
  }
}

export function exportFormatTitle(format: ExportFormat): string {
  switch (format) {
    case 'md': return 'Markdown'
    case 'json': return 'JSON'
    case 'lienzo': return 'Archivo Lienzo'
  }
}

export function cardCountText(count: number): string {
  return count === 1 ? '1 tarjeta' : `${count} tarjetas`
}

// MARK: - Toolbar label of the "Actividad" button

export function activityToolbarTitle(pending: number): string {
  return pending > 0 ? `Actividad (${pending})` : 'Actividad'
}

export function activityToolbarHelp(pending: number): string {
  if (pending === 0) return 'Actividad: cambios de agentes y tuyos'
  if (pending === 1) return 'Actividad: 1 lote de un agente espera tu confirmación'
  return `Actividad: ${pending} lotes de agentes esperan tu confirmación`
}

export function pendingHeaderText(pending: number): string {
  return pending === 1 ? '1 lote espera tu confirmación' : `${pending} lotes esperan tu confirmación`
}

// MARK: - Panel data

/**
 * Batches of the activity panel: every `pending` batch of the library first (newest first), then the latest
 * `limit` other batches of the scope (`boardId`, or the whole library when null). Pending batches wait for
 * Aceptar / Descartar and the panel is the only place that lists them, so they stay reachable however many batches
 * come after them and whatever board is open.
 */
export function panelActivities(store: LienzoStore, boardId: string | null, limit: number = ACTIVITY_LIMIT): BatchActivity[] {
  const pending = batches(store, 'pending', null, null, MAX_PINNED_PENDING).map((b) => batchActivity(store, b.id))
  const pinned = new Set(pending.map((a) => a.batch.id))
  const recent = activity(store, boardId, 0, limit + pinned.size).filter((a) => !pinned.has(a.batch.id))
  return [...pending, ...recent.slice(0, limit)]
}

/** Number of `pending` batches in the library (toolbar badge). */
export function pendingCount(store: LienzoStore): number {
  try {
    return batches(store, 'pending', null, null, MAX_PINNED_PENDING).length
  } catch {
    return 0
  }
}

/**
 * Builds panel entries; titles of linked boards and connection ends are looked up in `store`.
 * `importedFrom` tells which agent authored an imported batch (the web app may not track it: null then).
 */
export function activityEntries(
  activities: readonly BatchActivity[], store: LienzoStore, importedFrom: ((batchId: string) => string | null) | null = null,
): ActivityEntry[] {
  return activities.map((a) => {
    const isAgent = Actor.isAgent(a.batch.actor)
    return {
      id: a.batch.id,
      batch: a.batch,
      lines: activityLines(a.changes, store),
      summary: activitySummary(a.counts),
      boardIds: [...a.boardIds],
      importedFrom: isAgent || !importedFrom ? null : importedFrom(a.batch.id),
      isAgent,
      actorName: actorName(a.batch.actor),
    }
  })
}

/** Headline of a batch: its intent, else its first change. */
export function activityHeadline(entry: ActivityEntry): string {
  const intent = entry.batch.intent
  if (intent != null && intent.length > 0) return intent
  return entry.lines[0]?.text ?? 'Cambios'
}

export function changesToggleText(entry: ActivityEntry, expanded: boolean): string {
  if (expanded) return 'Ocultar cambios'
  return entry.lines.length === 1 ? 'Ver 1 cambio' : `Ver ${entry.lines.length} cambios`
}

/** Status badge of a batch, or null for a plain applied batch. */
export function statusBadge(batch: Batch): { text: string; pending: boolean } | null {
  switch (batch.status) {
    case 'pending': return { text: 'Pendiente', pending: true }
    case 'undone': return { text: 'Deshecho', pending: false }
    case 'discarded': return { text: 'Descartado', pending: false }
    case 'applied': return batch.undoOf != null ? { text: 'Deshacer', pending: false } : null
  }
}

export function activitySummary(counts: ReadonlyMap<string, number> | Readonly<Record<string, number>>): string {
  const n = (key: string): number =>
    (counts instanceof Map ? counts.get(key) : (counts as Readonly<Record<string, number>>)[key]) ?? 0
  const count = (value: number, singular: string, plural: string) => (value === 1 ? `1 ${singular}` : `${value} ${plural}`)
  const parts: string[] = []
  if (n('item.create') > 0) parts.push('+' + count(n('item.create'), 'tarjeta', 'tarjetas'))
  if (n('connection.create') > 0) parts.push('+' + count(n('connection.create'), 'conexión', 'conexiones'))
  if (n('board.create') > 0) parts.push('+' + count(n('board.create'), 'tablero', 'tableros'))
  if (n('folder.create') > 0) parts.push('+' + count(n('folder.create'), 'carpeta', 'carpetas'))
  if (n('item.update') > 0) parts.push(count(n('item.update'), 'tarjeta editada', 'tarjetas editadas'))
  const updatesOther = n('connection.update') + n('board.update') + n('folder.update')
  if (updatesOther > 0) parts.push(count(updatesOther, 'cambio', 'cambios'))
  const deleted = n('item.delete') + n('connection.delete') + n('board.delete') + n('folder.delete')
  if (deleted > 0) parts.push(count(deleted, 'eliminado', 'eliminados'))
  return parts.join(' · ')
}

export function activityLines(changes: readonly Change[], store: LienzoStore): ActivityLine[] {
  const result = changes.slice(0, MAX_LINES).map((change, index) => activityLine(change, index, store))
  if (changes.length > MAX_LINES) {
    const more = changes.length - MAX_LINES
    result.push({ id: MAX_LINES, icon: 'more', text: more === 1 ? 'y 1 cambio más' : `y ${more} cambios más`, itemId: null, boardId: null })
  }
  return result
}

const field = (row: JsonValue | null | undefined, key: string): JsonValue | undefined => (row == null ? undefined : jsonGet(row, key))
const text = (row: JsonValue | null | undefined, key: string): string | null => stringValue(field(row, key))
const sameField = (a: JsonValue | null, b: JsonValue | null, key: string): boolean => encodeJson(field(a, key)) === encodeJson(field(b, key))

function safely<T>(body: () => T, fallback: T): T {
  try {
    return body()
  } catch {
    return fallback
  }
}

export function activityLine(change: Change, index: number, store: LienzoStore): ActivityLine {
  const row = change.after ?? change.before
  switch (change.entity) {
    case 'item': {
      const kind = itemKindFrom(text(row, 'kind')) ?? 'note'
      const name = `${kindNoun(kind)} «${itemTitle(row, kind, store)}»`
      let line: string
      switch (change.op) {
        case 'create': line = `Añadió ${name}`; break
        case 'delete': line = `Eliminó ${name}`; break
        case 'update': line = `${updateVerb(change.before, change.after)} ${name}`; break
      }
      const live = change.op !== 'delete' && safely(() => store.item(change.entityId), null) != null
      return { id: index, icon: kind, text: line, itemId: live ? change.entityId : null, boardId: change.boardId }
    }
    case 'connection': {
      const end = (key: string): string => {
        const id = text(row, key)
        return (id != null ? cardTitle(id, store) : null) ?? '?'
      }
      const rawLabel = text(row, 'label')
      const label = rawLabel != null && rawLabel.length > 0 ? ` (${rawLabel})` : ''
      const verb = change.op === 'create' ? 'Conectó' : change.op === 'delete' ? 'Desconectó' : 'Editó la conexión'
      return {
        id: index, icon: 'connection', text: `${verb} «${end('fromId')}» → «${end('toId')}»${label}`, itemId: null, boardId: change.boardId,
      }
    }
    case 'board': {
      const title = text(row, 'title') ?? 'tablero'
      let line: string
      if (change.op === 'create') line = `Creó el tablero «${title}»`
      else if (change.op === 'delete') line = `Eliminó el tablero «${title}»`
      else if (!sameField(change.before, change.after, 'title')) line = `Renombró «${text(change.before, 'title') ?? ''}» a «${title}»`
      else if (!sameField(change.before, change.after, 'permission')) {
        const permission = boardPermissionFrom(text(change.after, 'permission')) ?? 'free'
        line = `Permisos de «${title}»: ${permissionTitle(permission)}`
      } else if (!sameField(change.before, change.after, 'parentId') || !sameField(change.before, change.after, 'folderId')) {
        line = `Movió el tablero «${title}»`
      } else line = `Editó el tablero «${title}»`
      return { id: index, icon: 'board', text: line, itemId: null, boardId: change.entityId }
    }
    case 'folder': {
      const title = text(row, 'title') ?? 'carpeta'
      let line: string
      if (change.op === 'create') line = `Creó la carpeta «${title}»`
      else if (change.op === 'delete') line = `Eliminó la carpeta «${title}»`
      else if (!sameField(change.before, change.after, 'title')) line = `Renombró la carpeta «${text(change.before, 'title') ?? ''}» a «${title}»`
      else if (!sameField(change.before, change.after, 'parentId')) line = `Movió la carpeta «${title}»`
      else line = `Editó la carpeta «${title}»`
      return { id: index, icon: 'folder', text: line, itemId: null, boardId: null }
    }
  }
}

export function kindNoun(kind: ItemKind): string {
  switch (kind) {
    case 'note': return 'nota'
    case 'link': return 'enlace'
    case 'video': return 'video'
    case 'image': return 'imagen'
    case 'board': return 'tablero'
    case 'ref': return 'referencia'
    case 'column': return 'columna'
  }
}

const IGNORED_KEYS = new Set(['updatedAt', 'updatedBy', 'version'])
const MOVE_KEYS = new Set(['x', 'y', 'z', 'parentItemId', 'sortIndex', 'boardId'])
const SIZE_KEYS = new Set(['w', 'h'])

/** Verb for an item update: move, resize, recolor, or edit. */
export function updateVerb(before: JsonValue | null | undefined, after: JsonValue | null | undefined): string {
  const b = objectValue(before ?? undefined)
  const a = objectValue(after ?? undefined)
  if (!b || !a) return 'Editó'
  const changed = [...new Set([...Object.keys(b), ...Object.keys(a)])]
    .filter((key) => !IGNORED_KEYS.has(key) && encodeJson(jsonGet(b, key)) !== encodeJson(jsonGet(a, key)))
  if (changed.length === 0) return 'Editó'
  if (changed.every((key) => MOVE_KEYS.has(key))) return 'Movió'
  if (changed.length === 1 && changed[0] === 'color') return 'Cambió el color de'
  if (changed.every((key) => SIZE_KEYS.has(key))) return 'Cambió el tamaño de'
  if (changed.includes('deleted')) return 'Restauró'
  return 'Editó'
}

function truncated(title: string, max: number): string {
  return graphemeCount(title) > max ? graphemePrefix(title, max - 1) + '…' : title
}

function itemTitle(row: JsonValue | null | undefined, kind: ItemKind, store: LienzoStore): string {
  const content = field(row, 'content')
  switch (kind) {
    case 'note': {
      const title = MarkdownText.firstLineTitle(text(content, 'text') ?? '', 48) ?? ''
      return title.length === 0 ? 'vacía' : title
    }
    case 'board':
    case 'ref': {
      const target = text(content, 'linkedBoardId')
      const board = target != null ? safely(() => store.board(target, true), null) : null
      return board ? board.title : (text(content, 'title') ?? '?')
    }
    default: {
      const title = text(content, 'title') ?? text(content, 'url') ?? ''
      return title.length === 0 ? 'sin título' : truncated(title, 48)
    }
  }
}

function cardTitle(id: string, store: LienzoStore): string | null {
  const item = safely(() => store.item(id, true), null)
  if (!item) return null
  const title = safely<string | null>(() => store.displayTitle(item), null) ?? intrinsicTitle(item) ?? ''
  return truncated(title, 32)
}

// MARK: - Time

/**
 * "ahora" for the last five seconds, else a short relative time in Spanish ("hace 5 min", "hace 2 h").
 * `createdAt` is in unix seconds (as stored in batches), `nowMs` in milliseconds.
 */
export function relativeTime(createdAt: number, nowMs: number = Date.now()): string {
  const seconds = nowMs / 1000 - createdAt
  if (seconds < 5) return 'ahora'
  const format = (value: number, unit: Intl.RelativeTimeFormatUnit): string => {
    try {
      return new Intl.RelativeTimeFormat('es', { style: 'short', numeric: 'always' }).format(-value, unit)
    } catch {
      const short: Record<string, string> = { second: 's', minute: 'min', hour: 'h', day: 'd', week: 'sem', month: 'm', year: 'a' }
      return `hace ${value} ${short[unit] ?? unit}`
    }
  }
  if (seconds < 60) return format(Math.floor(seconds), 'second')
  const minutes = seconds / 60
  if (minutes < 60) return format(Math.floor(minutes), 'minute')
  const hours = minutes / 60
  if (hours < 24) return format(Math.floor(hours), 'hour')
  const days = hours / 24
  if (days < 7) return format(Math.floor(days), 'day')
  if (days < 30) return format(Math.floor(days / 7), 'week')
  if (days < 365) return format(Math.floor(days / 30), 'month')
  return format(Math.floor(days / 365), 'year')
}
