// The command palette logic (src/app/ui/palette.ts): board ranking, quick commands, search results and snippets.
import { beforeAll, describe, expect, it } from 'vitest'
import { LienzoStore, addNote, createBoard, loadSqlite, makeBoard } from '../../src/core'
import type { BoardListEntry, SearchHit } from '../../src/core'
import {
  PALETTE_SEARCH_LIMIT, boardsMatching, emptyResultsText, fold, movedSelection, paletteCommands, palettePlaceholder, paletteResults,
  paletteScopeTitle, resultCountText, snippetParts,
} from '../../src/app/ui/palette'
import type { PaletteContext, PaletteEntry } from '../../src/app/ui/palette'

function entry(id: string, title: string, path: string, parentId: string | null = null): BoardListEntry {
  return { board: makeBoard({ id, title, parentId }), path, depth: path.split('/').length - 2, itemCount: 0, childCount: 0 }
}

const LIST: BoardListEntry[] = [
  entry('b1', 'Diseño', '/Diseño'),
  entry('b2', 'Diseño web', '/Diseño/Diseño web', 'b1'),
  entry('b3', 'Plan de diseño', '/Plan de diseño'),
  entry('b4', 'Rediseñar', '/Rediseñar'),
  entry('b5', 'Notas', '/Diseño/Notas', 'b1'),
  entry('b6', 'Camión', '/Camión'),
  entry('b7', 'mi-tablero_nuevo', '/mi-tablero_nuevo'),
]

function context(patch: Partial<PaletteContext> = {}): PaletteContext {
  return { boardList: LIST, currentBoardId: 'b1', hasBoard: true, search: () => [], ...patch }
}

const titles = (entries: PaletteEntry[]) => entries.map((e) => e.title)

