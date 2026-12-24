// Startup: load SQLite, take ownership of the library in this browser, open it from IndexedDB and render.
import { render } from 'preact'
import { LienzoStore, SqliteDatabase, loadSqlite } from '../core'
import { downloadBytes, importArchives, installInsert, loadProvenance } from './insert'
import { installKeyboard } from './keyboard'
import { AppModel, hashDeepLink } from './model'
import { BrowserAssets, LibraryStorage, acquireLibraryLock } from './persist'
import { installPreviews, resumePreviews } from './previews'
import { saveState } from './saveState'
import { App, BootScreen } from './ui/App'
import type { BootAction } from './ui/App'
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

async function boot(steal: boolean, startEmpty = false): Promise<void> {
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
  try {
    const bytes = startEmpty ? null : await storage?.loadLibrary()
    store = new LienzoStore(bytes ? new SqliteDatabase(bytes) : null, assets)
  } catch (e) {
    // A library that cannot be read or opened is never replaced silently: the user decides, and can first
    // download what is stored.
    console.error('could not open the saved library', e)
    const stored = await storage?.loadLibrary().catch(() => null)
    const actions: BootAction[] = [{ label: 'Reintentar', run: () => location.reload(), primary: true }]
    if (stored) {
      actions.push({ label: 'Descargar copia (SQLite)', run: () => downloadBytes(stored, 'lienzo-biblioteca.sqlite', 'application/octet-stream') })
    }
    actions.push({
      label: 'Empezar una biblioteca nueva',
      run: () => {
        if (!confirm('La biblioteca guardada en este navegador se reemplazará por una vacía. ¿Continuar?')) return
        void (async () => {
          if (stored) await storage?.setSetting(`library.unreadable.${Date.now()}`, stored)
          await boot(true, true)
        })().catch((err) => alert(`No se pudo guardar una copia de la biblioteca anterior: ${String((err as Error)?.message ?? err)}`))
      },
    })
    render(
      <BootScreen message="No se pudo abrir la biblioteca guardada en este navegador."
        detail={String((e as Error)?.message ?? e)} actions={actions} />, root)
    return
  }
  const app = new AppModel(store, assets, storage)
  // On a phone the board tree opens over the canvas: start with it closed.
  if (window.innerWidth < 760) app.sidebarVisible.value = false
  if (!storage) app.storageError.value = 'Este navegador no permite guardar datos: los cambios se pierden al cerrar la pestaña. Exporta tus tableros como archivo .lienzo.'
  lost = () => { app.ownsLibrary.value = false }

  // Persistence: the whole database image is written after each committed change (debounced).
  let timer: ReturnType<typeof setTimeout> | null = null
  let saving: Promise<void> = Promise.resolve()
  let dirty = false
  const save = () => {
    if (timer) clearTimeout(timer)
    timer = null
    if (!storage || !dirty) return
    if (!app.ownsLibrary.value) {
      // Another tab owns the library now: this copy must not overwrite it.
      dirty = false
      saveState.value = 'error'
      return
    }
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
  // Text still in an editor is written before the tab can go away (a hidden tab may be discarded without notice).
  const checkpoint = () => {
    app.checkpointEditing()
    save()
  }
  document.addEventListener('visibilitychange', () => { if (document.visibilityState === 'hidden') checkpoint() })
  window.addEventListener('pagehide', checkpoint)
  window.addEventListener('beforeunload', (e) => {
    if (!app.ownsLibrary.value) return
    const pending = app.hasUnsavedEditing
    checkpoint()
    if (pending || dirty || saveState.value === 'saving') e.preventDefault()
  })
  // A file dropped outside the canvas must not make the browser leave the app to show it.
  for (const type of ['dragover', 'drop'] as const) {
    window.addEventListener(type, (e) => {
      if (!e.defaultPrevented && e.dataTransfer?.types.includes('Files')) e.preventDefault()
    })
  }

  await loadProvenance(app)
  installInsert(app)
  installPreviews(app)
  resumePreviews(app)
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
