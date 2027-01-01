// The library model: which lists an item belongs to, what each list sorts
// by, which marks a row needs there, and what each action does. The server
// (internal/shelf) and ElephantKit (Shelf.swift) carry the same model, and
// spec/library.json, generated from the server's real queries, keeps the
// three in step (npm test). See docs/library-model.md.
import type { RowModel, UserItemState } from '../types.ts'

export type ListId = 'feed' | 'later' | 'read' | 'favorites' | 'trash' | 'search' | 'highlights'
export type Facet = 'read' | 'later' | 'favorite' | 'trashed'
export type Facets = Record<Facet, boolean>
export type Action = 'read' | 'unread' | 'later' | 'unlater' | 'favorite' | 'unfavorite' | 'trash' | 'restore'
type SortKey = 'publishedAt' | 'savedAt' | 'readAt' | 'favoritedAt' | 'trashedAt' | 'highlightedAt'

export const ACTIONS: Action[] = ['read', 'unread', 'later', 'unlater', 'favorite', 'unfavorite', 'trash', 'restore']
const FACETS: Facet[] = ['read', 'later', 'favorite', 'trashed']

interface ListSpec {
  title: string
  sortKey: SortKey
  member: (f: Facets) => boolean
}

// Each list says only who belongs and what it sorts by; everything a row
// shows there is derived from that.
export const LISTS: Record<ListId, ListSpec> = {
  feed: { title: 'Feed', sortKey: 'publishedAt', member: (f) => !f.trashed },
  later: { title: 'Later', sortKey: 'savedAt', member: (f) => f.later && !f.trashed },
  read: { title: 'Read', sortKey: 'readAt', member: (f) => f.read && !f.trashed },
  favorites: { title: 'Favorites', sortKey: 'favoritedAt', member: (f) => f.favorite && !f.trashed },
  trash: { title: 'Trash', sortKey: 'trashedAt', member: (f) => f.trashed },
  search: { title: 'Search', sortKey: 'publishedAt', member: (f) => !f.trashed },
  highlights: { title: 'Highlights', sortKey: 'highlightedAt', member: (f) => !f.trashed },
}

export function facets(state: UserItemState): Facets {
  return { read: state.readAt != null, later: state.inLater, favorite: state.favoritedAt != null, trashed: state.trashedAt != null }
}

// Every state that can exist: Read and Later exclude each other.
export function validStates(): Facets[] {
  const out: Facets[] = []
  for (let bits = 0; bits < 16; bits++) {
    const f = { read: !!(bits & 1), later: !!(bits & 2), favorite: !!(bits & 4), trashed: !!(bits & 8) }
    if (!(f.read && f.later)) out.push(f)
  }
  return out
}

const fixedCache = new Map<ListId, Partial<Facets>>()

// The facets that have the same value on every row the list can hold.
export function fixed(list: ListId): Partial<Facets> {
  const cached = fixedCache.get(list)
  if (cached) return cached
  const members = validStates().filter(LISTS[list].member)
  const out: Partial<Facets> = {}
  for (const facet of FACETS) {
    const values = new Set(members.map((f) => f[facet]))
    if (values.size === 1) out[facet] = [...values][0]
  }
  fixedCache.set(list, out)
  return out
}

// A row marks a facet (dimmed when read, a star, a bookmark) only where it
// can differ from the rows around it.
export function showsMark(list: ListId, facet: Facet): boolean {
  return fixed(list)[facet] === undefined
}

// Excerpts help decide what to read; a list of things already read drops them.
export function showsExcerpt(list: ListId): boolean {
  return fixed(list).read !== true
}

// The time a row shows is the one its list sorts by.
export function sortTime(list: ListId, row: RowModel & { highlightedAt?: string }): string {
  const key = LISTS[list].sortKey
  const value = key === 'publishedAt' ? null : key === 'highlightedAt' ? row.highlightedAt : row.state[key]
  return value ?? row.item.publishedAt
}