describe('palette logic', () => {
  it('folds case and accents', () => {
    expect(fold('DISEÑO Camión')).toBe('diseno camion')
    expect(fold('  Árbol ')).toBe('  arbol ')
  })

  it('ranks boards: exact, prefix, word prefix, substring, path', () => {
    // prefix (shorter path first), word prefix, substring, path
    expect(boardsMatching('disen', LIST).map((e) => e.board.id)).toEqual(['b1', 'b2', 'b3', 'b4', 'b5'])
    // exact title first; "Rediseñar" does not contain "diseño"
    expect(boardsMatching('Diseño', LIST).map((e) => e.board.id)).toEqual(['b1', 'b2', 'b3', 'b5'])
    expect(boardsMatching('CAMION', LIST).map((e) => e.board.id)).toEqual(['b6'])
    expect(boardsMatching('nuevo', LIST).map((e) => e.board.id)).toEqual(['b7'])
    expect(boardsMatching('tab', LIST).map((e) => e.board.id)).toEqual(['b7'])
    expect(boardsMatching('zzz', LIST)).toEqual([])
    expect(boardsMatching('  ', LIST, 3).map((e) => e.board.id)).toEqual(['b1', 'b2', 'b3'])
    expect(boardsMatching('diseno', LIST, 2).map((e) => e.board.id)).toEqual(['b1', 'b2'])
  })

  it('breaks ties by path length, then path', () => {
    const list = [entry('x1', 'Ideas', '/Zeta/Ideas'), entry('x2', 'Ideas', '/Alfa/Ideas'), entry('x3', 'Ideas', '/Ideas')]
    expect(boardsMatching('ideas', list).map((e) => e.board.id)).toEqual(['x3', 'x2', 'x1'])
  })

  it('lists boards in "go to board" mode and marks the current one', () => {
    const all = paletteResults({ mode: 'goToBoard', query: '', scope: 'library' }, context())
    expect(all.map((e) => e.id)).toEqual(LIST.map((e) => `board.${e.board.id}`))
    expect(all[0]).toMatchObject({ icon: 'currentBoard', title: 'Diseño', subtitle: '/Diseño', action: { type: 'openBoard', boardId: 'b1' } })
    expect(all[1].icon).toBe('board')
    const filtered = paletteResults({ mode: 'goToBoard', query: 'notas', scope: 'library' }, context())
    expect(filtered.map((e) => e.action)).toEqual([{ type: 'openBoard', boardId: 'b5' }])
  })

  it('offers boards and commands in the quick palette', () => {
    const results = paletteResults({ mode: 'quick', query: '', scope: 'library' }, context())
    expect(titles(results).slice(0, 5)).toEqual(['Ir a Diseño', 'Ir a Diseño web', 'Ir a Plan de diseño', 'Ir a Rediseñar', 'Ir a Notas'])
    expect(titles(results).slice(5)).toEqual([
      'Nueva nota', 'Elementos…', 'Plantillas…', 'Nueva columna', 'Nuevo sub-tablero', 'Añadir enlace…', 'Añadir video de YouTube…', 'Añadir imágenes…',
      'Mostrar «Este tablero»', 'Mostrar actividad', 'Importar archivo .lienzo…', 'Exportar tablero como Markdown…',
      'Exportar tablero como JSON…', 'Exportar tablero como archivo .lienzo…',
    ])
    expect(new Set(results.map((e) => e.id)).size).toBe(results.length)
    expect(results.find((e) => e.title === 'Exportar tablero como JSON…')!.action).toEqual({ type: 'command', command: { type: 'export', format: 'json' } })
    expect(results.find((e) => e.title === 'Mostrar actividad')!.action).toEqual({ type: 'command', command: { type: 'showInspector', tab: 'activity' } })
  })

  it('only offers library commands without a board', () => {
    const results = paletteResults({ mode: 'quick', query: '', scope: 'library' }, context({ hasBoard: false, currentBoardId: null, boardList: [] }))
    expect(titles(results)).toEqual(['Plantillas…', 'Mostrar actividad', 'Importar archivo .lienzo…'])
    expect(paletteCommands(false).filter((c) => c.available).length).toBe(3)
    expect(paletteCommands(true).every((c) => c.available)).toBe(true)
    const typed = paletteResults({ mode: 'quick', query: 'hola', scope: 'library' }, context({ hasBoard: false, currentBoardId: null, boardList: [] }))
    expect(titles(typed)).toEqual(['Buscar «hola»'])
  })

  it('offers the elements that match the text', () => {
    const results = paletteResults({ mode: 'quick', query: 'postgres', scope: 'library' }, context())
    expect(results[0]).toMatchObject({ id: 'element.database', title: 'Añadir base de datos', action: { type: 'command', command: { type: 'newElement', id: 'database' } } })
    const closed = paletteResults({ mode: 'quick', query: 'postgres', scope: 'library' }, context({ hasBoard: false, currentBoardId: null, boardList: [] }))
    expect(titles(closed)).toEqual(['Buscar «postgres»'])
  })

  it('filters commands and adds dynamic entries for typed text', () => {
    const results = paletteResults({ mode: 'quick', query: '  Exportar ', scope: 'library' }, context())
    expect(titles(results)).toEqual([
      'Exportar tablero como Markdown…', 'Exportar tablero como JSON…', 'Exportar tablero como archivo .lienzo…',
      'Nueva nota «Exportar»', 'Nuevo sub-tablero «Exportar»', 'Buscar «Exportar»',
    ])
    const note = results.find((e) => e.id === 'dynamic.note')!
    expect(note.action).toEqual({ type: 'command', command: { type: 'newNote', text: 'Exportar' } })
    expect(results.find((e) => e.id === 'dynamic.board')!.action).toEqual({ type: 'command', command: { type: 'newChildBoard', title: 'Exportar' } })
    const search = results[results.length - 1]
    expect(search).toMatchObject({ id: 'dynamic.search', subtitle: 'En todos los tableros', action: { type: 'command', command: { type: 'search', query: 'Exportar' } } })
    // Accent-insensitive command match; boards matching the text come first.
    const accent = paletteResults({ mode: 'quick', query: 'anadir imag', scope: 'library' }, context())
    expect(titles(accent)[0]).toBe('Añadir imágenes…')
    const boards = paletteResults({ mode: 'quick', query: 'notas', scope: 'library' }, context())
    expect(titles(boards)[0]).toBe('Ir a Notas')
  })

  it('offers links, videos and no sub-board for paths', () => {
    const link = paletteResults({ mode: 'quick', query: 'example.com/page', scope: 'library' }, context())
    const linkEntry = link.find((e) => e.id === 'dynamic.link')!
    expect(linkEntry.title).toBe('Añadir enlace «example.com/page»')
    expect(linkEntry.icon).toBe('link')
    expect(linkEntry.action).toEqual({ type: 'command', command: { type: 'addLink', url: 'https://example.com/page' } })
    expect(link.some((e) => e.id === 'dynamic.board')).toBe(false)
    expect(link.some((e) => e.id === 'dynamic.note')).toBe(true)

    const video = paletteResults({ mode: 'quick', query: 'https://www.youtube.com/watch?v=dQw4w9WgXcQ', scope: 'library' }, context())
    const videoEntry = video.find((e) => e.id === 'dynamic.link')!
    expect(videoEntry.title).toBe('Añadir video «https://www.youtube.com/watch?v=dQw4w9WgXcQ»')
    expect(videoEntry.icon).toBe('video')

    const plain = paletteResults({ mode: 'quick', query: 'una idea', scope: 'library' }, context())
    expect(plain.some((e) => e.id === 'dynamic.link')).toBe(false)
  })

  it('maps search hits and passes the scope', () => {
    const calls: { text: string; boardId: string | null; limit: number }[] = []
    const hits: SearchHit[] = [
      { entity: 'board', id: 'b5', boardId: 'b5', boardPath: '/Diseño/Notas', kind: null, title: 'Notas', snippet: null, rank: -2 },
      { entity: 'item', id: 'i1', boardId: 'b1', boardPath: '/Diseño', kind: 'link', title: 'Guía', snippet: 'una ⟦nota⟧ larga', rank: -1 },
      { entity: 'item', id: 'i2', boardId: 'b1', boardPath: '/Diseño', kind: null, title: '', snippet: null, rank: 0 },
    ]
    const ctx = context({
      search: (text, boardId, limit) => {
        calls.push({ text, boardId, limit })
        return hits
      },
    })
    const results = paletteResults({ mode: 'search', query: '  nota ', scope: 'board' }, ctx)
    expect(calls).toEqual([{ text: 'nota', boardId: 'b1', limit: PALETTE_SEARCH_LIMIT }])
    expect(results).toEqual([
      { id: 'board.b5', icon: 'board', title: 'Notas', subtitle: '/Diseño/Notas', snippet: null, action: { type: 'openBoard', boardId: 'b5' } },
      { id: 'item.i1', icon: 'link', title: 'Guía', subtitle: '/Diseño', snippet: 'una ⟦nota⟧ larga', action: { type: 'openItem', boardId: 'b1', itemId: 'i1' } },
      { id: 'item.i2', icon: 'doc', title: 'Sin título', subtitle: '/Diseño', snippet: null, action: { type: 'openItem', boardId: 'b1', itemId: 'i2' } },
    ])
    paletteResults({ mode: 'search', query: 'nota', scope: 'library' }, ctx)
    expect(calls[1].boardId).toBeNull()
    // An empty query does not search; a failing search gives no results.
    expect(paletteResults({ mode: 'search', query: '   ', scope: 'library' }, ctx)).toEqual([])
    expect(calls.length).toBe(2)
    const failing = context({ search: () => { throw new Error('bad query') } })
    expect(paletteResults({ mode: 'search', query: 'x', scope: 'library' }, failing)).toEqual([])
  })

  it('moves the selection around', () => {
    expect(movedSelection(0, 1, 3)).toBe(1)
    expect(movedSelection(2, 1, 3)).toBe(0)
    expect(movedSelection(0, -1, 3)).toBe(2)
    expect(movedSelection(5, 1, 0)).toBe(0)
  })

  it('has the native texts', () => {
    expect(palettePlaceholder('search')).toBe('Buscar en tus tableros…')
    expect(palettePlaceholder('quick')).toBe('Ir a un tablero o crear algo…')
    expect(palettePlaceholder('goToBoard')).toBe('Ir al tablero…')
    expect(paletteScopeTitle('library')).toBe('Todos los tableros')
    expect(paletteScopeTitle('board')).toBe('Este tablero')
    expect(emptyResultsText('search', 'abc')).toBe('Sin resultados para «abc»')
    expect(emptyResultsText('quick', 'abc')).toBe('No hay coincidencias')
    expect(resultCountText(12)).toBe('12 resultados')
    expect(resultCountText(PALETTE_SEARCH_LIMIT)).toBe('50+ resultados')
  })

  it('splits snippets at the match markers', () => {
    expect(snippetParts('una ⟦nota⟧ con [[wiki]] y ⟦otra⟧')).toEqual([
      { text: 'una ', match: false }, { text: 'nota', match: true }, { text: ' con [[wiki]] y ', match: false }, { text: 'otra', match: true },
    ])
    expect(snippetParts('sin marcas')).toEqual([{ text: 'sin marcas', match: false }])
    expect(snippetParts('⟦abierta')).toEqual([{ text: 'abierta', match: true }])
    expect(snippetParts('cierre⟧ suelto')).toEqual([{ text: 'cierre⟧ suelto', match: false }])
    expect(snippetParts('')).toEqual([])
  })
})

