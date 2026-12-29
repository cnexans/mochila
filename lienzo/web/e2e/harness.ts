// Shared setup of the browser tests: one Vite dev server and one Chromium for the file, a fresh browser context
// (empty IndexedDB) per test.
import { createServer } from 'vite'
import type { ViteDevServer } from 'vite'
import { chromium } from 'playwright'
import type { Browser, BrowserContext, Page } from 'playwright'

export interface Harness {
  url: string
  browser: Browser
  newContext(): Promise<BrowserContext>
  open(context: BrowserContext, hash?: string): Promise<Page>
  close(): Promise<void>
}

export async function startHarness(): Promise<Harness> {
  const server: ViteDevServer = await createServer({ server: { port: 0, host: '127.0.0.1' }, logLevel: 'error' })
  await server.listen()
  const address = server.httpServer!.address()
  if (!address || typeof address === 'string') throw new Error('no dev server address')
  const url = `http://127.0.0.1:${address.port}/`
  const browser = await chromium.launch()
  return {
    url,
    browser,
    newContext: () => browser.newContext({ viewport: { width: 1280, height: 800 }, permissions: ['clipboard-read', 'clipboard-write'] }),
    async open(context, hash = '') {
      const page = await context.newPage()
      page.on('pageerror', (e) => { throw e })
      await page.goto(url + hash)
      await page.waitForSelector('[data-testid="app"]')
      return page
    },
    async close() {
      await browser.close()
      await server.close()
    },
  }
}

/** Ids of the cards of the current board, from the app's own model. */
export function cardIds(page: Page): Promise<string[]> {
  return page.evaluate(() => (window as any).lienzo.app.doc.value.snapshot.items.map((i: any) => i.id))
}

export function items(page: Page): Promise<any[]> {
  return page.evaluate(() => JSON.parse(JSON.stringify((window as any).lienzo.app.doc.value.snapshot.items)))
}

export function connections(page: Page): Promise<any[]> {
  return page.evaluate(() => JSON.parse(JSON.stringify((window as any).lienzo.app.doc.value.snapshot.connections)))
}

export async function newBoard(page: Page): Promise<void> {
  await page.getByTestId('welcome.newBoard').click()
  await page.waitForSelector('[data-testid="canvas"]')
}

/** Creates a note with `text` through the UI (toolbar, type, Escape). Returns its id. */
export async function addNote(page: Page, text: string): Promise<string> {
  const before = new Set(await cardIds(page))
  await page.getByTestId('toolbar.newNote').click()
  await page.getByTestId('note.editor').fill(text)
  await page.keyboard.press('Escape')
  const after = await cardIds(page)
  const id = after.find((i) => !before.has(i))
  if (!id) throw new Error('note not created')
  return id
}

export async function center(page: Page, testId: string): Promise<{ x: number; y: number }> {
  const box = await page.getByTestId(testId).boundingBox()
  if (!box) throw new Error(`${testId} not visible`)
  return { x: box.x + box.width / 2, y: box.y + box.height / 2 }
}

export async function drag(page: Page, from: { x: number; y: number }, to: { x: number; y: number }): Promise<void> {
  await page.mouse.move(from.x, from.y)
  await page.mouse.down()
  await page.mouse.move((from.x + to.x) / 2, (from.y + to.y) / 2, { steps: 4 })
  await page.mouse.move(to.x, to.y, { steps: 4 })
  await page.mouse.up()
}

/** Waits until the library image has been written to IndexedDB. */
export async function saved(page: Page): Promise<void> {
  await page.waitForFunction(() => document.querySelector('[data-testid="toolbar.saveState"]')?.textContent === 'Guardado')
}
