// Browser storage of the library: the SQLite file image and the asset bytes live in IndexedDB. Nothing leaves the
// device: there is no server. One tab at a time owns the library (Web Locks), because each tab works on its own
// in-memory copy of the database.

const DB_NAME = 'lienzo'
const KV = 'kv'
const ASSETS = 'assets'
const LIBRARY_KEY = 'library.sqlite'

function openIdb(): Promise<IDBDatabase> {
  return new Promise((resolve, reject) => {
    const req = indexedDB.open(DB_NAME, 1)
    req.onupgradeneeded = () => {
      const db = req.result
      if (!db.objectStoreNames.contains(KV)) db.createObjectStore(KV)
      if (!db.objectStoreNames.contains(ASSETS)) db.createObjectStore(ASSETS)
    }
    req.onsuccess = () => resolve(req.result)
    req.onerror = () => reject(req.error ?? new Error('IndexedDB no está disponible'))
    req.onblocked = () => reject(new Error('IndexedDB está bloqueada por otra pestaña'))
  })
}

function done<T>(req: IDBRequest<T>): Promise<T> {
  return new Promise((resolve, reject) => {
    req.onsuccess = () => resolve(req.result)
    req.onerror = () => reject(req.error)
  })
}

function txDone(tx: IDBTransaction): Promise<void> {
  return new Promise((resolve, reject) => {
    tx.oncomplete = () => resolve()
    tx.onerror = () => reject(tx.error)
    tx.onabort = () => reject(tx.error ?? new Error('transacción cancelada'))
  })
}

/** Raw storage: the library image, asset bytes and small settings. */
export class LibraryStorage {
  private constructor(private readonly idb: IDBDatabase) {}

  static async open(): Promise<LibraryStorage> {
    const storage = new LibraryStorage(await openIdb())
    // Ask the browser not to evict the library under storage pressure (best effort, no prompt in most browsers).
    try { await navigator.storage?.persist?.() } catch { /* ignore */ }
    return storage
  }

  async loadLibrary(): Promise<Uint8Array | null> {
    const v = await done(this.idb.transaction(KV).objectStore(KV).get(LIBRARY_KEY))
    return v instanceof Uint8Array ? v : v instanceof ArrayBuffer ? new Uint8Array(v) : null
  }

  async saveLibrary(bytes: Uint8Array): Promise<void> {
    const tx = this.idb.transaction(KV, 'readwrite')
    tx.objectStore(KV).put(bytes, LIBRARY_KEY)
    await txDone(tx)
  }

  async getSetting<T>(key: string): Promise<T | null> {
    const v = await done(this.idb.transaction(KV).objectStore(KV).get(`setting:${key}`))
    return (v as T | undefined) ?? null
  }

  async setSetting(key: string, value: unknown): Promise<void> {
    const tx = this.idb.transaction(KV, 'readwrite')
    tx.objectStore(KV).put(value, `setting:${key}`)
    await txDone(tx)
  }

  async assetIds(): Promise<string[]> {
    return (await done(this.idb.transaction(ASSETS).objectStore(ASSETS).getAllKeys())) as string[]
  }

  async readAsset(id: string): Promise<Uint8Array | null> {
    const v = await done(this.idb.transaction(ASSETS).objectStore(ASSETS).get(id))
    if (v instanceof Uint8Array) return v
    if (v instanceof ArrayBuffer) return new Uint8Array(v)
    if (v instanceof Blob) return new Uint8Array(await v.arrayBuffer())
    return null
  }

  async writeAsset(id: string, bytes: Uint8Array): Promise<void> {
    const tx = this.idb.transaction(ASSETS, 'readwrite')
    tx.objectStore(ASSETS).put(bytes, id)
    await txDone(tx)
  }

  async deleteAsset(id: string): Promise<void> {
    const tx = this.idb.transaction(ASSETS, 'readwrite')
    tx.objectStore(ASSETS).delete(id)
    await txDone(tx)
  }

  /** Removes the library and every asset (used by "Borrar todos los datos"). */
  async clearAll(): Promise<void> {
    const tx = this.idb.transaction([KV, ASSETS], 'readwrite')
    tx.objectStore(KV).clear()
    tx.objectStore(ASSETS).clear()
    await txDone(tx)
  }

