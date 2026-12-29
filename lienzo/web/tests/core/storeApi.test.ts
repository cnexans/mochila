// Smoke tests of the parts of the store API the conformance corpus does not reach: change subscription, the
// database file round trip, `.lienzo` export/import between libraries, the trash and base64.
import { beforeAll, describe, expect, it } from 'vitest'
import {
  Base64Text, ChangeCursor, LienzoStore, SqliteDatabase, addNote, connect, createBoard, decodeArchive, deleteEntities,
  exportBoard, importArchive, loadSqlite, observeChanges, restoreTrash, trashList, undoBatch, writeArchive, exportArchive,
} from '../../src/core'
import type { Change, WriteNotice } from '../../src/core'
import { corpusPath, readBytes } from '../conformance/support'

describe('store API', () => {
  beforeAll(async () => {
    await loadSqlite()
  })

  it('notifies subscribers after committed writes only', () => {
    const store = new LienzoStore()
    const notices: WriteNotice[] = []
    const pages: Change[][] = []
    const stop = store.subscribe((n) => notices.push(n))
    const stopChanges = observeChanges(store, {}, (c) => pages.push(c))
    const board = store.write('user', 'new board', (w) => createBoard(w, 'Ideas', null)).value.board
    expect(notices.length).toBe(1)
    expect(notices[0].boardIds).toContain(board.id)
    expect(pages.length).toBe(1)
    expect(() => store.write('user', (w) => addNote(w, 'nope', 'x'))).toThrow()
    store.write('user', () => null)
    expect(notices.length).toBe(1)
    stop()
    stopChanges()
    store.write('user', (w) => addNote(w, board.id, 'hola'))
    expect(notices.length).toBe(1)
    expect(pages.length).toBe(1)
    const cursor = new ChangeCursor(store, 0, board.id)
    expect(cursor.drain().length).toBe(2)
    expect(cursor.drain().length).toBe(0)
    store.close()
  })

  it('undoes a batch and round-trips the database file', () => {
    const store = new LienzoStore()
    const board = store.write('user', (w) => createBoard(w, 'Tablero', null)).value.board
    const added = store.write('user', 'nota', (w) => addNote(w, board.id, 'uno'))
    expect(store.items(board.id).length).toBe(1)
    const report = store.write('user', (w) => undoBatch(w, added.batch!.id)).value
    expect(report.status).toBe('undone')
    expect(store.items(board.id).length).toBe(0)
    const reopened = new LienzoStore(new SqliteDatabase(store.db.exportBytes()))
    expect(reopened.boards().map((b) => b.title)).toEqual(['Tablero'])
    expect(reopened.integrityCheck()).toBe('ok')
    reopened.close()
    store.close()
  })

  it('exports a .lienzo file with assets and imports it into another library', () => {
    const store = new LienzoStore()
    const board = store.write('user', (w) => createBoard(w, 'Origen', null)).value.board
    const asset = store.importAsset(readBytes(corpusPath('assets', 'pixel.png')), 'pixel.png', null, true)
    store.write('user', (w) => {
      const a = addNote(w, board.id, 'a')
      const b = addNote(w, board.id, 'b')
      connect(w, a.id, b.id, 'va')
      return null
    })
    store.write('user', (w) => w.store && null)
    const bytes = exportBoard(store, board.id, 'lienzo', true)
    const light = exportArchive(store, board.id, true, false)
    expect(decodeArchive(writeArchive(store, light)).items.length).toBe(2)
    const other = new LienzoStore()
    const result = other.write('user', 'import', (w) => importArchive(w, decodeArchive(bytes), null)).value
    expect(result.itemCount).toBe(2)
    expect(result.connectionCount).toBe(1)
    expect(other.items(result.rootBoardId).map((i) => i.content.text).sort()).toEqual(['a', 'b'])
    expect(new TextDecoder().decode(exportBoard(other, result.rootBoardId, 'md'))).toContain('# Origen')
    expect(asset.mime).toBe('image/png')
    other.close()
    store.close()
  })

  it('restores deleted cards from the trash', () => {
    const store = new LienzoStore()
    const board = store.write('user', (w) => createBoard(w, 'T', null)).value.board
    const note = store.write('user', (w) => addNote(w, board.id, 'recuperable')).value
    store.write('user', (w) => deleteEntities(w, [note.id]))
    expect(store.item(note.id)).toBeNull()
    const entries = trashList(store)
    expect(entries.map((e) => e.title)).toEqual(['recuperable'])
    store.write('user', (w) => restoreTrash(w, entries[0].id))
    expect(store.item(note.id)?.content.text).toBe('recuperable')
    expect(trashList(store)).toEqual([])
    store.close()
  })

  it('encodes and decodes canonical base64', () => {
    for (let n = 0; n < 70; n++) {
      const data = new Uint8Array(n).map((_, i) => (i * 37 + n) & 255)
      const text = Base64Text.encode(data)
      expect(text).toBe(Buffer.from(data).toString('base64'))
      expect(Array.from(Base64Text.decode(text)!)).toEqual(Array.from(data))
    }
    expect(Base64Text.decode('QQ')).toBeNull()
    expect(Base64Text.decode('Q===')).toBeNull()
    expect(Base64Text.decode('QUJD\n')).toBeNull()
  })
})
