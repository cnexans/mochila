// End-to-end behavior of the web app in Chromium: editing, persistence, files in and out.
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import { afterAll, beforeAll, describe, expect, it } from 'vitest'
import type { BrowserContext, Page } from 'playwright'
import { LienzoStore, MemoryAssetFiles, decodeArchive, importArchive, loadSqlite } from '../src/core'
import { corpusPath } from '../tests/conformance/support'
import type { Harness } from './harness'
import { addElements, addNote, cardIds, center, connections, drag, items, newBoard, saved, startHarness } from './harness'

let h: Harness
let context: BrowserContext
let page: Page

beforeAll(async () => {
  h = await startHarness()
  await loadSqlite()
})
afterAll(async () => { await h.close() })

async function fresh(): Promise<void> {
  await context?.close()
  context = await h.newContext()
  page = await h.open(context)
}

const model = <T>(fn: string): Promise<T> => page.evaluate(`(() => { const { app, store } = window.lienzo; return (${fn})(app, store) })()`) as Promise<T>

describe('editing', () => {
  it('starts empty, creates a board and notes, and keeps them after a reload', async () => {
    await fresh()
    await expect(page.getByTestId('welcome').isVisible()).resolves.toBe(true)
    await newBoard(page)
    await page.keyboard.press('Escape')
    const id = await addNote(page, '# Hola\n- [ ] tarea')
    expect(await page.getByTestId(`card.${id}`).innerText()).toContain('Hola')

    // Double click on the background creates a note there.
    await page.getByTestId('canvas').dblclick({ position: { x: 820, y: 520 } })
    await page.getByTestId('note.editor').fill('Segunda')
    await page.keyboard.press('Escape')
    expect((await items(page)).length).toBe(2)

    // The checklist toggles from the rendered card.
    await page.getByTestId(`card.${id}.task.1`).click()
    expect((await items(page)).find((i) => i.id === id).content.text).toBe('# Hola\n- [x] tarea')

    await saved(page)
    await page.reload()
    await page.waitForSelector('[data-testid="canvas"]')
    const after = await items(page)
    expect(after.map((i) => i.content.text).sort()).toEqual(['# Hola\n- [x] tarea', 'Segunda'])
  })

  it('moves a card by dragging and undoes / redoes it', async () => {
    await fresh()
    await newBoard(page)
    await page.keyboard.press('Escape')
    const id = await addNote(page, 'Mover')
    const before = (await items(page))[0]
    const from = await center(page, `card.${id}`)
    await drag(page, from, { x: from.x + 150, y: from.y + 90 })
    const moved = (await items(page))[0]
    expect(moved.x - before.x).toBe(150)
    expect(moved.y - before.y).toBe(90)
    await page.getByTestId('toolbar.undo').click()
    expect((await items(page))[0].x).toBe(before.x)
    await page.getByTestId('toolbar.redo').click()
    expect((await items(page))[0].x).toBe(moved.x)
  })

  it('connects two cards, labels the arrow and deletes with the keyboard', async () => {
    await fresh()
    await newBoard(page)
    await page.keyboard.press('Escape')
    const a = await addNote(page, 'Origen')
    const b = await addNote(page, 'Destino')
    await page.getByTestId(`card.${a}`).click()
    await page.getByTestId(`card.${b}`).click({ modifiers: ['Shift'] })
    await page.getByTestId('toolbar.connect').click()
    let cs = await connections(page)
    expect(cs.length).toBe(1)
    expect([cs[0].fromId, cs[0].toId]).toEqual([a, b])

    await model('(app) => app.startLabelEditing(app.doc.value.snapshot.connections[0].id)')
    await page.getByTestId('connection.labelEditor').fill('depende de')
    await page.keyboard.press('Enter')
    cs = await connections(page)
    expect(cs[0].label).toBe('depende de')
    expect(await page.getByTestId(`connection.label.${cs[0].id}`).innerText()).toBe('depende de')

    await page.getByTestId(`card.${b}`).click()
    await page.keyboard.press('Delete')
    expect(await cardIds(page)).toEqual([a])
    expect((await connections(page)).length).toBe(0)
  })

  it('drops a card into a column and takes it out again', async () => {
    await fresh()
    await newBoard(page)
    await page.keyboard.press('Escape')
    const note = await addNote(page, 'A la columna')
    await page.getByTestId('toolbar.newColumn').click()
    await page.keyboard.press('Escape')
    const column = (await items(page)).find((i) => i.kind === 'column').id
    const from = await center(page, `card.${note}`)
    const target = await center(page, `card.${column}`)
    await drag(page, from, { x: target.x, y: target.y + 20 })
    expect((await items(page)).find((i) => i.id === note).parentItemId).toBe(column)
    const inside = await center(page, `card.${note}`)
    await drag(page, inside, { x: inside.x + 420, y: inside.y + 40 })
    expect((await items(page)).find((i) => i.id === note).parentItemId ?? null).toBe(null)
  })

  it('draws notes with a look, grows them with their text and keeps the look when edited', async () => {
    await fresh()
    await newBoard(page)
    await page.keyboard.press('Escape')
    const ids = await addElements(page, [
      { element: 'diamond', text: '¿Pagado?', x: 0, y: 0 }, { element: 'database', text: 'Postgres', x: 300, y: 0 },
      { element: 'sticky', text: 'Idea', x: 600, y: 0, h: 60 },
    ])
    const height = (id: string) => model<number>(`(app) => app.displayFrame('${id}').height`)
    expect(await height(ids[0])).toBe(120)
    // A stored height is a minimum: the text is never cut.
    expect(await height(ids[2])).toBe(60)
    expect(await page.locator(`[data-testid="card.${ids[1]}"] .element-frame .detail`).count()).toBe(1)

    // The corner of a diamond is not part of it.
    const box = (await page.getByTestId(`card.${ids[0]}`).boundingBox())!
    await page.mouse.click(box.x + 4, box.y + 4)
    expect(await model<string[]>('(app) => app.selection.value')).toEqual([])
    await page.mouse.dblclick(box.x + box.width / 2, box.y + box.height / 2)
    await page.getByTestId('note.editor').fill('¿Pagado y enviado al cliente antes de que termine la semana de prueba?')
    await page.keyboard.press('Escape')
    const item = (await items(page)).find((i) => i.id === ids[0])
    expect(item.content.look).toBe('diamond')
    expect(item.content.text).toContain('enviado')
    await page.waitForFunction((id) => (window as any).lienzo.app.displayFrame(id).height > 130, ids[0])
    const text = (await page.locator(`[data-testid="card.${ids[0]}"] .element-text`).boundingBox())!
    const grown = (await page.getByTestId(`card.${ids[0]}`).boundingBox())!
    expect(text.height).toBeLessThanOrEqual(grown.height * 0.6 + 1)
  })

  it('creates elements from the panel, adds another sticky below, converts and resizes both sides', async () => {
    await fresh()
    await newBoard(page)
    await page.keyboard.press('Escape')
    const editing = () => page.waitForFunction(() => document.activeElement?.getAttribute('data-testid') === 'note.editor')
    const shots = process.env.LIENZO_SHOTS
    const shot = async (o: { path: string }) => { await page.waitForTimeout(400); await page.screenshot(o) }
    await page.getByTestId('toolbar.elements').click()
    if (shots) await shot({ path: `${shots}/panel.png` })
    await page.getByTestId('elements.search').fill('cola')
    await page.getByTestId('element.queue').click()
    // The name is selected: typing replaces it.
    await editing()
    await page.keyboard.type('Pedidos')
    await page.keyboard.press('Escape')
    expect((await items(page)).map((i) => [i.content.look, i.content.text])).toEqual([['queue', 'Pedidos']])

    // An empty shape stays; an empty text goes away.
    await page.keyboard.press('e')
    await page.getByTestId('element.text').click()
    await editing()
    await page.keyboard.press('Escape')
    expect((await items(page)).length).toBe(1)

    await page.keyboard.press('e')
    await page.getByTestId('elements.search').fill('adhesiva')
    await page.keyboard.press('Enter')
    await editing()
    await page.keyboard.type('Uno')
    await page.keyboard.press('Escape')
    const first = (await items(page)).find((i) => i.content.look === 'sticky')
    await model(`(app) => app.setColor('blue', ['${first.id}'])`)
    if (shots) await shot({ path: `${shots}/sticky.png` })
    // The place below must be free for the new one to land there.
    await model(`(app) => app.deleteItems(app.doc.value.snapshot.items.filter((i) => i.id !== '${first.id}').map((i) => i.id))`)
    await page.getByTestId(`card.${first.id}`).click()
    await page.getByTestId(`card.${first.id}.addSticky`).click()
    await editing()
    await page.keyboard.press('Escape')
    const second = (await items(page)).find((i) => i.content.look === 'sticky' && i.id !== first.id)
    expect([second.color, second.x, second.content.text]).toEqual(['blue', first.x, ''])
    expect(second.y).toBeGreaterThan(first.y)

    await page.getByTestId(`card.${first.id}`).click({ button: 'right' })
    await page.getByTestId('menu.convert').click()
    await page.getByTestId('menu.convert.systems').click()
    if (shots) await shot({ path: `${shots}/convert.png` })
    await page.getByTestId('menu.element.database').click()
    const converted = (await items(page)).find((i) => i.id === first.id)
    expect([converted.content.look, converted.content.icon ?? null, converted.content.text]).toEqual(['cylinder', 'database', 'Uno'])
    await page.getByTestId('toolbar.undo').click()
    expect((await items(page)).find((i) => i.id === first.id).content.look).toBe('sticky')

    await page.getByTestId(`card.${second.id}`).click()
    const handle = await center(page, `card.${second.id}.resize`)
    const before = await model<any>(`(app) => app.displayFrame('${second.id}')`)
    await drag(page, handle, { x: handle.x - 40, y: handle.y + 60 })
    const resized = (await items(page)).find((i) => i.id === second.id)
    expect([resized.w, resized.h]).toEqual([before.width - 40, before.height + 60])
  })

  it('scales free text from its corner and rewraps it from its left edge', async () => {
    await fresh()
    await newBoard(page)
    await page.keyboard.press('Escape')
    await model(`(app) => { app.viewport.value = { x: 40, y: 40, scale: 1 } }`)
    const [id] = await addElements(page, [{ element: 'text', text: '# Lanzamiento', x: 200, y: 100 }])
    const start = (await items(page)).find((i) => i.id === id)
    const fontOf = () => page.locator(`[data-testid="card.${id}"] .note-body`).evaluate((el) => parseFloat(getComputedStyle(el).fontSize))
    expect(await fontOf()).toBe(18)
    await page.getByTestId(`card.${id}`).click()
    const corner = await center(page, `card.${id}.resize`)
    await drag(page, corner, { x: corner.x + start.w, y: corner.y })
    const scaled = (await items(page)).find((i) => i.id === id)
    expect([scaled.w, scaled.content.fontSize]).toEqual([start.w * 2, 36])
    expect(await fontOf()).toBe(36)
    // Undone in one step.
    await page.getByTestId('toolbar.undo').click()
    expect((await items(page)).find((i) => i.id === id).content.fontSize).toBeUndefined()
    await page.getByTestId('toolbar.redo').click()

    await page.getByTestId(`card.${id}`).click()
    const bar = await center(page, `card.${id}.wrap`)
    await drag(page, bar, { x: bar.x - 100, y: bar.y + 30 })
    const wrapped = (await items(page)).find((i) => i.id === id)
    expect([wrapped.w, wrapped.x, wrapped.content.fontSize]).toEqual([scaled.w + 100, scaled.x - 100, 36])
  })

  it('navigates into a sub-board and back, and follows wiki links', async () => {
    await fresh()
    await newBoard(page)
    await page.keyboard.press('Escape')
    await page.getByTestId('toolbar.newBoard').click()
    await page.getByTestId('card.titleEditor').fill('Detalle')
    await page.keyboard.press('Enter')
    const root = await model<string>('(app) => app.currentBoardId.value')
    const card = (await items(page)).find((i) => i.kind === 'board')
    await page.getByTestId(`card.${card.id}`).dblclick()
    await page.waitForFunction((id) => (window as any).lienzo.app.currentBoardId.value !== id, root)
    expect(await page.getByTestId('breadcrumb.current').innerText()).toBe('Detalle')
    expect(page.url()).toContain('#/b/')
    await page.getByTestId('breadcrumb.parent').click()
    expect(await model<string>('(app) => app.currentBoardId.value')).toBe(root)

    const note = await addNote(page, 'ver [[Detalle]]')
    await page.locator(`[data-testid="card.${note}"] [data-wiki]`).click()
    expect(await page.getByTestId('breadcrumb.current').innerText()).toBe('Detalle')
  })

  it('pastes text and links, and finds cards with the search palette', async () => {
    await fresh()
    await newBoard(page)
    await page.keyboard.press('Escape')
    const paste = (text: string) => page.evaluate((t) => {
      const data = new DataTransfer()
      data.setData('text/plain', t)
      document.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }))
    }, text)
    await paste('una idea suelta con murciélago')
    await page.waitForFunction(() => (window as any).lienzo.app.doc.value.snapshot.items.length === 1)
    await paste('https://youtu.be/dQw4w9WgXcQ\nhttps://example.invalid/pagina')
    await page.waitForFunction(() => (window as any).lienzo.app.doc.value.snapshot.items.length === 3)
    const kinds = (await items(page)).map((i) => i.kind).sort()
    expect(kinds).toEqual(['link', 'note', 'video'])

    await page.keyboard.press('/')
    await page.getByTestId('palette.field').fill('murcielago')
    await page.waitForSelector('[data-testid="palette.result.0"]')
    expect(await page.getByTestId('palette.result.0').innerText()).toContain('murciélago')
    await page.keyboard.press('Escape')
  })

  it('zooms with the controls and fits the content', async () => {
    await fresh()
    await newBoard(page)
    await page.keyboard.press('Escape')
    await addNote(page, 'x')
    await page.getByTestId('canvas.zoomIn').click()
    expect(await page.getByTestId('canvas.zoomPercent').innerText()).toBe('125%')
    await page.getByTestId('canvas.zoomPercent').click()
    expect(await page.getByTestId('canvas.zoomPercent').innerText()).toBe('100%')
    await page.getByTestId('canvas').hover({ position: { x: 600, y: 400 } })
    await page.keyboard.down('Control')
    await page.mouse.wheel(0, -100)
    await page.keyboard.up('Control')
    expect(await model<number>('(app) => app.viewport.value.scale')).toBeGreaterThan(1)
  })
})