  async estimate(): Promise<{ usage: number; quota: number } | null> {
    try {
      const e = await navigator.storage?.estimate?.()
      return e ? { usage: e.usage ?? 0, quota: e.quota ?? 0 } : null
    } catch {
      return null
    }
  }
}

/**
 * Asset bytes for the synchronous core: a memory cache in front of IndexedDB. Writes are kept in memory and
 * flushed in the background; reads need the bytes to be in memory (`pin` them first).
 */
export class BrowserAssets {
  private readonly known = new Set<string>()
  private readonly memory = new Map<string, Uint8Array>()
  private readonly pendingWrites = new Map<string, Promise<void>>()
  private readonly urls = new Map<string, string>()
  private readonly loadingUrls = new Set<string>()
  /** Ids whose bytes are being used by an export or download: `releaseMemory` keeps them. */
  private readonly pins = new Map<string, number>()
  /** Ids whose write to IndexedDB failed: their bytes stay in memory and the write is retried. */
  private readonly failed = new Set<string>()
  /** Called when an object URL becomes available, or a write fails. */
  onUrlReady: ((id: string) => void) | null = null
  onWriteError: ((error: unknown) => void) | null = null

  private constructor(private readonly storage: LibraryStorage | null) {}

  static async open(storage: LibraryStorage | null): Promise<BrowserAssets> {
    const assets = new BrowserAssets(storage)
    if (storage) for (const id of await storage.assetIds()) assets.known.add(id)
    return assets
  }

  has(id: string): boolean {
    // A failed write reads as missing, so importing the same bytes again stores them.
    return this.known.has(id) && !this.failed.has(id)
  }

  read(id: string): Uint8Array | null {
    return this.memory.get(id) ?? null
  }

  write(id: string, bytes: Uint8Array): void {
    this.known.add(id)
    this.memory.set(id, bytes)
    this.failed.delete(id)
    if (!this.storage) return
    const p = this.storage.writeAsset(id, bytes).then(
      () => {
        if (this.pendingWrites.get(id) === p) this.pendingWrites.delete(id)
        this.releaseMemory()
      },
      (e) => {
        if (this.pendingWrites.get(id) === p) this.pendingWrites.delete(id)
        this.failed.add(id)
        this.onWriteError?.(e)
      },
    )
    this.pendingWrites.set(id, p)
  }

  delete(id: string): void {
    this.known.delete(id)
    this.memory.delete(id)
    const url = this.urls.get(id)
    if (url) {
      URL.revokeObjectURL(url)
      this.urls.delete(id)
    }
    void this.storage?.deleteAsset(id).catch(() => {})
  }

  /**
   * Loads the bytes of `ids` into memory so the synchronous core can read them (export, download) and keeps them
   * there until the returned function is called. Concurrent users of the same asset do not disturb each other.
   */
  async pin(ids: Iterable<string>): Promise<() => void> {
    const list = [...new Set(ids)]
    for (const id of list) this.pins.set(id, (this.pins.get(id) ?? 0) + 1)
    try {
      for (const id of list) {
        if (this.memory.has(id) || !this.known.has(id) || !this.storage) continue
        const bytes = await this.storage.readAsset(id)
        if (bytes && !this.memory.has(id)) this.memory.set(id, bytes)
      }
    } catch (e) {
      this.unpin(list)
      throw e
    }
    let released = false
    return () => {
      if (released) return
      released = true
      this.unpin(list)
    }
  }

  private unpin(ids: string[]): void {
    for (const id of ids) {
      const n = (this.pins.get(id) ?? 1) - 1
      if (n > 0) this.pins.set(id, n)
      else this.pins.delete(id)
    }
    this.releaseMemory()
  }

  /** Drops cached bytes that are safely stored and not in use, keeping memory use low. */
  releaseMemory(): void {
    if (!this.storage) return
    for (const id of [...this.memory.keys()]) {
      if (!this.pendingWrites.has(id) && !this.pins.has(id) && !this.failed.has(id)) this.memory.delete(id)
    }
  }

