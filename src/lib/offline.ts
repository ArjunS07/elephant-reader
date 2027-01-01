// Offline reading. public/sw.js caches what the app fetches; this registers
// it, pre-fetches the Later queue's articles so they open without a
// connection, and clears the cache on sign-out.
import type { RowModel } from '../types.ts'

export const API_CACHE = 'elephant-api-v2'
// Enough for a long queue without filling a phone's storage.
const WARM_LIMIT = 60

export function registerOffline() {
  if (!import.meta.env.PROD || !('serviceWorker' in navigator)) return
  window.addEventListener('load', () => {
    navigator.serviceWorker.register('/sw.js').catch(() => undefined)
  })
}

let warming = false

// Fetches each Later article the cache doesn't have yet, one at a time and
// only while the browser is idle, so it never competes with what you read.
export function warmOffline(rows: RowModel[]) {
  if (warming || !navigator.serviceWorker?.controller || !('caches' in window) || !navigator.onLine) return
  warming = true
  const ids = rows.filter((row) => row.item.openMode === 'reader').slice(0, WARM_LIMIT).map((row) => row.item.id)
  void (async () => {
    try {
      const cache = await caches.open(API_CACHE)
      for (const id of ids) {
        const path = `/v1/items/${encodeURIComponent(id)}`
        if (await cache.match(path)) continue
        await idle()
        // The service worker stores the response on its way back.
        await fetch(path, { credentials: 'same-origin' }).catch(() => undefined)
      }
    } finally {
      warming = false
    }
  })()
}

export async function clearOffline() {
  if ('caches' in window) await caches.delete(API_CACHE).catch(() => undefined)
}

function idle(): Promise<void> {
  return new Promise((resolve) => {
    if (typeof window.requestIdleCallback === 'function') window.requestIdleCallback(() => resolve(), { timeout: 2000 })
    else setTimeout(resolve, 200)
  })
}
