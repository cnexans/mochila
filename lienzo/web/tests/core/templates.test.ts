// The template bank (docs/SPEC.md «Templates»): the catalogue, its pictures and putting a template on a board.
import { execFileSync } from 'node:child_process'
import { fileURLToPath } from 'node:url'
import { beforeAll, describe, expect, it } from 'vitest'
import {
  Geometry, LienzoError, LienzoStore, Rect, TemplateLanguages, Templates, addNote, createBoard, decodeArchive, loadSqlite, setPermission,
  undoBatch, useTemplate,
} from '../../src/core'
import type { Board } from '../../src/core'

const USER = 'user'

function lib() {
  const store = new LienzoStore()
  store.postsNotifications = false
  const board = (title: string): Board => store.write(USER, (w) => createBoard(w, title)).value.board
  return { store, board }
}

const overlaps = (a: Rect, b: Rect): boolean => a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h

describe('templates', () => {
  beforeAll(async () => {
    await loadSqlite()
  })

  it('the generated bank matches templates/', () => {
    const script = fileURLToPath(new URL('../../../scripts/generate-templates.py', import.meta.url))
    expect(execFileSync('python3', [script, '--check'], { encoding: 'utf8' }).trim()).toBe('up to date')
  })

  it('every template has both languages, a category and a valid archive of the same shape', () => {
    const categories = new Set(Templates.categories().map((c) => c.id))
    expect(Templates.all().length).toBeGreaterThanOrEqual(27)
    expect(new Set(Templates.all().map((t) => t.id)).size).toBe(Templates.all().length)
    for (const t of Templates.all()) {
      expect(categories.has(t.category), t.id).toBe(true)
      const [es, en] = TemplateLanguages.map((l) => decodeArchive(t.archive[l]))
      expect(es.boards.find((b) => b.id === es.root)?.title, t.id).toBe(t.title.es)
      expect(en.boards.find((b) => b.id === en.root)?.title, t.id).toBe(t.title.en)
      // The two languages differ in words only.
      expect(en.items.map((i) => [i.id, i.kind, i.x, i.y, i.w, i.color, i.parentItemId]), t.id)
        .toEqual(es.items.map((i) => [i.id, i.kind, i.x, i.y, i.w, i.color, i.parentItemId]))
      expect(en.connections.map((c) => [c.fromId, c.toId]), t.id).toEqual(es.connections.map((c) => [c.fromId, c.toId]))
      expect(es.items.length, t.id).toBeGreaterThan(0)
      expect(es.assets, t.id).toEqual([])
    }
  })

  it('no template draws one card over another', () => {
    for (const t of Templates.all()) {
      const archive = Templates.archive(t.id, 'es')
      for (const b of archive.boards) {
        const frames = [...Geometry.frames(archive.items.filter((i) => i.boardId === b.id)).entries()]
        for (let i = 0; i < frames.length; i++) {
          for (let j = i + 1; j < frames.length; j++) {
            expect(overlaps(frames[i][1], frames[j][1]), `${t.id}: ${frames[i][0]} over ${frames[j][0]}`).toBe(false)
          }
        }
      }
    }
  })

  it('search ignores case and accents and reads both languages', () => {
    expect(Templates.search('').length).toBe(Templates.all().length)
    expect(Templates.search('RETRO').map((t) => t.category)).toContain('retros')
    expect(Templates.search('planificacion sprint').map((t) => t.id)).toEqual(['sprint-planning'])
    expect(Templates.search('mind map').map((t) => t.id)).toEqual(['mind-map'])
    expect(Templates.search('arbol').map((t) => t.id)).toEqual(['problem-tree'])
    expect(Templates.search('no existe tal cosa')).toEqual([])
    expect(Templates.featured().length).toBeGreaterThanOrEqual(5)
  })

  it('a preview places every card inside the unit square', () => {
    for (const t of Templates.all()) {
      const p = Templates.preview(t.id)
      expect(p.aspect, t.id).toBeGreaterThan(0)
      expect(p.shapes.length, t.id).toBeGreaterThan(0)
      for (const s of p.shapes) {
        expect(s.x, t.id).toBeGreaterThanOrEqual(-1e-9)
        expect(s.y, t.id).toBeGreaterThanOrEqual(-1e-9)
        expect(s.x + s.w, t.id).toBeLessThanOrEqual(1 + 1e-9)
        expect(s.y + s.h, t.id).toBeLessThanOrEqual(1 + 1e-9)
      }
    }
    expect(Templates.preview('retro-4ls').shapes.filter((s) => s.kind === 'column').length).toBe(4)
  })

  it('a template on a new board: the board, its cards and one undo', () => {
    const { store } = lib()
    const write = store.write(USER, (w) => useTemplate(w, 'retro-4ls', 'en', { type: 'new' }))
    const use = write.value
    expect(use.createdBoard).toBe(true)
    expect(store.board(use.boardId)?.title).toBe('4 Ls')
    const items = store.items(use.boardId)
    expect(items.filter((i) => i.kind === 'column').map((i) => i.content.title)).toEqual(['Liked', 'Learned', 'Lacked', 'Longed for'])
    expect(items.filter((i) => i.parentItemId != null).length).toBe(7)
    expect(items.every((i) => i.updatedBy === USER)).toBe(true)
    store.write(USER, (w) => undoBatch(w, write.batch!.id))
    expect(store.board(use.boardId)).toBeNull()
    expect(store.integrityCheck()).toBe('ok')
    store.close()
  })

  it('a new board can take another title, and a bad title is refused', () => {
    const { store } = lib()
    const use = store.write(USER, (w) => useTemplate(w, 'kanban', 'es', { type: 'new', title: '  Mudanza ' })).value
    expect(store.board(use.boardId)?.title).toBe('Mudanza')
    expect(() => store.write(USER, (w) => useTemplate(w, 'kanban', 'es', { type: 'new', title: 'a/b' }))).toThrow(LienzoError)
    expect(store.boards().length).toBe(1)
    store.close()
  })

  it('a template on a board with cards lands below them, moves nothing and is undone whole', () => {
    const { store, board } = lib()
    const b = board('Equipo')
    const mine = [
      store.write(USER, (w) => addNote(w, b.id, 'Mía', null, null, { type: 'at', x: 500, y: -40 })).value,
      store.write(USER, (w) => addNote(w, b.id, 'Otra', null, null, { type: 'at', x: 120, y: 300 })).value,
    ]
    const before = store.items(b.id).map((i) => [i.id, i.x, i.y, i.z, i.version])
    const write = store.write(USER, (w) => useTemplate(w, 'retro-start-stop-continue', 'es', { type: 'board', boardId: b.id }))
    expect(write.value.createdBoard).toBe(false)
    expect(write.value.boardId).toBe(b.id)
    expect(store.boards().length).toBe(1)
    const after = store.items(b.id)
    expect(after.filter((i) => mine.some((m) => m.id === i.id)).map((i) => [i.id, i.x, i.y, i.z, i.version])).toEqual(before)
    const frames = Geometry.frames(after)
    const old = Rect.boundingBox(mine.map((m) => frames.get(m.id)!))!
    const added = Rect.boundingBox(after.filter((i) => !mine.some((m) => m.id === i.id) && i.parentItemId == null).map((i) => frames.get(i.id)!))!
    expect(added.x).toBe(old.x)
    expect(added.y).toBe(Rect.maxY(old) + 80)
    expect(after.filter((i) => i.kind === 'column').map((i) => i.content.title)).toEqual(['Empezar', 'Parar', 'Seguir'])
    const topMine = Math.max(...mine.map((m) => m.z))
    expect(after.filter((i) => !mine.some((m) => m.id === i.id)).every((i) => i.z > topMine)).toBe(true)
    store.write(USER, (w) => undoBatch(w, write.batch!.id))
    expect(store.items(b.id).map((i) => i.id).sort()).toEqual(mine.map((m) => m.id).sort())
    store.close()
  })

  it('on an empty board the template starts at the origin, and twice on a board never overlaps', () => {
    const { store, board } = lib()
    const b = board('Vacío')
    store.write(USER, (w) => useTemplate(w, 'mind-map', 'es', { type: 'board', boardId: b.id }))
    const first = Rect.boundingBox([...Geometry.frames(store.items(b.id)).values()])!
    expect([first.x, first.y]).toEqual([0, 0])
    expect(store.connections(b.id).length).toBe(12)
    const ids = new Set(store.items(b.id).map((i) => i.id))
    store.write(USER, (w) => useTemplate(w, 'mind-map', 'es', { type: 'board', boardId: b.id }))
    const frames = Geometry.frames(store.items(b.id))
    const second = Rect.boundingBox([...frames.entries()].filter(([id]) => !ids.has(id)).map(([, r]) => r))!
    expect(overlaps(first, second)).toBe(false)
    expect(store.connections(b.id).length).toBe(24)
    store.close()
  })

  it('sub-boards of a template hang from the board it was put on', () => {
    const { store, board } = lib()
    const b = board('2027')
    const use = store.write(USER, (w) => useTemplate(w, 'semester-hub', 'es', { type: 'board', boardId: b.id })).value
    const children = store.boards().filter((x) => x.parentId === b.id)
    expect(children.map((c) => c.title).sort()).toEqual(['Materia 1', 'Materia 2', 'Materia 3', 'Materia 4'])
    const cards = store.items(b.id).filter((i) => i.kind === 'board')
    expect(cards.map((c) => c.content.linkedBoardId).sort()).toEqual(children.map((c) => c.id).sort())
    expect(store.items(children[0].id).filter((i) => i.kind === 'column').length).toBe(4)
    expect(use.result.boardCount).toBe(4)
    store.close()
  })

  it('agents respect the permission of the board, and unknown ids are refused', () => {
    const { store, board } = lib()
    const b = board('Cerrado')
    store.write(USER, (w) => setPermission(w, b.id, 'readonly'))
    const code = (body: () => unknown): string => {
      try {
        body()
      } catch (e) {
        return (e as LienzoError).code
      }
      return 'none'
    }
    expect(code(() => store.write('agent:test', (w) => useTemplate(w, 'kanban', 'es', { type: 'board', boardId: b.id })))).toBe('readonly')
    expect(store.items(b.id)).toEqual([])
    expect(code(() => store.write(USER, (w) => useTemplate(w, 'nope', 'es', { type: 'new' })))).toBe('not_found')
    expect(code(() => store.write(USER, (w) => useTemplate(w, 'kanban', 'es', { type: 'board', boardId: 'zzzzzzzzzz' })))).toBe('not_found')
    store.close()
  })
})
