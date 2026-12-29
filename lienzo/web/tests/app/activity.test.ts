// The activity panel data (src/app/ui/activity.ts): batches described in Spanish, pending batches pinned first.
import { beforeAll, describe, expect, it } from 'vitest'
import {
  LienzoStore, addLink, addNote, addRef, changesInBatch, connect, createBoard, deleteEntities, editItem, loadSqlite, moveBoard,
  renameBoard, setPermission, undoBatch, updateConnection,
} from '../../src/core'
import type { Change, JsonValue } from '../../src/core'
import {
  MAX_LINES, activityEntries, activityHeadline, activityLine, activityLines, activitySummary, activityToolbarHelp, activityToolbarTitle,
  actorName, agentDisplayName, changesToggleText, exportFormatTitle, kindNoun, panelActivities, pendingCount, pendingHeaderText,
  permissionTitle, relativeTime, statusBadge, updateVerb,
} from '../../src/app/ui/activity'

const CLAUDE = 'agent:claude-code'

function library() {
  const store = new LienzoStore()
  store.postsNotifications = false
  const board = store.write('user', 'Nuevo tablero', (w) => createBoard(w, 'Ideas', null)).value.board
  return { store, board }
}

/** Texts of the lines of one batch. */
function texts(store: LienzoStore, batchId: string): string[] {
  return activityLines(changesInBatch(store, batchId), store).map((l) => l.text)
}

