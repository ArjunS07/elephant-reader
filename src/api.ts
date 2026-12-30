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
  const response = await fetch(path, { ...init, headers, credentials: 'same-origin' })
  if (response.status === 401 && !path.startsWith('/v1/session')) {
    window.dispatchEvent(new Event(UNAUTHORIZED))
  }
  if (response.status === 204) return undefined as T
  const text = await response.text()
  const body = text ? (JSON.parse(text) as { error?: string }) : {}
  if (!response.ok) throw new ApiError(response.status, body.error || response.statusText)
  return body as T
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

export function feed(query: { day?: string; folder?: string; sourceId?: string; order?: FeedOrder }): Promise<FeedResponse> {
  const params = new URLSearchParams()
  if (query.day) params.set('day', query.day)
  if (query.order === 'mixed') params.set('order', 'mixed')
  if (query.folder && query.folder !== 'All') params.set('folder', query.folder)
  if (query.sourceId) params.set('sourceId', query.sourceId)
  const suffix = params.size ? `?${params}` : ''
  return request(`/v1/feed${suffix}`)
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

export function later(): Promise<RowModel[]> {
  return request<{ items: RowModel[] }>('/v1/later').then((body) => body.items)
}

// favorites lists favorited items, read or not, and searches within them.
export type SearchScope = 'read' | 'all' | 'favorites' | 'trash'

export function read(q = '', scope: SearchScope = 'read', limit = 80): Promise<RowModel[]> {
  const params = new URLSearchParams({ limit: String(limit) })
  if (q.trim()) params.set('q', q.trim())
  if (scope === 'favorites' || scope === 'trash') params.set('scope', scope)
  else if (q.trim() && scope === 'all') params.set('scope', 'all')
  return request<{ items: RowModel[] }>(`/v1/read?${params}`).then((body) => body.items)
}

// Highlighted articles, the most recently highlighted first, each with its
// highlights in reading order. q searches titles, authors, quotes and notes.
export function highlights(q = '', color: HighlightColor | null = null, limit = 120): Promise<HighlightGroup[]> {
  const params = new URLSearchParams({ limit: String(limit) })
  if (q.trim()) params.set('q', q.trim())
  if (color) params.set('color', color)
  return request<{ groups: HighlightGroup[] }>(`/v1/highlights?${params}`).then((body) => body.groups)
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

export type StatePatch = Partial<Pick<UserItemState, 'inLater' | 'readAt' | 'readProgress'>> & { favorite?: boolean; trash?: boolean }

export function patchState(id: string, patch: StatePatch): Promise<UserItemState> {
  return request(`/v1/items/${id}/state`, { method: 'PATCH', body: JSON.stringify(patch) })
}

export function createHighlight(itemId: string, highlight: Omit<Highlight, 'createdAt' | 'updatedAt'>): Promise<Highlight> {
  return request(`/v1/items/${itemId}/highlights`, { method: 'POST', body: JSON.stringify(highlight) })
}

export function patchHighlight(id: string, patch: Partial<Pick<Highlight, 'note' | 'color'>>): Promise<Highlight> {
  return request(`/v1/highlights/${id}`, { method: 'PATCH', body: JSON.stringify(patch) })
}

export function deleteHighlight(id: string): Promise<void> {
  return request(`/v1/highlights/${id}`, { method: 'DELETE' })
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

export function patchPreferences(patch: Partial<UserPreferences>): Promise<UserPreferences> {
  return request('/v1/preferences', { method: 'PATCH', body: JSON.stringify(patch) })
}

// Feed tuning: A/B choices between two orderings of a real day fit the
// Mixed ranker's settings.
export interface TuneKnobs { recency: number; quality: number; topic: number; source: number; pace: number; hnShare: number }
export interface TuneItem { id: string; title: string; source: string; sourceType: string; points?: number; publishedAt: string }
export interface TuneSlate { knobs: TuneKnobs; features: number[]; items: TuneItem[] }
export interface TunePair { day: string; changed: string[]; a: TuneSlate; b: TuneSlate; count: number; target: number }
export interface PickItem extends TuneItem { excerpt?: string }
export interface ItemPair { a: PickItem; b: PickItem; count: number; target: number }
export interface TuneStatus {
  picks: number
  count: number
  target: number
  knobs: TuneKnobs
  defaults: TuneKnobs
  weights?: Record<string, number>
  fittedAt?: string
  agreement?: number
  learned: Array<{ source: string; weight: number; preference?: string }> | null
}

export function tuneStatus(): Promise<TuneStatus> {
  return request('/v1/tune')
}

export function tunePair(): Promise<TunePair> {
  return request('/v1/tune/pair')
}

export function tuneChoose(pair: TunePair, choice: 'a' | 'b' | 'same', ms: number): Promise<{ count: number; target: number }> {
  return request('/v1/tune/choices', {
    method: 'POST',
    body: JSON.stringify({
      day: pair.day,
      knobsA: pair.a.knobs,
      knobsB: pair.b.knobs,
      featuresA: pair.a.features,
      featuresB: pair.b.features,
      itemsA: pair.a.items.map((item) => item.id),
      itemsB: pair.b.items.map((item) => item.id),
      choice,
      ms: Math.round(ms),
    }),
  })
}

// One-on-one picks: of two unread items, the one you'd rather read.
export function tuneItemPair(): Promise<ItemPair> {
  return request('/v1/tune/item-pair')
}

export function tunePick(winner: string, loser: string, ms: number): Promise<{ count: number; target: number }> {
  return request('/v1/tune/picks', { method: 'POST', body: JSON.stringify({ winner, loser, ms: Math.round(ms) }) })
}

export function tuneFit(): Promise<TuneStatus> {
  return request('/v1/tune/fit', { method: 'POST' })
}

export function tuneReset(): Promise<TuneStatus> {
  return request('/v1/tune/settings', { method: 'DELETE' })
}
