// Folders (schema v4): organization-only containers of boards and folders, and moving boards between the root,
// folders and boards (docs/SPEC.md «Folders»). Mirrors Tests/LienzoCoreTests/FolderTests.swift.
import { beforeAll, describe, expect, it } from 'vitest'
import {
  LienzoError, LienzoStore, SqliteDatabase, addNote, changes, createBoard, createFolder, deleteBoard, deleteFolder,
  exportArchive, importArchive, loadSqlite, moveBoard, moveBoardTo, moveFolder, renameBoard, renameFolder, restoreTrash,
  setPermission, trashEntryForEntity, trashList, undoBatch,
} from '../../src/core'
import type { Board, BoardDestination, Folder, LienzoErrorCode } from '../../src/core'

const USER = 'user'
const AGENT = 'agent:test'

function expectError(code: LienzoErrorCode, body: () => unknown): void {
  try {
    body()
  } catch (e) {
    expect(e).toBeInstanceOf(LienzoError)
    expect((e as LienzoError).code).toBe(code)
    return
  }
  throw new Error(`expected a ${code} error`)
}

function lib() {
  const store = new LienzoStore()
  store.postsNotifications = false
  const folder = (title: string, parent: string | null = null, actor = USER): Folder =>
    store.write(actor, (w) => createFolder(w, title, parent)).value
  const board = (title: string, parent: string | null = null): Board => store.write(USER, (w) => createBoard(w, title, parent)).value.board
  const boardIn = (title: string, folderId: string): Board =>
    store.write(USER, (w) => createBoard(w, title, null, undefined, 'free', null, folderId)).value.board
  const move = (id: string, destination: BoardDestination, actor = USER): Board =>
    store.write(actor, (w) => moveBoardTo(w, id, destination)).value
  const boardCards = (boardId: string) => store.items(boardId).filter((i) => i.kind === 'board')
  return { store, folder, board, boardIn, move, boardCards }
}

