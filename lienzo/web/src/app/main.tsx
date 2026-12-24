// Startup: load SQLite, take ownership of the library in this browser, open it from IndexedDB and render.
import { render } from 'preact'
import { LienzoStore, SqliteDatabase, loadSqlite } from '../core'
import { importArchives, installInsert, loadProvenance } from './insert'
import { installKeyboard } from './keyboard'
import { AppModel, hashDeepLink } from './model'
import { BrowserAssets, LibraryStorage, acquireLibraryLock } from './persist'
import { installPreviews } from './previews'
import { saveState } from './saveState'
import { App, BootScreen } from './ui/App'
import { toggleBoardMap } from './ui/boardGraph'
import './styles.css'
import './ui/shell.css'
import './ui/panels.css'

const SAVE_DELAY_MS = 250

const root = document.getElementById('app')!

async function openStorage(): Promise<LibraryStorage | null> {
  try {
    return await LibraryStorage.open()
  } catch (e) {
    console.warn('IndexedDB unavailable: the library will not be saved', e)
    return null
  }
}

async function boot(steal: boolean): Promise<void> {
  render(<BootScreen message="Cargando Lienzo…" />, root)
  await loadSqlite()
  let lost: (() => void) | null = null
  const owns = await acquireLibraryLock(steal, () => lost?.())
  if (!owns) {
    render(
      <BootScreen
        message="Lienzo ya está abierto en otra pestaña de este navegador."
        detail="Solo una pestaña puede editar la biblioteca a la vez."
        action={{ label: 'Usar Lienzo aquí', run: () => { void boot(true) } }}
      />, root)
    return
  }
  const storage = await openStorage()
  const assets = await BrowserAssets.open(storage)
  let store: LienzoStore
  let recovered = false
  try {
    const bytes = await storage?.loadLibrary()
    store = new LienzoStore(bytes ? new SqliteDatabase(bytes) : null, assets)
  } catch (e) {
    console.error('could not open the saved library', e)
    // Never overwrite a library that failed to open: keep it aside and start empty.
    const bytes = await storage?.loadLibrary().catch(() => null)
    if (bytes) await storage?.setSetting(`library.unreadable.${Date.now()}`, bytes).catch(() => {})
    store = new LienzoStore(null, assets)
    recovered = true
  }
  const app = new AppModel(store, assets, storage)
  if (!storage) app.storageError.value = 'Este navegador no permite guardar datos: los cambios se pierden al cerrar la pestaña. Exporta tus tableros como archivo .lienzo.'
  lost = () => { app.ownsLibrary.value = false }

  // Persistence: the whole database image is written after each committed change (debounced).
  let timer: ReturnType<typeof setTimeout> | null = null
  let saving: Promise<void> = Promise.resolve()
  let dirty = false
  const save = () => {
    if (timer) clearTimeout(timer)
    timer = null
    if (!storage || !dirty || !app.ownsLibrary.value) return
    dirty = false
    const bytes = store.db.exportBytes()
    saving = saving.then(() => storage.saveLibrary(bytes)).then(
      () => { if (!dirty) saveState.value = 'saved' },
      (e) => {
        console.error(e)
        dirty = true
        saveState.value = 'error'
        app.storageError.value = 'No se pudo guardar la biblioteca en este navegador (¿sin espacio?). Exporta tus tableros como archivo .lienzo.'
      },
    )
  }
  store.db.onCommit = () => {
    dirty = true
    if (storage) saveState.value = 'saving'
    if (timer) clearTimeout(timer)
    timer = setTimeout(save, SAVE_DELAY_MS)
  }
  assets.onWriteError = () => {
    app.storageError.value = 'No se pudo guardar una imagen en este navegador (¿sin espacio?).'
  }
  document.addEventListener('visibilitychange', () => { if (document.visibilityState === 'hidden') save() })
  window.addEventListener('pagehide', save)
  window.addEventListener('beforeunload', (e) => {
    if (dirty || saveState.value === 'saving') {
      save()
      e.preventDefault()
    }
  })

  await loadProvenance(app)
  installInsert(app)
  installPreviews(app)
  installKeyboard(app, { toggleBoardMap })

  app.onBoardRemembered = (boardId) => {
    void storage?.setSetting('lastBoard', boardId).catch(() => {})
    const hash = boardId ? `#/b/${boardId}` : ''
    if (hashDeepLink(location.hash)?.startsWith(`lienzo://b/${boardId}`) !== true || !boardId) {
      history.replaceState(null, '', hash || location.pathname + location.search)
    }
    document.title = boardId ? `${store.board(boardId)?.title ?? 'Lienzo'} · Lienzo` : 'Lienzo'
  }
  window.addEventListener('hashchange', () => {
    const link = hashDeepLink(location.hash)
    if (link) app.openDeepLink(link)
  })
  window.matchMedia?.('(prefers-color-scheme: dark)').addEventListener('change', () => { app.themeRevision.value += 1 })

  const last = (await storage?.getSetting<string>('lastBoard').catch(() => null)) ?? null
  app.start(last)
  if (recovered) app.show('No se pudo abrir la biblioteca guardada: se empezó una nueva y la anterior se conservó', 'error')

  // Installed PWA: `.lienzo` files opened from the system arrive here.
  const launchQueue = (window as unknown as { launchQueue?: { setConsumer(c: (p: { files?: { getFile(): Promise<File> }[] }) => void): void } }).launchQueue
  launchQueue?.setConsumer((params) => {
    void Promise.all((params.files ?? []).map((h) => h.getFile())).then((files) => importArchives(app, files))
  })

  render(<App app={app} />, root)
  ;(window as unknown as { lienzo?: unknown }).lienzo = { app, store }

  if (import.meta.env.PROD && 'serviceWorker' in navigator) {
    void navigator.serviceWorker.register('./sw.js').catch(() => {})
  }
}

boot(false).catch((e) => {
  console.error(e)
  render(<BootScreen message="Lienzo no pudo iniciarse." detail={String((e as Error)?.message ?? e)} action={{ label: 'Reintentar', run: () => location.reload() }} />, root)
})