describe('palette search against a real library', () => {
  beforeAll(async () => {
    await loadSqlite()
  })

  it('finds cards and boards through the full-text index', () => {
    const store = new LienzoStore()
    store.postsNotifications = false
    const recipes = store.write('user', (w) => createBoard(w, 'Recetas', null)).value.board
    const travel = store.write('user', (w) => createBoard(w, 'Viajes', null)).value.board
    const paella = store.write('user', (w) => addNote(w, recipes.id, 'Paella valenciana con azafrán')).value
    store.write('user', (w) => addNote(w, travel.id, 'Comer paella en Valencia'))
    const ctx: PaletteContext = {
      boardList: store.boardList(), currentBoardId: recipes.id, hasBoard: true,
      search: (text, boardId, limit) => store.search(text, boardId, null, limit),
    }
    const everywhere = paletteResults({ mode: 'search', query: 'paella', scope: 'library' }, ctx)
    expect(everywhere.length).toBe(2)
    expect(everywhere.every((e) => e.action.type === 'openItem')).toBe(true)
    const scoped = paletteResults({ mode: 'search', query: 'paella', scope: 'board' }, ctx)
    expect(scoped.map((e) => e.action)).toEqual([{ type: 'openItem', boardId: recipes.id, itemId: paella.id }])
    expect(scoped[0].subtitle).toBe('/Recetas')
    expect(snippetParts(scoped[0].snippet ?? '').some((p) => p.match && p.text.toLowerCase() === 'paella')).toBe(true)
    const boards = paletteResults({ mode: 'search', query: 'viajes', scope: 'library' }, ctx)
    expect(boards.map((e) => e.action)).toContainEqual({ type: 'openBoard', boardId: travel.id })
    expect(paletteResults({ mode: 'search', query: 'inexistente', scope: 'library' }, ctx)).toEqual([])
    // "Go to board" over the real list.
    expect(paletteResults({ mode: 'goToBoard', query: 'via', scope: 'library' }, ctx).map((e) => e.id)).toEqual([`board.${travel.id}`])
    store.close()
  })
})