describe('folders', () => {
  beforeAll(async () => {
    await loadSqlite()
  })

  it('a version 3 library migrates keeping its boards', () => {
    const { store, board } = lib()
    const b = board('Antes')
    store.db.exec('DROP TABLE folders; DROP INDEX boards_folder; ALTER TABLE boards DROP COLUMN folder_id; PRAGMA user_version = 3;')
    const bytes = store.db.exportBytes()
    store.close()
    const reopened = new LienzoStore(new SqliteDatabase(bytes))
    reopened.postsNotifications = false
    expect(reopened.db.scalarInt('PRAGMA user_version')).toBe(4)
    expect(reopened.board(b.id)?.title).toBe('Antes')
    expect(reopened.board(b.id)?.folderId).toBeNull()
    const f = reopened.write(USER, (w) => createFolder(w, 'Nueva')).value
    expect(reopened.write(USER, (w) => moveBoardTo(w, b.id, { type: 'folder', folderId: f.id })).value.folderId).toBe(f.id)
    expect(reopened.integrityCheck()).toBe('ok')
    reopened.close()
  })

  it('creates, renames and lists folders in tree order', () => {
    const { store, folder } = lib()
    const research = folder('Investigación')
    const papers = folder('Papers', research.id)
    folder('Archivo')
    const b = store.write(USER, (w) => createBoard(w, 'Lecturas', null, undefined, 'free', null, papers.id)).value
    expect(b.card).toBeNull()
    expect(b.board.folderId).toBe(papers.id)
    store.write(USER, (w) => renameFolder(w, papers.id, 'Artículos'))
    const list = store.folderList()
    expect(list.map((e) => e.path)).toEqual(['/Archivo', '/Investigación', '/Investigación/Artículos'])
    expect(list.map((e) => e.depth)).toEqual([0, 0, 1])
    expect(list.find((e) => e.folder.id === research.id)?.folderCount).toBe(1)
    expect(list.find((e) => e.folder.id === papers.id)?.boardCount).toBe(1)
    expect(store.boardsInFolder(papers.id).map((x) => x.id)).toEqual([b.board.id])
    expect(store.boardsInFolder(null).map((x) => x.id)).toEqual([])
    // Folders are not part of board paths.
    expect(store.path(b.board.id)).toBe('/Lecturas')
    expectError('invalid', () => folder('a/b'))
    expectError('invalid', () => folder('  '))
    expectError('not_found', () => folder('x', 'nope222222'))
  })

  it('records folder changes without a board', () => {
    const { store, folder } = lib()
    const f = folder('Carpeta')
    const change = changes(store, 0).at(-1)!
    expect(change.entity).toBe('folder')
    expect(change.entityId).toBe(f.id)
    expect(change.boardId).toBeNull()
    expect(change.op).toBe('create')
  })

  it('resolves a folder by path, id, prefix and title', () => {
    const { store, folder } = lib()
    const a = folder('Investigación')
    const b = folder('Papers', a.id)
    folder('Papers')
    expect(store.resolveFolder('/investigación/papers').id).toBe(b.id)
    expect(store.resolveFolder(b.id).id).toBe(b.id)
    expect(store.resolveFolder(b.id.substring(0, 6)).id).toBe(b.id)
    expect(store.resolveFolder('Investigación').id).toBe(a.id)
    expectError('ambiguous', () => store.resolveFolder('Papers'))
    expectError('not_found', () => store.resolveFolder('/Nada'))
    expectError('invalid', () => store.resolveFolder('/'))
    expect(store.resolveFolderParent('/')).toBeNull()
  })

  it('rejects moving a folder into itself or a folder inside it', () => {
    const { store, folder } = lib()
    const a = folder('A')
    const b = folder('B', a.id)
    const c = folder('C', b.id)
    expectError('cycle', () => store.write(USER, (w) => moveFolder(w, a.id, a.id)))
    expectError('cycle', () => store.write(USER, (w) => moveFolder(w, a.id, c.id)))
    store.write(USER, (w) => moveFolder(w, c.id, null))
    expect(store.folder(c.id)?.parentId).toBeNull()
    store.write(USER, (w) => moveFolder(w, a.id, c.id))
    expect(store.folderPath(b.id)).toBe('/C/A/B')
  })

  it('moves a board between the root, a folder and a board', () => {
    const { store, folder, board, move, boardCards } = lib()
    const f = folder('Proyectos')
    const parent = board('Padre')
    const child = board('Hijo', parent.id)
    expect(boardCards(parent.id).length).toBe(1)

    const inFolder = move(child.id, { type: 'folder', folderId: f.id })
    expect(inFolder.parentId).toBeNull()
    expect(inFolder.folderId).toBe(f.id)
    expect(boardCards(parent.id).length).toBe(0)
    expect(store.path(child.id)).toBe('/Hijo')

    const inBoard = move(child.id, { type: 'board', boardId: parent.id })
    expect(inBoard.parentId).toBe(parent.id)
    expect(inBoard.folderId).toBeNull()
    expect(boardCards(parent.id).length).toBe(1)

    move(child.id, { type: 'folder', folderId: f.id })
    const atRoot = move(child.id, { type: 'root' })
    expect(atRoot.parentId).toBeNull()
    expect(atRoot.folderId).toBeNull()

    const grandchild = board('Nieto', child.id)
    expectError('cycle', () => move(child.id, { type: 'board', boardId: grandchild.id }))
    expectError('not_found', () => move(child.id, { type: 'folder', folderId: 'nope222222' }))
    expect(store.integrityCheck()).toBe('ok')
  })

  it('does not put the board card a move removes in the trash', () => {
    const { store, folder, board, move } = lib()
    const f = folder('F')
    const parent = board('Padre')
    const child = board('Hijo', parent.id)
    move(child.id, { type: 'folder', folderId: f.id })
    expect(trashList(store)).toEqual([])
    move(child.id, { type: 'board', boardId: parent.id })
    move(child.id, { type: 'root' })
    expect(trashList(store)).toEqual([])
    move(child.id, { type: 'board', boardId: parent.id })
    store.write(USER, (w) => deleteBoard(w, child.id))
    expect(trashList(store).map((e) => e.entity)).toEqual(['board'])
  })

  it('moveBoard to no parent keeps the folder of a top-level board', () => {
    const { store, folder, boardIn } = lib()
    const f = folder('F')
    const b = boardIn('B', f.id)
    const before = store.latestSeq()
    const same = store.write(USER, (w) => moveBoard(w, b.id, null)).value
    expect(same.folderId).toBe(f.id)
    expect(store.latestSeq()).toBe(before)
    expectError('invalid', () => store.write(USER, (w) => createBoard(w, 'X', b.id, undefined, 'free', null, f.id)))
  })

  it('keeps wiki links resolving when a board moves into a folder', () => {
    const { store, folder, board, move } = lib()
    const f = folder('F')
    const parent = board('Padre')
    const child = board('Hijo', parent.id)
    const other = board('Otro')
    const n = store.write(USER, (w) => addNote(w, other.id, 'ver [[/Padre/Hijo]]')).value
    move(child.id, { type: 'folder', folderId: f.id })
    const text = store.item(n.id)?.content.text ?? ''
    expect(text).not.toContain('/Padre/Hijo')
    expect(store.outgoingLinksFromItem(n.id).filter((l) => l.kind === 'wiki').map((l) => l.targetBoardId)).toEqual([child.id])
  })

  it('deletes a folder with everything inside and one undo brings it back', () => {
    const { store, folder, board, boardIn } = lib()
    const top = folder('Top')
    const sub = folder('Sub', top.id)
    const a = boardIn('A', top.id)
    const b = boardIn('B', sub.id)
    const child = board('Hijo', b.id)
    store.write(USER, (w) => addNote(w, child.id, 'nota'))
    const outside = board('Fuera')
    const result = store.write(USER, (w) => deleteFolder(w, top.id))
    expect(new Set(result.value.folders)).toEqual(new Set([top.id, sub.id]))
    expect(new Set(result.value.boards)).toEqual(new Set([a.id, b.id, child.id]))
    expect(result.value.items.length).toBe(2)
    expect(store.folder(top.id)).toBeNull()
    expect(store.board(child.id)).toBeNull()
    expect(store.board(outside.id)).not.toBeNull()

    const report = store.write(USER, (w) => undoBatch(w, result.batch!.id)).value
    expect(report.conflicts).toEqual([])
    expect(store.folder(sub.id)?.parentId).toBe(top.id)
    expect(store.board(b.id)?.folderId).toBe(sub.id)
    expect(store.board(child.id)?.parentId).toBe(b.id)
    expect(store.items(child.id).length).toBe(1)
    expect(store.integrityCheck()).toBe('ok')
  })

  it('keeps a deleted folder as one trash entry and restores its contents', () => {
    const { store, folder, board, boardIn } = lib()
    const parent = folder('Padre')
    const f = folder('Carpeta', parent.id)
    const b = boardIn('Tablero', f.id)
    const child = board('Hijo', b.id)
    store.write(USER, (w) => deleteFolder(w, f.id))
    const entries = trashList(store)
    expect(entries.length).toBe(1)
    const entry = entries[0]
    expect(entry.entity).toBe('folder')
    expect(entry.entityId).toBe(f.id)
    expect(entry.parentId).toBe(parent.id)
    expect(entry.title).toBe('Carpeta')

    store.write(USER, (w) => restoreTrash(w, entry.id))
    expect(store.folder(f.id)?.parentId).toBe(parent.id)
    expect(store.board(b.id)?.folderId).toBe(f.id)
    expect(store.board(child.id)?.parentId).toBe(b.id)
    expect(store.items(b.id).filter((i) => i.kind === 'board').length).toBe(1)
    expect(trashList(store)).toEqual([])
  })

  it('restores a folder whose parent is gone at the root', () => {
    const { store, folder } = lib()
    const parent = folder('Padre')
    const f = folder('Carpeta', parent.id)
    store.write(USER, (w) => deleteFolder(w, f.id))
    store.write(USER, (w) => deleteFolder(w, parent.id))
    const entry = trashEntryForEntity(store, f.id)!
    store.write(USER, (w) => restoreTrash(w, entry.id))
    expect(store.folder(f.id)).not.toBeNull()
    expect(store.folder(f.id)?.parentId).toBeNull()
  })

  it('restores a board into its folder, or at the root when the folder is gone', () => {
    const { store, folder, boardIn } = lib()
    const f = folder('F')
    const b = boardIn('B', f.id)
    store.write(USER, (w) => deleteBoard(w, b.id))
    store.write(USER, (w) => restoreTrash(w, trashEntryForEntity(store, b.id)!.id))
    expect(store.board(b.id)?.folderId).toBe(f.id)

    store.write(USER, (w) => deleteBoard(w, b.id))
    store.write(USER, (w) => deleteFolder(w, f.id))
    store.write(USER, (w) => restoreTrash(w, trashEntryForEntity(store, b.id)!.id))
    expect(store.board(b.id)).not.toBeNull()
    expect(store.board(b.id)?.folderId).toBeNull()
  })

  it('keeps a folder that got boards later when its creation is undone', () => {
    const { store, boardIn } = lib()
    const created = store.write(USER, (w) => createFolder(w, 'F'))
    boardIn('B', created.value.id)
    const report = store.write(USER, (w) => undoBatch(w, created.batch!.id)).value
    expect(report.conflicts.map((c) => c.entityId)).toEqual([created.value.id])
    expect(store.folder(created.value.id)).not.toBeNull()
  })

  it('leaves the board at the root when undoing a move whose old folder is gone', () => {
    const { store, folder, boardIn } = lib()
    const f1 = folder('Uno')
    const f2 = folder('Dos')
    const b = boardIn('B', f1.id)
    const moved = store.write(USER, (w) => moveBoardTo(w, b.id, { type: 'folder', folderId: f2.id }))
    store.write(USER, (w) => deleteFolder(w, f1.id))
    store.write(USER, (w) => undoBatch(w, moved.batch!.id))
    expect(store.board(b.id)).not.toBeNull()
    expect(store.board(b.id)?.folderId).toBeNull()
  })

  it('makes agents follow the board permission inside a folder', () => {
    const { store, folder, boardIn, move } = lib()
    const f = folder('F', null, AGENT)
    const b = boardIn('B', f.id)
    store.write(USER, (w) => setPermission(w, b.id, 'readonly'))
    expectError('readonly', () => store.write(AGENT, (w) => deleteFolder(w, f.id)))
    expect(store.folder(f.id)).not.toBeNull()
    expectError('readonly', () => move(b.id, { type: 'root' }, AGENT))
    store.write(AGENT, (w) => renameFolder(w, f.id, 'G'))
    expect(store.folder(f.id)?.title).toBe('G')
  })

  it('never carries the folder in archives', () => {
    const { store, folder, boardIn } = lib()
    const f = folder('F')
    const b = boardIn('B', f.id)
    const archive = exportArchive(store, b.id)
    expect(archive.boards[0].folderId).toBeNull()
    const crafted = { ...archive, boards: archive.boards.map((x) => ({ ...x, folderId: f.id })) }
    const imported = store.write(USER, (w) => importArchive(w, crafted, null)).value
    expect(store.board(imported.rootBoardId)?.folderId).toBeNull()
  })

  it('marks no board dirty for sync when only the folder changes', () => {
    const { store, folder, board, move } = lib()
    const f = folder('F')
    const b = board('B')
    store.db.run('UPDATE sync_tracking SET enabled = 1 WHERE id = 1')
    store.db.run('DELETE FROM sync_dirty')
    move(b.id, { type: 'folder', folderId: f.id })
    expect(store.db.scalarInt('SELECT COUNT(*) FROM sync_dirty')).toBe(0)
    store.write(USER, (w) => renameBoard(w, b.id, 'C'))
    expect(store.db.scalarInt('SELECT COUNT(*) FROM sync_dirty')).toBe(1)
  })
})
