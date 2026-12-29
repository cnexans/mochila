// Offline support: the app shell and its hashed assets are cached as they are fetched. No user data passes
// through here (the library lives in IndexedDB) and cross-origin requests are left alone.
const CACHE = 'lienzo-shell-v1'

self.addEventListener('install', () => self.skipWaiting())
self.addEventListener('activate', (event) => {
  event.waitUntil((async () => {
    for (const key of await caches.keys()) if (key !== CACHE) await caches.delete(key)
    await self.clients.claim()
  })())
})

self.addEventListener('fetch', (event) => {
  const request = event.request
  if (request.method !== 'GET' || new URL(request.url).origin !== self.location.origin) return
  event.respondWith((async () => {
    const cache = await caches.open(CACHE)
    const hashed = /\/assets\//.test(new URL(request.url).pathname)
    if (hashed) {
      const hit = await cache.match(request)
      if (hit) return hit
    }
    try {
      const response = await fetch(request)
      if (response.ok && response.type === 'basic') cache.put(request, response.clone())
      return response
    } catch (error) {
      const hit = await cache.match(request, { ignoreSearch: request.mode === 'navigate' })
      if (hit) return hit
      throw error
    }
  })())
})
