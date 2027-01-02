// Results of the command palette (twin of App/Shared/Model/AppModel+Palette.swift and the board ranking of
// WikiAutocomplete in AppModel+WikiAutocomplete.swift). Pure: no DOM, no app model.
import { ElementPreset, SearchHitMarks, URLTools, YouTube } from '../../core'
import type { BoardListEntry, ExportFormat, ItemKind, SearchHit } from '../../core'
import type { InspectorTab, PaletteMode } from '../state'

/** Search scope of the search palette. */
export type PaletteScope = 'library' | 'board'
export const PALETTE_SCOPES: readonly PaletteScope[] = ['library', 'board']

export function paletteScopeTitle(scope: PaletteScope): string {
  return scope === 'library' ? 'Todos los tableros' : 'Este tablero'
}

export function palettePlaceholder(mode: PaletteMode): string {
  switch (mode) {
    case 'search': return 'Buscar en tus tableros…'
    case 'quick': return 'Ir a un tablero o crear algo…'
    case 'goToBoard': return 'Ir al tablero…'
  }
}

/** Commands offered by the quick palette. */
export type PaletteCommand =
  | { type: 'newNote'; text: string | null }
  | { type: 'showElements' }
  | { type: 'newElement'; id: string }
  | { type: 'newColumn' }
  | { type: 'newChildBoard'; title: string | null }
  | { type: 'addLink'; url: string | null }
  | { type: 'addVideo' }
  | { type: 'addImages' }
  | { type: 'search'; query: string }
  | { type: 'showInspector'; tab: InspectorTab }
  | { type: 'showTemplates' }
  | { type: 'importArchive' }
  | { type: 'export'; format: ExportFormat }

export type PaletteAction =
  | { type: 'openBoard'; boardId: string }
  | { type: 'openItem'; boardId: string; itemId: string }
  | { type: 'command'; command: PaletteCommand }

export type PaletteIcon =
  | ItemKind | 'currentBoard' | 'search' | 'info' | 'activity' | 'import' | 'markdown' | 'json' | 'archive' | 'newBoard' | 'doc' | 'elements'

/** One result row. */
export interface PaletteEntry {
  id: string
  icon: PaletteIcon
  title: string
  subtitle: string | null
  /** Search snippet with `⟦` `⟧` around matched terms (see `snippetParts`). */
  snippet: string | null
  action: PaletteAction
}

export interface PaletteQuery {
  mode: PaletteMode
  query: string
  scope: PaletteScope
}

/** What the results depend on besides the query. */
export interface PaletteContext {
  /** `LienzoStore.boardList()` (tree order). */
  boardList: readonly BoardListEntry[]
  currentBoardId: string | null
  /** A board is open (card commands apply). */
  hasBoard: boolean
  /** Full-text search (`store.search(text, boardId, null, limit)`); may throw. */
  search: (text: string, boardId: string | null, limit: number) => SearchHit[]
}

export const PALETTE_SEARCH_LIMIT = 50

/** Case- and accent-insensitive form of a string. */
export function fold(s: string): string {
  return s.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase()
}

const count = (s: string): number => [...s].length

/**
 * Boards matching `query` (case- and accent-insensitive): exact title, then title prefix, word prefix, substring of
 * the title, substring of the path; ties by path. Empty query = boards in tree order.
 */
export function boardsMatching(query: string, list: readonly BoardListEntry[], limit = 8): BoardListEntry[] {
  const q = fold(query.trim())
  if (q.length === 0) return list.slice(0, limit)
  const scored: { rank: number; entry: BoardListEntry }[] = []
  for (const entry of list) {
    const title = fold(entry.board.title)
    let rank: number
    if (title === q) rank = 0
    else if (title.startsWith(q)) rank = 1
    else if (title.split(/[ \-_]/).some((word) => word.length > 0 && word.startsWith(q))) rank = 2
    else if (title.includes(q)) rank = 3
    else if (fold(entry.path).includes(q)) rank = 4
    else continue
    scored.push({ rank, entry })
  }
  scored.sort((a, b) => {
    if (a.rank !== b.rank) return a.rank - b.rank
    const la = count(a.entry.path)
    const lb = count(b.entry.path)
    if (la !== lb) return la - lb
    return a.entry.path < b.entry.path ? -1 : a.entry.path > b.entry.path ? 1 : 0
  })
  return scored.slice(0, limit).map((s) => s.entry)
}