  /** Waits for pending writes, retrying the ones that failed. */
  async flush(): Promise<void> {
    for (const id of [...this.failed]) {
      const bytes = this.memory.get(id)
      if (bytes) this.write(id, bytes)
    }
    await Promise.all([...this.pendingWrites.values()])
  }

  /** Object URL of an asset for `<img>`; null until loaded (then `onUrlReady` fires). */
  url(id: string, mime: string): string | null {
    const hit = this.urls.get(id)
    if (hit) return hit
    const inMemory = this.memory.get(id)
    const svg = /^image\/svg\+xml/i.test(mime)
    if (inMemory && !svg) return this.makeUrl(id, inMemory, mime)
    if (this.loadingUrls.has(id)) return null
    if (!inMemory && (!this.known.has(id) || !this.storage)) return null
    this.loadingUrls.add(id)
    const load = inMemory ? Promise.resolve<Uint8Array | null>(inMemory) : this.storage!.readAsset(id)
    void load.then(async (bytes) => {
      if (!bytes) return
      if (svg) {
        // An SVG is never given a renderable blob type (it could run script if opened as a document): it is
        // drawn once through <img>, where scripts do not run, and shown as a PNG.
        const png = await rasterizeSvg(bytes)
        if (!png) return
        this.makeUrl(id, png, 'image/png')
      } else this.makeUrl(id, bytes, mime)
      this.onUrlReady?.(id)
    }).catch(() => {}).finally(() => {
      // A failed SVG stays "loading" so it is not retried on every render.
      if (!svg || this.urls.has(id)) this.loadingUrls.delete(id)
    })
    return null
  }

  private makeUrl(id: string, bytes: Uint8Array, mime: string): string {
    // SVG and HTML are never given a renderable type: an asset is only ever shown as an image.
    const safe = /^image\/(png|jpeg|gif|webp|bmp|tiff|heic|heif|avif|x-icon|vnd\.microsoft\.icon)$/i.test(mime) ? mime : 'application/octet-stream'
    const url = URL.createObjectURL(new Blob([bytes as BlobPart], { type: safe }))
    this.urls.set(id, url)
    return url
  }
}

const SVG_MAX_SIDE = 2048

async function rasterizeSvg(bytes: Uint8Array): Promise<Uint8Array | null> {
  if (typeof document === 'undefined') return null
  const url = URL.createObjectURL(new Blob([bytes as BlobPart], { type: 'image/svg+xml' }))
  try {
    const img = new Image()
    img.decoding = 'async'
    await new Promise<void>((resolve, reject) => {
      img.onload = () => resolve()
      img.onerror = () => reject(new Error('svg'))
      img.src = url
    })
    const w = img.naturalWidth || 512
    const h = img.naturalHeight || 512
    const scale = Math.min(2, SVG_MAX_SIDE / Math.max(w, h))
    const canvas = document.createElement('canvas')
    canvas.width = Math.max(1, Math.round(w * scale))
    canvas.height = Math.max(1, Math.round(h * scale))
    canvas.getContext('2d')?.drawImage(img, 0, 0, canvas.width, canvas.height)
    const blob = await new Promise<Blob | null>((resolve) => canvas.toBlob(resolve, 'image/png'))
    return blob ? new Uint8Array(await blob.arrayBuffer()) : null
  } catch {
    return null
  } finally {
    URL.revokeObjectURL(url)
  }
}

/**
 * Single-owner lock on the library. Resolves `true` when this tab owns it. `onLost` fires if another tab takes
 * it over (this tab must then stop writing).
 */
export function acquireLibraryLock(steal: boolean, onLost: () => void): Promise<boolean> {
  const locks = navigator.locks
  if (!locks) return Promise.resolve(true)
  return new Promise<boolean>((resolve) => {
    const hold = () => new Promise<void>(() => { /* held until the tab closes or the lock is stolen */ })
    const request = steal
      ? locks.request('lienzo-library', { steal: true }, () => { resolve(true); return hold() })
      : locks.request('lienzo-library', { ifAvailable: true }, (lock) => {
          if (!lock) { resolve(false); return undefined }
          resolve(true)
          return hold()
        })
    request.catch(() => onLost())
  })
}