describe('review regressions', () => {
  it('keeps text typed in an open editor when the tab is reloaded', async () => {
    await fresh()
    await newBoard(page)
    await page.keyboard.press('Escape')
    await page.getByTestId('toolbar.newNote').click()
    await page.getByTestId('note.editor').fill('sin cerrar el editor')
    // The tab goes to the background (or is closed) while the editor is still open.
    await page.evaluate(() => {
      Object.defineProperty(document, 'visibilityState', { value: 'hidden', configurable: true })
      document.dispatchEvent(new Event('visibilitychange'))
    })
    await saved(page)
    expect(await page.getByTestId('note.editor').inputValue()).toBe('sin cerrar el editor')
    await page.reload()
    await page.waitForSelector('[data-testid="canvas"]')
    expect((await items(page)).map((i) => i.content.text)).toEqual(['sin cerrar el editor'])
  })

  it('starts with a malformed hash', async () => {
    await context?.close()
    context = await h.newContext()
    page = await h.open(context, '#%')
    expect(await page.getByTestId('welcome').isVisible()).toBe(true)
  })

  it('commits a title on Escape and keeps canvas keys away from focused buttons', async () => {
    await fresh()
    await newBoard(page)
    await page.keyboard.press('Escape')
    await page.getByTestId('toolbar.newColumn').click()
    await page.getByTestId('card.titleEditor').fill('Mi columna')
    await page.keyboard.press('Escape')
    const column = (await items(page))[0]
    expect(column.content.title).toBe('Mi columna')

    await page.getByTestId(`card.${column.id}`).click({ position: { x: 40, y: 12 } })
    await page.getByTestId('toolbar.help').focus()
    await page.keyboard.press('Backspace')
    expect((await items(page)).length).toBe(1)
    await page.keyboard.press('Enter')
    await page.waitForSelector('[role="dialog"]')

    // Pasting with a dialog open does not add cards behind it.
    await page.evaluate(() => {
      const data = new DataTransfer()
      data.setData('text/plain', 'no debería crearse')
      document.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }))
    })
    await page.waitForTimeout(200)
    expect((await items(page)).length).toBe(1)
  })

  it('undoes "Deshacer lote" with the regular undo and reaches the trash with no boards', async () => {
    await fresh()
    await newBoard(page)
    await page.keyboard.press('Escape')
    await addNote(page, 'lote')
    const batchId = await model<string>('(app) => app.undoEntries.value[app.undoEntries.value.length - 1].batchId')
    await model(`(app) => app.undoBatch(${JSON.stringify(batchId)})`)
    // The last batch is the text edit: the activity panel's "Deshacer lote" empties the note again…
    expect((await items(page))[0].content.text).toBe('')
    // …and that is itself one undo step.
    await page.getByTestId('toolbar.undo').click()
    expect((await items(page))[0].content.text).toBe('lote')

    const board = await model<string>('(app) => app.currentBoardId.value')
    await model(`(app) => app.requestDeleteBoard(${JSON.stringify(board)})`)
    await page.getByTestId('confirm.ok').click()
    await page.waitForSelector('[data-testid="welcome"]')
    await saved(page)
    await page.reload()
    await page.waitForSelector('[data-testid="welcome.trash"]')
    await page.getByTestId('welcome.trash').click()
    await page.getByRole('button', { name: /Restaurar/ }).first().click()
    await page.waitForFunction(() => (window as any).lienzo.app.boardList.value.length === 1)
  })

  it('keeps image bytes in two exports started together', async () => {
    await fresh()
    await newBoard(page)
    await page.keyboard.press('Escape')
    const png = fs.readFileSync(corpusPath('archives', 'kotlin-core.lienzo'))
    const archive = decodeArchive(png)
    const asset = archive.assets.find((a) => a.data)!
    await page.evaluate(async (b64) => {
      const bytes = Uint8Array.from(atob(b64), (c) => c.charCodeAt(0))
      const data = new DataTransfer()
      data.items.add(new File([bytes], 'foto.png', { type: 'image/png' }))
      document.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }))
    }, asset.data!)
    await page.waitForFunction(() => (window as any).lienzo.app.doc.value.snapshot.items.length === 1)
    expect((await items(page))[0].kind).toBe('image')
    await saved(page)
    await page.reload()
    await page.waitForSelector('[data-testid="canvas"]')
    const downloads: import('playwright').Download[] = []
    page.on('download', (d) => downloads.push(d))
    await model('(app) => { const id = app.currentBoardId.value; app.exportBoard(id, "lienzo", false); app.exportBoard(id, "lienzo", false) }')
    await page.waitForFunction(() => true)
    for (let i = 0; i < 50 && downloads.length < 2; i++) await page.waitForTimeout(100)
    expect(downloads.length).toBe(2)
    for (const d of downloads) {
      const file = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'lienzo-e2e-')), 'x.lienzo')
      await d.saveAs(file)
      const out = decodeArchive(fs.readFileSync(file))
      expect(out.assets.length).toBe(1)
      expect((out.assets[0].data ?? '').length).toBeGreaterThan(0)
    }
  })
})

