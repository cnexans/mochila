// The library tree of the sidebar and of «Mover a…» (src/app/ui/libraryTree.ts): folders and boards together.
import { beforeAll, describe, expect, it } from 'vitest'
import { LienzoStore, addNote, createBoard, createFolder, loadSqlite } from '../../src/core'
import {
  buildLibraryTree, checkLibraryMove, containerOf, cycleMessage, folderDeletionCounts, folderDeletionText, libraryAncestors,
  libraryDescendants, moveDestinations, visibleLibraryRows,
} from '../../src/app/ui/libraryTree'

// Investigación/            (folder)
//   Papers/                 (folder)
//     Lecturas              (board)
//       Notas               (sub-board)
//   Zeta                    (board in Investigación)
// Archivo/                  (folder, empty)
// Alfa                      (board at the root)
function library() {
  const store = new LienzoStore()
  store.postsNotifications = false
  const folder = (title: string, parent: string | null = null) => store.write('user', (w) => createFolder(w, title, parent)).value
  const board = (title: string, parent: string | null, folderId: string | null = null) =>
    store.write('user', (w) => createBoard(w, title, parent, undefined, 'free', null, folderId)).value.board
  const inv = folder('Investigación')
  const papers = folder('Papers', inv.id)
  const archive = folder('Archivo')
  const lecturas = board('Lecturas', null, papers.id)
  const notas = board('Notas', lecturas.id)
  const zeta = board('Zeta', null, inv.id)
  const alfa = board('Alfa', null)
  const tree = () => buildLibraryTree(store.folderList(), store.boardList())
  return { store, inv, papers, archive, lecturas, notas, zeta, alfa, tree }
}