export function paletteResults(state: PaletteQuery, context: PaletteContext): PaletteEntry[] {
  switch (state.mode) {
    case 'search': return searchResults(state.query, state.scope, context)
    case 'goToBoard': return boardResults(state.query, PALETTE_SEARCH_LIMIT, context)
    case 'quick': return quickResults(state.query, context)
  }
}

function searchResults(query: string, scope: PaletteScope, context: PaletteContext): PaletteEntry[] {
  const trimmed = query.trim()
  if (trimmed.length === 0) return []
  const boardId = scope === 'board' ? context.currentBoardId : null
  let hits: SearchHit[]
  try {
    hits = context.search(trimmed, boardId, PALETTE_SEARCH_LIMIT)
  } catch {
    return []
  }
  return hits.map((hit): PaletteEntry => {
    if (hit.entity === 'board') {
      return {
        id: `board.${hit.id}`, icon: 'board', title: hit.title, subtitle: hit.boardPath, snippet: null,
        action: { type: 'openBoard', boardId: hit.id },
      }
    }
    return {
      id: `item.${hit.id}`, icon: hit.kind ?? 'doc', title: hit.title.length === 0 ? 'Sin título' : hit.title, subtitle: hit.boardPath,
      snippet: hit.snippet, action: { type: 'openItem', boardId: hit.boardId, itemId: hit.id },
    }
  })
}

function boardResults(query: string, limit: number, context: PaletteContext): PaletteEntry[] {
  const matches = query.trim().length === 0 ? context.boardList.slice(0, limit) : boardsMatching(query, context.boardList, limit)
  return matches.map((entry): PaletteEntry => ({
    id: `board.${entry.board.id}`,
    icon: entry.board.id === context.currentBoardId ? 'currentBoard' : 'board',
    title: entry.board.title,
    subtitle: entry.path,
    snippet: null,
    action: { type: 'openBoard', boardId: entry.board.id },
  }))
}

interface CommandRow { icon: PaletteIcon; title: string; command: PaletteCommand; available: boolean }

/** Static commands of the quick palette, in the order they are listed. */
export function paletteCommands(hasBoard: boolean): CommandRow[] {
  return [
    { icon: 'note', title: 'Nueva nota', command: { type: 'newNote', text: null }, available: hasBoard },
    { icon: 'elements', title: 'Elementos…', command: { type: 'showElements' }, available: hasBoard },
    { icon: 'elements', title: 'Plantillas…', command: { type: 'showTemplates' }, available: true },
    { icon: 'column', title: 'Nueva columna', command: { type: 'newColumn' }, available: hasBoard },
    { icon: 'board', title: 'Nuevo sub-tablero', command: { type: 'newChildBoard', title: null }, available: hasBoard },
    { icon: 'link', title: 'Añadir enlace…', command: { type: 'addLink', url: null }, available: hasBoard },
    { icon: 'video', title: 'Añadir video de YouTube…', command: { type: 'addVideo' }, available: hasBoard },
    { icon: 'image', title: 'Añadir imágenes…', command: { type: 'addImages' }, available: hasBoard },
    { icon: 'info', title: 'Mostrar «Este tablero»', command: { type: 'showInspector', tab: 'info' }, available: hasBoard },
    { icon: 'activity', title: 'Mostrar actividad', command: { type: 'showInspector', tab: 'activity' }, available: true },
    { icon: 'import', title: 'Importar archivo .lienzo…', command: { type: 'importArchive' }, available: true },
    { icon: 'markdown', title: 'Exportar tablero como Markdown…', command: { type: 'export', format: 'md' }, available: hasBoard },
    { icon: 'json', title: 'Exportar tablero como JSON…', command: { type: 'export', format: 'json' }, available: hasBoard },
    { icon: 'archive', title: 'Exportar tablero como archivo .lienzo…', command: { type: 'export', format: 'lienzo' }, available: hasBoard },
  ]
}

