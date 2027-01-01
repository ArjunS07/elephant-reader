import { dated } from './lib/asked.ts'
import type { ChangeResult, OutgoingChange } from './lib/changes.ts'
import type { ListRequest } from './lib/loaded.ts'
import { API_CACHE } from './lib/offline.ts'
import type { FeedResponse, Folder, FolderPreview, FolderRule, Highlight, HighlightColor, HighlightGroup, Item, RowModel, Source, UserItemState, UserPreferences } from './types.ts'

export class ApiError extends Error {
  status: number

  constructor(status: number, message: string) {
    super(message)
    this.status = status
  }
}

const UNAUTHORIZED = 'elephant-unauthorized'

export function onUnauthorized(listener: () => void): () => void {
  window.addEventListener(UNAUTHORIZED, listener)
  return () => window.removeEventListener(UNAUTHORIZED, listener)
}

interface SessionStatus {
  authenticated: boolean
  authRequired: boolean
}

async function request<T>(path: string, init?: RequestInit): Promise<T> {
  const headers = new Headers(init?.headers)
  const form = typeof FormData !== 'undefined' && init?.body instanceof FormData
  if (init?.body && !form && !headers.has('Content-Type')) headers.set('Content-Type', 'application/json')
  const now = Date.now()
  const response = await fetch(path, { ...init, headers, credentials: 'same-origin' }).catch((reason: unknown) => {
    // The browser's own wording for no connection is "Failed to fetch".
    throw reason instanceof TypeError ? new ApiError(0, 'Offline') : reason
  })
  if (response.status === 401 && !path.startsWith('/v1/session')) {
    window.dispatchEvent(new Event(UNAUTHORIZED))
  }
  if (response.status === 204) return undefined as T
  const text = await response.text()
  const body = text ? (JSON.parse(text) as { error?: string }) : {}
  if (!response.ok) throw new ApiError(response.status, body.error || response.statusText)
  return datedBody(body as T, response, now)
}

// public/sw.js stamps the copies it keeps with when they were asked for.
function datedBody<T>(body: T, response: Response, now: number): T {
  const asked = Number(response.headers.get('X-Elephant-Asked')) || now
  for (const value of [body, ...Object.values(body as object)]) if (value && typeof value === 'object') dated(value, asked)
  return body
}

export function getSession(): Promise<SessionStatus> {
  return request('/v1/session')
}

export function deleteSession(): Promise<void> {
  return request('/v1/session', { method: 'DELETE' })
}

export function createSession(passphrase: string): Promise<SessionStatus> {
  return request('/v1/session', { method: 'POST', body: JSON.stringify({ passphrase }) })
}

export type FeedOrder = 'mixed' | 'newest'

export interface FeedQuery { day?: string; folder?: string; sourceId?: string; order?: FeedOrder }

export function feed(query: FeedQuery): Promise<FeedResponse> {
  return feedRequest(query).fetch()
}

export function feedRequest(query: FeedQuery) {
  const params = new URLSearchParams()
  if (query.day) params.set('day', query.day)
  if (query.order === 'mixed') params.set('order', 'mixed')
  if (query.folder && query.folder !== 'All') params.set('folder', query.folder)
  if (query.sourceId) params.set('sourceId', query.sourceId)
  const suffix = params.size ? `?${params}` : ''
  return listRequest(`/v1/feed${suffix}`, (body: FeedResponse) => body)
}

export function folders(): Promise<Folder[]> {
  return request<{ folders: Folder[] }>('/v1/folders').then((body) => body.folders)
}

export function createFolder(name: string): Promise<Folder> {
  return request('/v1/folders', { method: 'POST', body: JSON.stringify({ name }) })
}

export function patchFolder(id: string, patch: { name?: string; position?: number }): Promise<Folder> {
  return request(`/v1/folders/${encodeURIComponent(id)}`, { method: 'PATCH', body: JSON.stringify(patch) })
}

export function deleteFolder(id: string): Promise<void> {
  return request(`/v1/folders/${encodeURIComponent(id)}`, { method: 'DELETE' })
}

export function folderRules(id: string): Promise<FolderRule[]> {
  return request<{ rules: FolderRule[] }>(`/v1/folders/${encodeURIComponent(id)}/rules`).then((body) => body.rules)
}

export function putFolderRules(id: string, rules: FolderRule[]): Promise<FolderRule[]> {
  return request<{ rules: FolderRule[] }>(`/v1/folders/${encodeURIComponent(id)}/rules`, { method: 'PUT', body: JSON.stringify({ rules }) }).then((body) => body.rules)
}

export function previewFolder(id: string, rules: FolderRule[]): Promise<FolderPreview> {
  return request(`/v1/folders/${encodeURIComponent(id)}/preview`, { method: 'POST', body: JSON.stringify({ rules }) })
}

// Pins items a folder has shown, so a cap never takes them back.
export function markSeen(id: string, ids: string[]): Promise<void> {
  return request(`/v1/folders/${encodeURIComponent(id)}/seen`, { method: 'POST', body: JSON.stringify({ ids }) })
}

