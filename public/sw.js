// elephant's service worker: keeps the app and your Later queue readable
// offline. src/lib/offline.ts registers it in production builds.
//
// - Pages: network first, falling back to the cached app shell.
// - Built assets and fonts: cache first (their names change when they do).
// - Reading API (items, Later, Read, highlights, feed, folders, preferences,
//   sources): network
//   first, falling back to the last good response, so an article you opened
//   or that Later pre-fetched opens without a connection.
// Nothing else is cached, and nothing that isn't a GET.
const SHELL = 'elephant-shell-v1'
const API = 'elephant-api-v1'
const KEEP = [SHELL, API]

self.addEventListener('install', () => self.skipWaiting())

self.addEventListener('activate', (event) => {
  event.waitUntil((async () => {
    for (const name of await caches.keys()) if (!KEEP.includes(name)) await caches.delete(name)
    await self.clients.claim()
  })())
})

const READING_API = /^\/v1\/(items\/[^/]+|later|read|highlights|feed|folders|preferences|sources)$/

self.addEventListener('fetch', (event) => {
  const request = event.request
  if (request.method !== 'GET') return
  const url = new URL(request.url)
  if (url.origin !== self.location.origin) return
  if (request.mode === 'navigate') {
    event.respondWith(networkFirst(request, SHELL, '/'))
  } else if (url.pathname.startsWith('/assets/') || url.pathname.startsWith('/fonts/') || url.pathname === '/boot.js') {
    event.respondWith(cacheFirst(request))
  } else if (READING_API.test(url.pathname)) {
    event.respondWith(networkFirst(request, API))
  }
})

// key stores every page under one entry: the app shell is the same HTML.
async function networkFirst(request, cacheName, key) {
  const cache = await caches.open(cacheName)
  try {
    const response = await fetch(request)
    if (response.ok) await cache.put(key ?? request, response.clone())
    return response
  } catch (error) {
    const cached = await cache.match(key ?? request)
    if (cached) return cached
    throw error
  }
}

async function cacheFirst(request) {
  const cache = await caches.open(SHELL)
  const cached = await cache.match(request)
  if (cached) return cached
  const response = await fetch(request)
  if (response.ok) await cache.put(request, response.clone())
  return response
}