function quickResults(query: string, context: PaletteContext): PaletteEntry[] {
  const trimmed = query.trim()
  const folded = fold(trimmed)
  const result: PaletteEntry[] = boardResults(trimmed, trimmed.length === 0 ? 5 : 8, context)
    .map((entry) => ({ ...entry, title: `Ir a ${entry.title}` }))
  const boardOpen = context.hasBoard
  paletteCommands(boardOpen)
    .filter((c) => c.available && (folded.length === 0 || fold(c.title).includes(folded)))
    .forEach((c, index) => {
      result.push({ id: `command.${index}.${c.title}`, icon: c.icon, title: c.title, subtitle: null, snippet: null, action: { type: 'command', command: c.command } })
    })
  if (trimmed.length === 0) return result
  if (boardOpen) {
    for (const preset of ElementPreset.search(trimmed).filter((e) => e.look != null).slice(0, 5)) {
      result.push({
        id: `element.${preset.id}`, icon: 'elements', title: `Añadir ${preset.title.toLowerCase()}`, subtitle: null, snippet: null,
        action: { type: 'command', command: { type: 'newElement', id: preset.id } },
      })
    }
  }
  if (boardOpen && URLTools.looksLikeURL(trimmed)) {
    const url = URLTools.normalize(trimmed)
    if (url != null) {
      const isVideo = YouTube.videoId(url) != null
      result.push({
        id: 'dynamic.link', icon: isVideo ? 'video' : 'link', title: isVideo ? `Añadir video «${trimmed}»` : `Añadir enlace «${trimmed}»`,
        subtitle: null, snippet: null, action: { type: 'command', command: { type: 'addLink', url } },
      })
    }
  }
  if (boardOpen) {
    result.push({
      id: 'dynamic.note', icon: 'note', title: `Nueva nota «${trimmed}»`, subtitle: null, snippet: null,
      action: { type: 'command', command: { type: 'newNote', text: trimmed } },
    })
    if (!trimmed.includes('/') && !trimmed.includes('\n')) {
      result.push({
        id: 'dynamic.board', icon: 'newBoard', title: `Nuevo sub-tablero «${trimmed}»`, subtitle: null, snippet: null,
        action: { type: 'command', command: { type: 'newChildBoard', title: trimmed } },
      })
    }
  }
  result.push({
    id: 'dynamic.search', icon: 'search', title: `Buscar «${trimmed}»`, subtitle: 'En todos los tableros', snippet: null,
    action: { type: 'command', command: { type: 'search', query: trimmed } },
  })
  return result
}

/** Index after moving the selection by `delta` rows, wrapping around. */
export function movedSelection(selectedIndex: number, delta: number, resultCount: number): number {
  if (resultCount <= 0) return 0
  return (((selectedIndex + delta) % resultCount) + resultCount) % resultCount
}

/** "Sin resultados para «x»" (search) or "No hay coincidencias". */
export function emptyResultsText(mode: PaletteMode, query: string): string {
  return mode === 'search' ? `Sin resultados para «${query}»` : 'No hay coincidencias'
}

/** "12 resultados", "50+ resultados" at the limit. */
export function resultCountText(count: number): string {
  return count >= PALETTE_SEARCH_LIMIT ? `${count}+ resultados` : `${count} resultados`
}

export interface SnippetPart { text: string; match: boolean }

/**
 * Splits an FTS snippet (`⟦match⟧` markers) into plain and matched parts. Other brackets (`[[wiki]]`, markdown)
 * are kept as text.
 */
export function snippetParts(snippet: string): SnippetPart[] {
  const parts: SnippetPart[] = []
  let buffer = ''
  let inMatch = false
  const flush = () => {
    if (buffer.length === 0) return
    parts.push({ text: buffer, match: inMatch })
    buffer = ''
  }
  for (const character of snippet) {
    if (character === SearchHitMarks.MATCH_START && !inMatch) {
      flush()
      inMatch = true
    } else if (character === SearchHitMarks.MATCH_END && inMatch) {
      flush()
      inMatch = false
    } else {
      buffer += character
    }
  }
  flush()
  return parts
}