// A GET whose last answer the service worker keeps, so it can show before
// the server replies.
function listRequest<B, V>(path: string, pick: (body: B) => V): ListRequest<V> {
  return {
    fetch: () => request<B>(path).then(pick),
    async saved() {
      if (!('caches' in window)) return undefined
      const response = await caches.match(path, { cacheName: API_CACHE })
      if (!response) return undefined
      return pick(datedBody(await response.json() as B, response, 0))
    },
  }
}

const pickItems = (body: { items: RowModel[] }) => body.items

export function laterRequest() {
  return listRequest('/v1/later', pickItems)
}

export function later(): Promise<RowModel[]> {
  return laterRequest().fetch()
}

// favorites lists favorited items, read or not, and searches within them.
export type SearchScope = 'read' | 'all' | 'favorites' | 'trash'

export function readRequest(q = '', scope: SearchScope = 'read', limit = 80) {
  const params = new URLSearchParams({ limit: String(limit) })
  if (q.trim()) params.set('q', q.trim())
  if (scope === 'favorites' || scope === 'trash') params.set('scope', scope)
  else if (q.trim() && scope === 'all') params.set('scope', 'all')
  return listRequest(`/v1/read?${params}`, pickItems)
}

export function read(q = '', scope: SearchScope = 'read'): Promise<RowModel[]> {
  return readRequest(q, scope).fetch()
}

// Highlighted articles, the most recently highlighted first, each with its
// highlights in reading order. q searches titles, authors, quotes and notes.
export function highlightsRequest(q = '', color: HighlightColor | null = null, limit = 120) {
  const params = new URLSearchParams({ limit: String(limit) })
  if (q.trim()) params.set('q', q.trim())
  if (color) params.set('color', color)
  return listRequest(`/v1/highlights?${params}`, (body: { groups: HighlightGroup[] }) => body.groups)
}

export interface ItemDetail {
  item: Item
  source: Source
  state: UserItemState
  highlights: Highlight[]
}

export function item(id: string): Promise<ItemDetail> {
  return request(`/v1/items/${id}`)
}

// Sends what was done here, oldest first. Each change gets its own result.
// keepalive lets a small batch finish after the page closes.
export function sendChanges(changes: OutgoingChange[]): Promise<ChangeResult[]> {
  const body = JSON.stringify({ changes })
  return request<{ results: ChangeResult[] }>('/v1/changes', {
    method: 'POST',
    body,
    keepalive: body.length < 20_000,
    signal: AbortSignal.timeout(30_000),
  }).then((answer) => answer.results)
}

export function sources(): Promise<Source[]> {
  return request<{ sources: Source[] }>('/v1/sources').then((body) => body.sources)
}

export function patchSource(id: string, patch: Record<string, unknown>): Promise<Source> {
  return request(`/v1/sources/${id}`, { method: 'PATCH', body: JSON.stringify(patch) })
}

export function createSource(body: Record<string, unknown>): Promise<Source> {
  return request('/v1/sources', { method: 'POST', body: JSON.stringify(body) })
}

export function deleteSource(id: string): Promise<void> {
  return request(`/v1/sources/${id}`, { method: 'DELETE' })
}

export function syncSource(id: string): Promise<{ synced: number; notModified: number; failed: number; itemsAdded: number }> {
  return request(`/v1/sources/${id}/sync`, { method: 'POST' })
}

interface SyncStatus {
  running: boolean
  total: number
  completed: number
  failed: number
  errors: string[]
}

// Starts a background sync of every source and returns its status.
function syncAll(): Promise<SyncStatus> {
  return request('/v1/sync', { method: 'POST' })
}

function syncStatus(): Promise<SyncStatus> {
  return request('/v1/sync/status')
}

// Starts a sync of every source and polls until the server finishes it.
export async function syncAllAndWait(onProgress?: (status: SyncStatus) => void): Promise<SyncStatus> {
  let status = await syncAll()
  while (status.running) {
    onProgress?.(status)
    await new Promise((resolve) => setTimeout(resolve, 1500))
    status = await syncStatus()
  }
  return status
}

export function importSources(file: File): Promise<{ added: number; skipped: number; total: number }> {
  const body = new FormData()
  body.append('file', file)
  return request('/v1/sources/import', { method: 'POST', body })
}

export function preferences(): Promise<UserPreferences> {
  return request('/v1/preferences')
}

// Feed tuning: one-on-one picks between two unread items teach the Mixed
// feed which sources and topics you prefer.
export interface TuneItem { id: string; title: string; source: string; sourceType: string; points?: number; publishedAt: string }
export interface PickItem extends TuneItem { excerpt?: string }
export interface ItemPair { a: PickItem; b: PickItem; count: number; target: number }
export interface TuneStatus {
  picks: number
  target: number
  learned: Array<{ source: string; weight: number; preference?: string }> | null
}

export function tuneStatus(): Promise<TuneStatus> {
  return request('/v1/tune')
}

// One-on-one picks: of two unread items, the one you'd rather read.
export function tuneItemPair(): Promise<ItemPair> {
  return request('/v1/tune/item-pair')
}

export function tunePick(winner: string, loser: string, ms: number): Promise<{ count: number; target: number }> {
  return request('/v1/tune/picks', { method: 'POST', body: JSON.stringify({ winner, loser, ms: Math.round(ms) }) })
}