describe('folders', () => {
  const folders = () => model<{ id: string; title: string; parentId: string | null }[]>(
    '(app) => app.folderList.value.map((e) => ({ id: e.folder.id, title: e.folder.title, parentId: e.folder.parentId ?? null }))',
  )
  const board = (id: string) => model<{ parentId: string | null; folderId: string | null } | null>(
    `(app, store) => { const b = store.board(${JSON.stringify(id)}); return b ? { parentId: b.parentId, folderId: b.folderId } : null }`,
  )
  const currentBoard = () => model<string>('(app) => app.currentBoardId.value')

  /** «Nueva carpeta» in the sidebar footer (or a folder's menu), named through the rename field. */
  async function newFolder(title: string, parentId: string | null = null): Promise<string> {
    const before = new Set((await folders()).map((f) => f.id))
    if (parentId) {
      await page.getByTestId(`sidebar.folder.${parentId}`).click({ button: 'right' })
      await page.getByTestId('sidebar.menu.newFolder').click()
    } else {
      await page.getByTestId('sidebar.newFolder').click()
    }
    await page.getByTestId('sidebar.renameField').fill(title)
    await page.keyboard.press('Enter')
    const created = (await folders()).find((f) => !before.has(f.id))
    if (!created) throw new Error('folder not created')
    await page.waitForFunction((t) => [...document.querySelectorAll('.sb-folder .sb-title')].some((e) => e.textContent === t), title)
    return created.id
  }

  async function startLibrary(): Promise<string> {
    await fresh()
    await newBoard(page)
    await page.keyboard.press('Escape')
    return currentBoard()
  }

  it('creates a folder and a board inside it, and keeps them after a reload', async () => {
    await startLibrary()
    const folderId = await newFolder('Investigación')
    expect((await folders()).map((f) => f.title)).toEqual(['Investigación'])
    // The folder row comes before the boards at the root.
    const order = await page.locator('.sb-tree > .sb-row').evaluateAll((rows) => rows.map((r) => (r as HTMLElement).dataset.testid))
    expect(order[0]).toBe(`sidebar.folder.${folderId}`)

    await page.getByTestId(`sidebar.folder.${folderId}`).click({ button: 'right' })
    await page.getByTestId('sidebar.menu.newBoardInFolder').click()
    await page.getByTestId('sidebar.renameField').fill('Lecturas')
    await page.keyboard.press('Enter')
    const boardId = await currentBoard()
    expect(await board(boardId)).toEqual({ parentId: null, folderId })
    // Shown inside the folder, indented one level.
    expect(await page.getByTestId(`sidebar.board.${boardId}`).getAttribute('aria-level')).toBe('2')

    await saved(page)
    await page.reload()
    await page.waitForSelector(`[data-testid="sidebar.folder.${folderId}"]`)
    expect(await board(boardId)).toEqual({ parentId: null, folderId })
  })

  it('moves a board into a folder with «Mover a…» and by dragging, and back to the root', async () => {
    const boardId = await startLibrary()
    const folderId = await newFolder('Proyectos')

    await page.getByTestId(`sidebar.board.${boardId}`).click({ button: 'right' })
    await page.getByTestId('sidebar.menu.moveTo').click()
    await page.waitForSelector('[data-testid="moveTo.sheet"]')
    // The board itself is not a destination.
    expect(await page.getByTestId(`moveTo.destination.${boardId}`).isDisabled()).toBe(true)
    expect(await page.getByTestId('moveTo.destination.root').isDisabled()).toBe(false)
    await page.getByTestId(`moveTo.destination.${folderId}`).click()
    expect(await board(boardId)).toEqual({ parentId: null, folderId })
    expect(await page.getByTestId('moveTo.sheet').count()).toBe(0)

    // «Mover a…» ▸ «Biblioteca (raíz)».
    await page.getByTestId(`sidebar.board.${boardId}`).click({ button: 'right' })
    await page.getByTestId('sidebar.menu.moveTo').click()
    await page.getByTestId('moveTo.destination.root').click()
    expect(await board(boardId)).toEqual({ parentId: null, folderId: null })

    // Drag onto the folder row, then onto the «Biblioteca» area.
    await page.getByTestId(`sidebar.board.${boardId}`).dragTo(page.getByTestId(`sidebar.folder.${folderId}`))
    expect(await board(boardId)).toEqual({ parentId: null, folderId })
    await page.getByTestId(`sidebar.board.${boardId}`).dragTo(page.locator('#sidebar-boards-title'))
    expect(await board(boardId)).toEqual({ parentId: null, folderId: null })

    // One undo step per move: the last one goes back into the folder.
    await page.getByTestId('toolbar.undo').click()
    expect(await board(boardId)).toEqual({ parentId: null, folderId })
  })

  it('refuses to move a folder into a folder inside it', async () => {
    await startLibrary()
    const outer = await newFolder('Fuera')
    const inner = await newFolder('Dentro', outer)
    await page.getByTestId(`sidebar.folder.${outer}`).dragTo(page.getByTestId(`sidebar.folder.${inner}`))
    await page.waitForSelector('[data-testid="status.message"]')
    expect(await page.getByTestId('status.message').innerText()).toContain('No se puede mover «Fuera» dentro de sí mismo')
    expect((await folders()).find((f) => f.id === outer)?.parentId).toBeNull()
    expect((await folders()).find((f) => f.id === inner)?.parentId).toBe(outer)

    // In «Mover a…» the folder itself, what is inside it and every board are disabled.
    await page.getByTestId(`sidebar.folder.${outer}`).click({ button: 'right' })
    await page.getByTestId('sidebar.menu.moveTo').click()
    expect(await page.getByTestId(`moveTo.destination.${outer}`).isDisabled()).toBe(true)
    expect(await page.getByTestId(`moveTo.destination.${inner}`).isDisabled()).toBe(true)
    expect(await page.getByTestId(`moveTo.destination.${await currentBoard()}`).isDisabled()).toBe(true)
    await page.getByTestId('moveTo.cancel').click()
  })

  it('deletes a folder with what is inside after asking, undoes it, and restores it from the trash', async () => {
    const boardId = await startLibrary()
    await addNote(page, 'una')
    const folderId = await newFolder('Archivo')
    await page.getByTestId(`sidebar.board.${boardId}`).dragTo(page.getByTestId(`sidebar.folder.${folderId}`))
    expect(await board(boardId)).toEqual({ parentId: null, folderId })

    const deleteFolder = async () => {
      await page.getByTestId(`sidebar.folder.${folderId}`).click({ button: 'right' })
      await page.getByTestId('sidebar.menu.deleteFolder').click()
      await page.waitForSelector('[data-testid="confirm"]')
      expect(await page.getByTestId('confirm').innerText()).toContain('Se eliminarán 1 carpeta, 1 tablero y 1 tarjeta')
      await page.getByTestId('confirm.ok').click()
      await page.waitForFunction(() => (window as any).lienzo.app.folderList.value.length === 0)
    }
    await deleteFolder()
    expect(await board(boardId)).toBeNull()

    await page.getByTestId('toolbar.undo').click()
    await page.waitForSelector(`[data-testid="sidebar.folder.${folderId}"]`)
    expect(await board(boardId)).toEqual({ parentId: null, folderId })

    await deleteFolder()
    // The library is empty again: the start screen offers the trash.
    await page.getByTestId('welcome.trash').click()
    // Newest first (the entry of the first delete, undone since, is listed too, as for boards).
    const row = page.locator('.trash-row', { hasText: 'Archivo' }).first()
    expect(await row.innerText()).toContain('Carpeta')
    await row.getByRole('button', { name: 'Restaurar' }).click()
    await page.waitForFunction(() => (window as any).lienzo.app.folderList.value.length === 1)
    expect(await board(boardId)).toEqual({ parentId: null, folderId })
    expect(await model<number>(`(app, store) => store.items(${JSON.stringify(boardId)}).length`)).toBe(1)
  })
})