describe('library tree', () => {
  beforeAll(async () => {
    await loadSqlite()
  })

  it('puts folders first, then boards, each by title, in every container', () => {
    const l = library()
    const tree = l.tree()
    expect(tree.map((n) => [n.kind, n.title])).toEqual([['folder', 'Archivo'], ['folder', 'Investigación'], ['board', 'Alfa']])
    const inv = tree[1]
    expect(inv.children.map((n) => [n.kind, n.title])).toEqual([['folder', 'Papers'], ['board', 'Zeta']])
    expect(inv.children[0].children.map((n) => n.title)).toEqual(['Lecturas'])
    expect(inv.children[0].children[0].children.map((n) => n.title)).toEqual(['Notas'])
    l.store.close()
  })

  it('lists the visible rows for the expanded nodes', () => {
    const l = library()
    const tree = l.tree()
    expect(visibleLibraryRows(tree, new Set()).map((r) => r.node.title)).toEqual(['Archivo', 'Investigación', 'Alfa'])
    const rows = visibleLibraryRows(tree, new Set([l.inv.id, l.papers.id]))
    expect(rows.map((r) => [r.node.title, r.depth, r.hasChildren, r.expanded, r.parentId])).toEqual([
      ['Archivo', 0, false, false, null],
      ['Investigación', 0, true, true, null],
      ['Papers', 1, true, true, l.inv.id],
      ['Lecturas', 2, true, false, l.papers.id],
      ['Zeta', 1, false, false, l.inv.id],
      ['Alfa', 0, false, false, null],
    ])
    expect(visibleLibraryRows(tree, null).map((r) => r.node.title)).toEqual(['Archivo', 'Investigación', 'Papers', 'Lecturas', 'Notas', 'Zeta', 'Alfa'])
    expect(libraryAncestors(tree, l.notas.id)).toEqual([l.inv.id, l.papers.id, l.lecturas.id])
    expect(libraryAncestors(tree, l.alfa.id)).toEqual([])
    expect([...libraryDescendants(tree, l.inv.id)].sort()).toEqual([l.papers.id, l.lecturas.id, l.notas.id, l.zeta.id].sort())
    l.store.close()
  })

  it('shows a board whose folder is gone, and a folder whose parent is gone, at the root', () => {
    const l = library()
    const folders = l.store.folderList().filter((f) => f.folder.id !== l.inv.id)
    const tree = buildLibraryTree(folders, l.store.boardList())
    expect(tree.map((n) => n.title)).toEqual(['Archivo', 'Papers', 'Alfa', 'Zeta'])
    l.store.close()
  })

  it('disables the item, what is inside it, and boards for a folder in «Mover a…»', () => {
    const l = library()
    const tree = l.tree()
    const disabled = (rows: ReturnType<typeof moveDestinations>) => rows.filter((r) => r.disabled).map((r) => r.title)
    const forBoard = moveDestinations(tree, { kind: 'board', id: l.lecturas.id })
    expect(forBoard[0]).toEqual({ kind: 'root', id: null, title: 'Biblioteca (raíz)', depth: 0, disabled: false })
    expect(forBoard.map((r) => [r.title, r.depth])).toEqual([
      ['Biblioteca (raíz)', 0], ['Archivo', 1], ['Investigación', 1], ['Papers', 2], ['Lecturas', 3], ['Notas', 4], ['Zeta', 2], ['Alfa', 1],
    ])
    expect(disabled(forBoard)).toEqual(['Lecturas', 'Notas'])
    const forFolder = moveDestinations(tree, { kind: 'folder', id: l.papers.id })
    expect(disabled(forFolder)).toEqual(['Papers', 'Lecturas', 'Notas', 'Zeta', 'Alfa'])
    l.store.close()
  })

  it('checks moves: same place, cycles, folders into boards', () => {
    const l = library()
    const tree = l.tree()
    const board = (id: string) => ({ kind: 'board' as const, id })
    const folder = (id: string) => ({ kind: 'folder' as const, id })
    expect(containerOf(tree, l.lecturas.id)).toEqual(folder(l.papers.id))
    expect(containerOf(tree, l.notas.id)).toEqual(board(l.lecturas.id))
    expect(containerOf(tree, l.alfa.id)).toBeNull()
    expect(checkLibraryMove(tree, board(l.lecturas.id), folder(l.papers.id))).toBe('same')
    expect(checkLibraryMove(tree, board(l.alfa.id), null)).toBe('same')
    expect(checkLibraryMove(tree, board(l.lecturas.id), null)).toBe('ok')
    expect(checkLibraryMove(tree, board(l.lecturas.id), board(l.alfa.id))).toBe('ok')
    expect(checkLibraryMove(tree, board(l.lecturas.id), board(l.notas.id))).toBe('cycle')
    expect(checkLibraryMove(tree, board(l.lecturas.id), board(l.lecturas.id))).toBe('cycle')
    expect(checkLibraryMove(tree, folder(l.inv.id), folder(l.papers.id))).toBe('cycle')
    expect(checkLibraryMove(tree, folder(l.inv.id), folder(l.archive.id))).toBe('ok')
    expect(checkLibraryMove(tree, folder(l.archive.id), board(l.alfa.id))).toBe('invalid')
    expect(checkLibraryMove(tree, folder(l.papers.id), null)).toBe('ok')
    expect(cycleMessage('Papers')).toBe('No se puede mover «Papers» dentro de sí mismo')
    l.store.close()
  })

  it('counts and words what deleting a folder removes', () => {
    const l = library()
    l.store.write('user', (w) => {
      addNote(w, l.lecturas.id, 'uno')
      addNote(w, l.zeta.id, 'dos')
    })
    // Lecturas holds a note and the board card of Notas.
    expect(folderDeletionCounts(l.store, l.inv.id)).toEqual({ folders: 2, boards: 3, cards: 3 })
    expect(folderDeletionCounts(l.store, l.archive.id)).toEqual({ folders: 1, boards: 0, cards: 0 })
    expect(folderDeletionText({ folders: 2, boards: 3, cards: 12 })).toBe('Se eliminarán 2 carpetas, 3 tableros y 12 tarjetas')
    expect(folderDeletionText({ folders: 1, boards: 1, cards: 0 })).toBe('Se eliminarán 1 carpeta y 1 tablero')
    expect(folderDeletionText({ folders: 1, boards: 0, cards: 0 })).toBe('Se eliminará 1 carpeta')
    l.store.close()
  })
})