describe('activity describer', () => {
  beforeAll(async () => {
    await loadSqlite()
  })

  it('names actors', () => {
    expect(agentDisplayName('agent:claude-code')).toBe('Claude')
    expect(agentDisplayName('agent:cli')).toBe('cli')
    expect(actorName('user')).toBe('Tú')
    expect(actorName('user:carlos')).toBe('Tú')
    expect(actorName('sync:ipad')).toBe('Otro dispositivo')
    expect(actorName('agent:Claude')).toBe('Claude')
    expect(actorName('agent:codex')).toBe('codex')
  })

  it('has the native labels', () => {
    expect(permissionTitle('free')).toBe('Editar libremente')
    expect(permissionTitle('confirm')).toBe('Pedir confirmación por lote')
    expect(permissionTitle('readonly')).toBe('Sólo lectura')
    expect(exportFormatTitle('md')).toBe('Markdown')
    expect(exportFormatTitle('json')).toBe('JSON')
    expect(exportFormatTitle('lienzo')).toBe('Archivo Lienzo')
    expect(['note', 'link', 'video', 'image', 'board', 'ref', 'column'].map((k) => kindNoun(k as never)))
      .toEqual(['nota', 'enlace', 'video', 'imagen', 'tablero', 'referencia', 'columna'])
    expect(activityToolbarTitle(0)).toBe('Actividad')
    expect(activityToolbarTitle(3)).toBe('Actividad (3)')
    expect(activityToolbarHelp(1)).toContain('1 lote de un agente espera')
    expect(activityToolbarHelp(2)).toContain('2 lotes de agentes esperan')
    expect(pendingHeaderText(1)).toBe('1 lote espera tu confirmación')
    expect(pendingHeaderText(4)).toBe('4 lotes esperan tu confirmación')
  })

  it('summarizes counts', () => {
    expect(activitySummary(new Map())).toBe('')
    expect(activitySummary(new Map([['item.create', 3], ['connection.create', 1], ['item.update', 1]])))
      .toBe('+3 tarjetas · +1 conexión · 1 tarjeta editada')
    expect(activitySummary({ 'board.create': 2, 'connection.update': 1, 'board.update': 1, 'item.delete': 1, 'board.delete': 1 }))
      .toBe('+2 tableros · 2 cambios · 2 eliminados')
    expect(activitySummary({ 'item.create': 1, 'item.update': 2, 'connection.delete': 1 })).toBe('+1 tarjeta · 2 tarjetas editadas · 1 eliminado')
  })

  it('picks the verb of an item update', () => {
    const base: JsonValue = { x: 1, y: 2, w: 200, color: null, content: { text: 'a' }, version: 1, updatedAt: 10, deleted: false }
    const patched = (patch: { [key: string]: JsonValue }): JsonValue => ({ ...(base as { [key: string]: JsonValue }), version: 2, updatedAt: 11, ...patch })
    expect(updateVerb(base, patched({}))).toBe('Editó')
    expect(updateVerb(base, patched({ x: 50, y: 60 }))).toBe('Movió')
    expect(updateVerb(base, patched({ parentItemId: 'col', sortIndex: 1 }))).toBe('Movió')
    expect(updateVerb(base, patched({ color: 'red' }))).toBe('Cambió el color de')
    expect(updateVerb(base, patched({ w: 320 }))).toBe('Cambió el tamaño de')
    expect(updateVerb(base, patched({ deleted: true, x: 3 }))).toBe('Restauró')
    expect(updateVerb(base, patched({ content: { text: 'b' } }))).toBe('Editó')
    expect(updateVerb(base, patched({ content: { text: 'b' }, x: 9 }))).toBe('Editó')
    expect(updateVerb(null, base)).toBe('Editó')
    expect(updateVerb(base, 'nope')).toBe('Editó')
  })

  it('describes card changes', () => {
    const { store, board } = library()
    const created = store.write('user', 'Notas', (w) => ({
      idea: addNote(w, board.id, '# Idea **grande**\nmás texto'),
      empty: addNote(w, board.id, ''),
      link: addLink(w, board.id, 'https://example.com/a', 'Ejemplo'),
    }))
    const { idea, empty, link } = created.value
    expect(texts(store, created.batch!.id)).toEqual(['Añadió nota «Idea grande»', 'Añadió nota «vacía»', 'Añadió enlace «Ejemplo»'])

    const moved = store.write('user', 'Mover', (w) => editItem(w, idea.id, { x: 400, y: 300 }))
    expect(texts(store, moved.batch!.id)).toEqual(['Movió nota «Idea grande»'])
    const recolored = store.write('user', 'Color', (w) => editItem(w, idea.id, { color: { value: 'yellow' } }))
    expect(texts(store, recolored.batch!.id)).toEqual(['Cambió el color de nota «Idea grande»'])
    const resized = store.write('user', 'Tamaño', (w) => editItem(w, idea.id, { w: 360 }))
    expect(texts(store, resized.batch!.id)).toEqual(['Cambió el tamaño de nota «Idea grande»'])
    const edited = store.write('user', 'Editar', (w) => editItem(w, idea.id, { text: 'Otra cosa' }))
    expect(texts(store, edited.batch!.id)).toEqual(['Editó nota «Otra cosa»'])

    // Lines of live cards can be clicked; deleted ones cannot.
    const liveLine = activityLines(changesInBatch(store, edited.batch!.id), store)[0]
    expect(liveLine).toMatchObject({ id: 0, icon: 'note', itemId: idea.id, boardId: board.id })
    const deleted = store.write('user', 'Eliminar', (w) => deleteEntities(w, [empty.id, link.id]))
    const deletedLines = activityLines(changesInBatch(store, deleted.batch!.id), store)
    expect(deletedLines.map((l) => l.text).sort()).toEqual(['Eliminó enlace «Ejemplo»', 'Eliminó nota «vacía»'])
    expect(deletedLines.every((l) => l.itemId == null)).toBe(true)
    // The creation line of a card deleted since is not clickable either.
    expect(activityLines(changesInBatch(store, created.batch!.id), store).map((l) => l.itemId)).toEqual([idea.id, null, null])
    store.close()
  })

  it('truncates long titles and falls back for cards without one', () => {
    const { store, board } = library()
    const long = 'x'.repeat(60)
    const result = store.write('user', 'Enlaces', (w) => ({
      long: addLink(w, board.id, 'https://example.com/long', long),
      bare: addLink(w, board.id, 'https://example.com/bare'),
      note: addNote(w, board.id, 'y'.repeat(70)),
    }))
    const lines = texts(store, result.batch!.id)
    expect(lines[0]).toBe(`Añadió enlace «${'x'.repeat(47)}…»`)
    expect(lines[1]).toBe('Añadió enlace «https://example.com/bare»')
    expect(lines[2]).toBe(`Añadió nota «${'y'.repeat(47)}…»`)
    store.close()
  })

  it('describes connections', () => {
    const { store, board } = library()
    const { a, b } = store.write('user', 'Notas', (w) => ({ a: addNote(w, board.id, 'Origen'), b: addNote(w, board.id, 'Destino') })).value
    const connected = store.write('user', 'Conectar', (w) => connect(w, a.id, b.id, 'causa'))
    expect(texts(store, connected.batch!.id)).toEqual(['Conectó «Origen» → «Destino» (causa)'])
    const line = activityLines(changesInBatch(store, connected.batch!.id), store)[0]
    expect(line).toMatchObject({ icon: 'connection', itemId: null, boardId: board.id })
    const relabeled = store.write('user', 'Etiqueta', (w) => updateConnection(w, connected.value.id, { label: { value: null } }))
    expect(texts(store, relabeled.batch!.id)).toEqual(['Editó la conexión «Origen» → «Destino»'])
    // Deleting a card takes its connections: titles of deleted cards are still found.
    const removed = store.write('user', 'Eliminar', (w) => deleteEntities(w, [a.id]))
    expect(texts(store, removed.batch!.id).sort()).toEqual(['Desconectó «Origen» → «Destino»', 'Eliminó nota «Origen»'])
    store.close()
  })

  it('describes board changes and board / reference cards', () => {
    const { store, board } = library()
    const child = store.write('user', 'Nuevo sub-tablero', (w) => createBoard(w, 'Hijo', board.id))
    expect(texts(store, child.batch!.id)).toEqual(['Creó el tablero «Hijo»', 'Añadió tablero «Hijo»'])
    const childId = child.value.board.id
    const boardLine = activityLines(changesInBatch(store, child.batch!.id), store)[0]
    expect(boardLine).toMatchObject({ icon: 'board', boardId: childId, itemId: null })

    const renamed = store.write('user', 'Renombrar', (w) => renameBoard(w, childId, 'Proyecto'))
    expect(texts(store, renamed.batch!.id)).toContain('Renombró «Hijo» a «Proyecto»')
    const permission = store.write('user', 'Permisos', (w) => setPermission(w, childId, 'readonly'))
    expect(texts(store, permission.batch!.id)).toEqual(['Permisos de «Proyecto»: Sólo lectura'])
    const other = store.write('user', 'Otro', (w) => createBoard(w, 'Otro', null)).value.board
    const ref = store.write('user', 'Referencia', (w) => addRef(w, other.id, childId))
    expect(texts(store, ref.batch!.id)).toEqual(['Añadió referencia «Proyecto»'])
    const movedBoard = store.write('user', 'Mover tablero', (w) => moveBoard(w, childId, other.id))
    expect(texts(store, movedBoard.batch!.id)).toContain('Movió el tablero «Proyecto»')
    store.close()
  })

  it('caps the lines of a batch', () => {
    const { store, board } = library()
    const many = store.write('user', 'Muchas', (w) => {
      for (let i = 0; i < MAX_LINES + 3; i++) addNote(w, board.id, `Nota ${i}`)
    })
    const lines = activityLines(changesInBatch(store, many.batch!.id), store)
    expect(lines.length).toBe(MAX_LINES + 1)
    expect(lines[MAX_LINES]).toMatchObject({ id: MAX_LINES, icon: 'more', text: 'y 3 cambios más', itemId: null })
    const one = changesInBatch(store, many.batch!.id).slice(0, MAX_LINES + 1)
    expect(activityLines(one, store)[MAX_LINES].text).toBe('y 1 cambio más')
    store.close()
  })

  it('tolerates rows it cannot read', () => {
    const { store } = library()
    const change: Change = {
      seq: 1, batchId: 'b', boardId: 'gone', entity: 'item', entityId: 'missing', op: 'update', actor: 'user', before: null, after: null, at: 0,
    }
    expect(activityLine(change, 0, store)).toMatchObject({ text: 'Editó nota «vacía»', itemId: null })
    expect(activityLine({ ...change, entity: 'connection', op: 'create' }, 1, store).text).toBe('Conectó «?» → «?»')
    expect(activityLine({ ...change, entity: 'board', op: 'delete' }, 2, store).text).toBe('Eliminó el tablero «tablero»')
    expect(activityLine({ ...change, entity: 'board', before: { title: 'A' }, after: { title: 'A' } }, 3, store).text).toBe('Editó el tablero «A»')
    store.close()
  })

  it('builds panel entries with pending batches pinned first', () => {
    const { store, board } = library()
    const other = store.write('user', 'Otro', (w) => createBoard(w, 'Revisado', null, undefined, 'confirm')).value.board
    store.write('user', 'Nota mía', (w) => addNote(w, board.id, 'Mía'))
    const agent = store.write(CLAUDE, 'Añadir ideas', (w) => {
      addNote(w, other.id, 'Idea 1')
      addNote(w, other.id, 'Idea 2')
    })
    expect(agent.batch!.status).toBe('pending')
    const applied = store.write(CLAUDE, null, (w) => addNote(w, board.id, 'Del agente'))
    expect(applied.batch!.status).toBe('applied')
    for (let i = 0; i < 4; i++) store.write('user', `Nota ${i}`, (w) => addNote(w, board.id, `N${i}`))
    expect(pendingCount(store)).toBe(1)

    // Scope "this board": the pending batch of another board is still listed, first.
    const scoped = activityEntries(panelActivities(store, board.id, 3), store)
    expect(scoped.map((e) => e.batch.status)).toEqual(['pending', 'applied', 'applied', 'applied'])
    expect(scoped[0].id).toBe(agent.batch!.id)
    expect(scoped[0]).toMatchObject({ isAgent: true, actorName: 'Claude', summary: '+2 tarjetas', importedFrom: null })
    expect(scoped[0].boardIds).toEqual([other.id])
    expect(activityHeadline(scoped[0])).toBe('Añadir ideas')
    expect(changesToggleText(scoped[0], false)).toBe('Ver 2 cambios')
    expect(changesToggleText(scoped[0], true)).toBe('Ocultar cambios')
    expect(statusBadge(scoped[0].batch)).toEqual({ text: 'Pendiente', pending: true })
    expect(scoped.slice(1).map((e) => e.batch.intent)).toEqual(['Nota 3', 'Nota 2', 'Nota 1'])
    expect(scoped[1]).toMatchObject({ isAgent: false, actorName: 'Tú' })
    expect(changesToggleText(scoped[1], false)).toBe('Ver 1 cambio')
    expect(statusBadge(scoped[1].batch)).toBeNull()

    // Whole library: the pending batch is not repeated among the recent ones.
    const all = activityEntries(panelActivities(store, null, 50), store)
    expect(all.filter((e) => e.id === agent.batch!.id).length).toBe(1)
    expect(all.length).toBe(9)
    // Without an intent the headline is the first change.
    const agentApplied = all.find((e) => e.id === applied.batch!.id)!
    expect(activityHeadline(agentApplied)).toBe('Añadió nota «Del agente»')

    // Undone batches and the undo itself are labelled.
    const undo = store.write('user', 'Deshacer lote', (w) => undoBatch(w, applied.batch!.id))
    const after = activityEntries(panelActivities(store, null, 50), store)
    expect(statusBadge(after.find((e) => e.id === applied.batch!.id)!.batch)).toEqual({ text: 'Deshecho', pending: false })
    expect(statusBadge(after.find((e) => e.id === undo.batch!.id)!.batch)).toEqual({ text: 'Deshacer', pending: false })

    // Imported content: the provenance lookup is only asked for non-agent batches.
    const asked: string[] = []
    const withProvenance = activityEntries(panelActivities(store, null, 50), store, (id) => {
      asked.push(id)
      return CLAUDE
    })
    expect(withProvenance.every((e) => (e.isAgent ? e.importedFrom == null : e.importedFrom === CLAUDE))).toBe(true)
    expect(asked).not.toContain(agent.batch!.id)
    store.close()
  })

  it('formats relative times', () => {
    const now = 1_700_000_000_000
    const ago = (seconds: number) => relativeTime(now / 1000 - seconds, now)
    expect(ago(0)).toBe('ahora')
    expect(ago(4)).toBe('ahora')
    expect(ago(-30)).toBe('ahora')
    expect(ago(30)).toMatch(/^hace 30\s?s/)
    expect(ago(5 * 60 + 10)).toMatch(/^hace 5\s?min/)
    expect(ago(3 * 3600)).toMatch(/^hace 3\s?h/)
    expect(ago(2 * 86400)).toMatch(/^hace 2\s?d/)
    expect(ago(400 * 86400)).toMatch(/^hace 1\s?a/)
  })
})