export function inList(list: ListId, state: UserItemState): boolean {
  return LISTS[list].member(facets(state))
}

// What an action does. A trashed item is frozen: only Restore, or saving it
// to Later (which restores it), changes it. The server applies the same rule.
export function applyFacets(f: Facets, action: Action): Facets {
  if (f.trashed && action !== 'restore' && action !== 'later') return f
  switch (action) {
    case 'read': return { ...f, read: true, later: false }
    case 'unread': return { ...f, read: false }
    case 'later': return { ...f, later: true, read: false, trashed: false }
    case 'unlater': return { ...f, later: false }
    case 'favorite': return { ...f, favorite: true }
    case 'unfavorite': return { ...f, favorite: false }
    case 'trash': return { ...f, trashed: true }
    case 'restore': return { ...f, trashed: false }
  }
}

function same(a: Facets, b: Facets) {
  return FACETS.every((facet) => a[facet] === b[facet])
}

// The actions any surface may offer: those that change the item. A trashed
// item offers Restore alone.
export function available(state: UserItemState): Action[] {
  const f = facets(state)
  if (f.trashed) return ['restore']
  return ACTIONS.filter((action) => action !== 'restore' && !same(applyFacets(f, action), f))
}

export function can(state: UserItemState, action: Action): boolean {
  return available(state).includes(action)
}

// The action takes the item out of the list it's in.
export function leaves(list: ListId, state: UserItemState, action: Action): boolean {
  const f = facets(state)
  return LISTS[list].member(f) && !LISTS[list].member(applyFacets(f, action))
}

// A change to an item's state: only the fields set here change. readAt may
// be null, which marks the item unread.
export interface StatePatch {
  inLater?: boolean
  readAt?: string | null
  readProgress?: number
  favorite?: boolean
  trash?: boolean
}

// The patch that performs an action.
export function patchFor(action: Action, now: string): StatePatch {
  switch (action) {
    case 'read': return { readAt: now }
    case 'unread': return { readAt: null }
    case 'later': return { inLater: true, readAt: null }
    case 'unlater': return { inLater: false }
    case 'favorite': return { favorite: true }
    case 'unfavorite': return { favorite: false }
    case 'trash': return { trash: true }
    case 'restore': return { trash: false }
  }
}

// The state after a patch, by the server's rules (PatchState).
export function applyPatch(state: UserItemState, patch: StatePatch, now: string): UserItemState {
  const next = { ...state }
  // A trashed item is frozen: only restoring it, or saving it to Later,
  // which restores it, changes it. Its reading position still moves.
  const frozen = state.trashedAt != null && patch.trash !== false && patch.inLater !== true
  const { inLater, readAt, favorite } = frozen ? {} as StatePatch : patch
  if (favorite !== undefined) next.favoritedAt = favorite ? state.favoritedAt ?? now : null
  if (inLater !== undefined) {
    next.inLater = inLater
    next.savedAt = inLater ? state.savedAt ?? now : null
    if (inLater) next.trashedAt = null
  }
  if (readAt !== undefined) next.readAt = readAt
  if (patch.trash !== undefined) next.trashedAt = patch.trash ? state.trashedAt ?? now : null
  if (patch.readProgress !== undefined) next.readProgress = patch.readProgress
  // Read and Later exclude each other; the change decides.
  if (next.inLater && next.readAt != null) {
    if (inLater && readAt == null) next.readAt = null
    else Object.assign(next, { inLater: false, savedAt: null })
  }
  return next
}

// The state after an action, with timestamps.
export function nextState(state: UserItemState, action: Action, now: string): UserItemState {
  return applyPatch(state, patchFor(action, now), now)
}

// The pair of actions a toggle (a key, a button) switches between.
export function toggle(state: UserItemState, on: Action, off: Action): Action | null {
  if (can(state, on)) return on
  if (can(state, off)) return off
  return null
}

export function isListId(value: unknown): value is ListId {
  return typeof value === 'string' && value in LISTS
}