describe('.lienzo files', () => {
  it('opens a file written by the native core and downloads one the core reads back', async () => {
    await fresh()
    const [chooser] = await Promise.all([page.waitForEvent('filechooser'), page.getByTestId('welcome.import').click()])
    await chooser.setFiles(corpusPath('archives', 'kotlin-core.lienzo'))
    await page.waitForSelector('[data-testid="canvas"]')
    const original = decodeArchive(fs.readFileSync(corpusPath('archives', 'kotlin-core.lienzo')))
    const rootTitle = original.boards.find((b) => b.id === original.root)!.title
    expect(await page.getByTestId('breadcrumb.current').innerText()).toBe(rootTitle)
    const liveRootItems = original.items.filter((i) => !i.deleted && i.boardId === original.root).length
    expect((await items(page)).length).toBe(liveRootItems)

    // Edit it in the browser, then download it.
    const added = await addNote(page, 'Añadida en la web')
    await page.getByTestId('toolbar.export').click()
    await page.getByTestId('export.format.lienzo').click()
    const children = page.getByTestId('export.includeChildren')
    if (!(await children.isChecked())) await children.check()
    const [download] = await Promise.all([page.waitForEvent('download'), page.getByTestId('export.confirm').click()])
    expect(download.suggestedFilename()).toBe(`${rootTitle}.lienzo`)
    const file = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'lienzo-e2e-')), 'out.lienzo')
    await download.saveAs(file)

    // What a native app would do with the downloaded file: decode and import it into its own library.
    const archive = decodeArchive(fs.readFileSync(file))
    expect(archive.boards.filter((b) => !b.deleted).length).toBe(original.boards.filter((b) => !b.deleted).length)
    expect(archive.items.some((i) => i.id === added && i.content.text === 'Añadida en la web')).toBe(true)
    expect(archive.assets.length).toBe(original.assets.length)
    for (const asset of archive.assets) expect((asset.data ?? '').length).toBeGreaterThan(0)
    const store = new LienzoStore(null, new MemoryAssetFiles())
    const result = store.write('user', 'import', (w) => importArchive(w, archive, null)).value
    expect(result.itemCount).toBe(original.items.filter((i) => !i.deleted).length + 1)
    store.close()
  })

  it('imports into an open board as a reference card and marks agent cards', async () => {
    await fresh()
    await newBoard(page)
    await page.keyboard.press('Escape')
    const [chooser] = await Promise.all([page.waitForEvent('filechooser'), page.getByTestId('toolbar.import').click()])
    await chooser.setFiles(corpusPath('archives', 'swift-cli.lienzo'))
    await page.waitForFunction(() => (window as any).lienzo.app.doc.value.snapshot.items.length === 1)
    const ref = (await items(page))[0]
    expect(ref.kind).toBe('ref')
    expect(await page.getByTestId('status.message').innerText()).toContain('Se importó')
    await page.getByTestId(`card.${ref.id}`).dblclick()
    await page.waitForFunction((id) => (window as any).lienzo.app.currentBoardId.value === id, ref.content.linkedBoardId)
  })
})

