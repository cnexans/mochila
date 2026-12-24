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
 * flushed in the background; reads need the bytes to be in memory (`preload` them first).
 */
export class BrowserAssets {
  private readonly known = new Set<string>()
  private readonly memory = new Map<string, Uint8Array>()
  private readonly pendingWrites = new Map<string, Promise<void>>()
  private readonly urls = new Map<string, string>()
  private readonly loadingUrls = new Set<string>()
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
    return this.known.has(id)
  }

  read(id: string): Uint8Array | null {
    return this.memory.get(id) ?? null
  }

  write(id: string, bytes: Uint8Array): void {
    this.known.add(id)
    this.memory.set(id, bytes)
    if (!this.storage) return
    const p = this.storage.writeAsset(id, bytes).then(
      () => {
        if (this.pendingWrites.get(id) === p) this.pendingWrites.delete(id)
      },
      (e) => {
        if (this.pendingWrites.get(id) === p) this.pendingWrites.delete(id)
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

  /** Loads the bytes of `ids` into memory so the synchronous core can read them (export). */
  async preload(ids: Iterable<string>): Promise<void> {
    for (const id of ids) {
      if (this.memory.has(id) || !this.known.has(id) || !this.storage) continue
      const bytes = await this.storage.readAsset(id)
      if (bytes) this.memory.set(id, bytes)
    }
  }

  /** Drops cached bytes that are safely stored (after an export or import), keeping memory use low. */
  releaseMemory(): void {
    if (!this.storage) return
    for (const id of [...this.memory.keys()]) if (!this.pendingWrites.has(id)) this.memory.delete(id)
  }

  async flush(): Promise<void> {
    await Promise.all([...this.pendingWrites.values()])
  }

  /** Object URL of an asset for `<img>`; null until loaded (then `onUrlReady` fires). */
  url(id: string, mime: string): string | null {
    const hit = this.urls.get(id)
    if (hit) return hit
    const inMemory = this.memory.get(id)
    if (inMemory) return this.makeUrl(id, inMemory, mime)
    if (!this.known.has(id) || !this.storage || this.loadingUrls.has(id)) return null
    this.loadingUrls.add(id)
    void this.storage.readAsset(id).then(
      (bytes) => {
        this.loadingUrls.delete(id)
        if (!bytes) return
        this.makeUrl(id, bytes, mime)
        this.onUrlReady?.(id)
      },
      () => this.loadingUrls.delete(id),
    )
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