describe('library ownership', () => {
  it('lets only one tab edit and hands over on request', async () => {
    await fresh()
    await newBoard(page)
    await page.keyboard.press('Escape')
    await addNote(page, 'Primera pestaña')
    await saved(page)
    const second = await context.newPage()
    await second.goto(h.url)
    await second.getByText('Usar Lienzo aquí').click()
    await second.waitForSelector('[data-testid="canvas"]')
    await page.waitForSelector('[data-testid="banner.lostOwnership"]')
    const seen = await second.evaluate(() => (window as any).lienzo.app.doc.value.snapshot.items.map((i: any) => i.content.text))
    expect(seen).toEqual(['Primera pestaña'])
  })
})

describe('templates', () => {
  it('an empty board offers templates, one click fills it and one undo empties it', async () => {
    await fresh()
    await newBoard(page)
    await page.keyboard.press('Escape')
    await model(`(app) => app.setTemplateLanguage('es')`)
    await page.waitForSelector('[data-testid="canvas.templates"]')
    await page.getByTestId('canvas.template.retro-4ls').click()
    await page.waitForSelector('[data-testid="canvas.empty"]', { state: 'detached' })
    const all = await items(page)
    expect(all.filter((i) => i.kind === 'column').map((i) => i.content.title)).toEqual(['Me gustó', 'Aprendí', 'Me faltó', 'Deseé'])
    expect(all.length).toBe(11)
    expect(await model<string>(`(app) => app.statusMessage.value.text`)).toBe("Plantilla «4 L's» añadida")
    await page.getByTestId('toolbar.undo').click()
    await page.waitForSelector('[data-testid="canvas.empty"]')
    expect(await items(page)).toEqual([])
  })

  it('the gallery searches, switches language and puts a template below the cards of the board', async () => {
    await fresh()
    await newBoard(page)
    await page.keyboard.press('Escape')
    await model(`(app) => app.setTemplateLanguage('es')`)
    const mine = await addNote(page, 'Mía')
    const before = (await items(page)).find((i) => i.id === mine)
    await page.getByTestId('toolbar.templates').click()
    await page.waitForSelector('[data-testid="templates.panel"]')
    await page.getByTestId('templates.language').getByText('English').click()
    await page.getByTestId('templates.category.planning').click()
    expect(await page.getByTestId('template.kanban').innerText()).toContain('To do, in progress, done')
    await page.getByTestId('templates.search').fill('mapa mental')
    expect(await page.getByTestId('templates.detail').innerText()).toContain('Mind map')
    await page.getByTestId('templates.useHere').click()
    await page.waitForSelector('[data-testid="templates.panel"]', { state: 'detached' })
    const all = await items(page)
    expect(all.find((i) => i.id === mine)).toEqual(before)
    const added = all.filter((i) => i.id !== mine)
    expect(added.length).toBe(13)
    expect(added.map((i) => i.content.text)).toContain('Main idea')
    expect(Math.min(...added.map((i) => i.y))).toBeGreaterThan(before.y)
    expect((await connections(page)).length).toBe(12)
    // The choice of language is remembered.
    expect(await page.evaluate(() => localStorage.getItem('lienzo.templateLanguage'))).toBe('en')
    await page.getByTestId('toolbar.undo').click()
    expect((await cardIds(page))).toEqual([mine])
  })

  it('a template on a new board opens that board, with its sub-boards', async () => {
    await fresh()
    await newBoard(page)
    await page.keyboard.press('Escape')
    await model(`(app) => app.setTemplateLanguage('es')`)
    const first = await model<string>(`(app) => app.currentBoardId.value`)
    await page.getByTestId('toolbar.templates').click()
    await page.getByTestId('templates.category.study').click()
    await page.getByTestId('template.semester-hub').click()
    await page.getByTestId('templates.useNew').click()
    await page.waitForSelector('[data-testid="templates.panel"]', { state: 'detached' })
    const current = await model<string>(`(app) => app.currentBoardId.value`)
    expect(current).not.toBe(first)
    expect(await model<string>(`(app, store) => store.board(app.currentBoardId.value).title`)).toBe('Centro del semestre')
    expect((await items(page)).filter((i) => i.kind === 'board').length).toBe(4)
    expect(await model<number>(`(app, store) => store.boards().filter((b) => b.parentId === app.currentBoardId.value).length`)).toBe(4)
    expect(await model<number>(`(app, store) => store.items('${first}').length`)).toBe(0)
  })
})
