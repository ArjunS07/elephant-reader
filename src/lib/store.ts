import { reactive, ref } from 'vue'
import * as api from '../api.ts'
import type { Folder, FeedResponse, Highlight, HighlightGroup, OpenMode, RowModel, Source, UserItemState, UserPreferences } from '../types.ts'
import type { Answer } from './loaded.ts'
import { applyPrefs, defaultPrefs, PREFS_KEY, sanitizePrefs } from './preferences.ts'
import { can, nextState, patchFor, toggle, type Action, type ListId } from './shelf.ts'

const EMPTY: UserItemState = { inLater: false, savedAt: null, readAt: null, readProgress: 0, favoritedAt: null, trashedAt: null }

const prefs = ref<UserPreferences>(savedPrefs())
const sources = ref<Source[]>([])
const folders = ref<Folder[]>([])
// The folder the feed showed last, so Back from an article opened by link returns to it.
const lastFolder = ref('')
const ready = ref(false)
const sourcesError = ref('')
const states = reactive<Record<string, UserItemState>>({})
const highlights = reactive<Record<string, Highlight[]>>({})
const feedCache = new Map<string, Answer<FeedResponse>>()
// Later and Read keep their last result across visits, like feedCache, so
// coming back from an article shows the list at once and at your place.
const listCache = new Map<string, Answer<RowModel[]>>()
const highlightCache = new Map<string, Answer<HighlightGroup[]>>()
// The list you opened an article from, in the order you saw it, for the
// reader's next and previous.
export interface NavEntry { id: string; title: string; openMode: OpenMode }
const navLists = reactive<Partial<Record<ListId, NavEntry[]>>>({})
const dirtyStates = new Set<string>()
const dirtyHighlights = new Set<string>()
const noteTimers: Record<string, number> = {}
const pendingHighlightPatches: Record<string, Partial<Pick<Highlight, 'note' | 'color'>>> = {}
// The item trashed last, for the Undo bar. Cleared after a few seconds.
interface TrashedNotice { id: string; title: string }
const lastTrashed = ref<TrashedNotice | null>(null)
let trashTimer = 0
let initialized = false
let preferenceTimer = 0
let preferenceRevision = 0

applyPrefs(prefs.value)

// The last preferences this browser saw, so the first paint already uses
// them; the server's copy replaces them once it loads.
function savedPrefs(): UserPreferences {
  try {
    const raw = localStorage.getItem(PREFS_KEY)
    if (raw) return sanitizePrefs(JSON.parse(raw))
  } catch {
    // Fall through to the defaults.
  }
  return { ...defaultPrefs }
}

async function initialize() {
  if (initialized) return
  initialized = true
  const results = await Promise.allSettled([api.preferences(), api.sources(), api.folders()])
  const prefResult = results[0]
  const sourceResult = results[1]
  if (results[2].status === 'fulfilled') folders.value = results[2].value
  if (prefResult.status === 'fulfilled') {
    prefs.value = sanitizePrefs(prefResult.value)
    applyPrefs(prefs.value)
  }
  if (sourceResult.status === 'fulfilled') sources.value = sourceResult.value
  else sourcesError.value = String((sourceResult.reason as Error)?.message ?? '')
  ready.value = true
}

function rememberStates(entries: Array<[string, UserItemState]>) {
  for (const [id, state] of entries) {
    if (!dirtyStates.has(id)) states[id] = state
  }
}

function stateFor(id: string, fallback: UserItemState): UserItemState {
  return states[id] ?? fallback
}

function settleState(id: string, previous: UserItemState, promise: Promise<UserItemState>) {
  promise
    .then((server) => {
      states[id] = server
    })
    .catch(() => {
      states[id] = previous
    })
    .finally(() => dirtyStates.delete(id))
}

function updateState(
  id: string,
  patch: Partial<UserItemState>,
  serverPatch?: api.StatePatch,
) {
  const previous = states[id] ?? EMPTY
  states[id] = { ...previous, ...patch }
  dirtyStates.add(id)
  const requestPatch = serverPatch ?? {
    ...(patch.inLater === undefined ? {} : { inLater: patch.inLater }),
    ...(patch.readAt === undefined ? {} : { readAt: patch.readAt }),
    ...(patch.readProgress === undefined ? {} : { readProgress: patch.readProgress }),
  }
  settleState(id, previous, api.patchState(id, requestPatch))
}

// Every state change goes through here, so no surface can offer or perform
// an action the item doesn't take (a trashed item only restores).
function perform(id: string, action: Action, fallback: UserItemState = EMPTY): boolean {
  const current = states[id] ?? fallback
  if (!can(current, action)) return false
  const now = new Date().toISOString()
  updateState(id, nextState(current, action, now), patchFor(action, now))
  if (action === 'trash') noteTrashed(id)
  if (action === 'restore' && lastTrashed.value?.id === id) dismissTrashed()
  return true
}

const titles: Record<string, string> = {}

function noteTrashed(id: string) {
  lastTrashed.value = { id, title: titles[id] ?? '' }
  window.clearTimeout(trashTimer)
  trashTimer = window.setTimeout(() => { lastTrashed.value = null }, 6000)
}

const markRead = (id: string) => perform(id, 'read')
const markUnread = (id: string) => perform(id, 'unread')
const saveLater = (id: string) => perform(id, 'later')
const removeLater = (id: string) => perform(id, 'unlater')
const restoreItem = (id: string) => perform(id, 'restore')
const toggleFavorite = (id: string) => {
  const action = toggle(states[id] ?? EMPTY, 'favorite', 'unfavorite')
  return action ? perform(id, action) : false
}

// Trashing hides an item everywhere but Trash. The rest of its state stays,
// so restoring it puts it back where it was, Later included.
function trashItem(id: string, title = '') {
  titles[id] = title
  return perform(id, 'trash')
}

function dismissTrashed() {
  window.clearTimeout(trashTimer)
  lastTrashed.value = null
}

function setProgress(id: string, value: number) {
  const progress = Math.min(1, Math.max(0, value))
  const current = states[id] ?? EMPTY
  if (Math.abs(current.readProgress - progress) < 0.004) return
  updateState(id, { readProgress: progress })
}

function hydrateHighlights(id: string, list: Highlight[]) {
  if (!dirtyHighlights.has(id)) highlights[id] = list
}

function addHighlight(input: Omit<Highlight, 'id' | 'createdAt' | 'updatedAt'>): Highlight {
  const now = new Date().toISOString()
  const highlight: Highlight = { ...input, id: crypto.randomUUID(), createdAt: now, updatedAt: now }
  dirtyHighlights.add(input.itemId)
  highlights[input.itemId] = [...(highlights[input.itemId] ?? []), highlight]
  api.createHighlight(input.itemId, highlight)
    .then((saved) => {
      highlights[input.itemId] = (highlights[input.itemId] ?? []).map((entry) => entry.id === highlight.id ? saved : entry)
    })
    .catch(() => {
      highlights[input.itemId] = (highlights[input.itemId] ?? []).filter((entry) => entry.id !== highlight.id)
    })
    .finally(() => {
      if (!noteTimers[highlight.id]) dirtyHighlights.delete(input.itemId)
    })
  return highlight
}

function updateHighlight(id: string, patch: Partial<Pick<Highlight, 'note' | 'color'>>) {
  const itemId = Object.keys(highlights).find((key) => highlights[key]?.some((entry) => entry.id === id))
  if (!itemId) return
  dirtyHighlights.add(itemId)
  highlights[itemId] = highlights[itemId]!.map((entry) => entry.id === id
    ? { ...entry, ...patch, updatedAt: new Date().toISOString() }
    : entry)
  window.clearTimeout(noteTimers[id])
  pendingHighlightPatches[id] = { ...pendingHighlightPatches[id], ...patch }
  noteTimers[id] = window.setTimeout(() => {
    delete noteTimers[id]
    const pending = pendingHighlightPatches[id] ?? {}
    delete pendingHighlightPatches[id]
    api.patchHighlight(id, pending).catch(() => undefined).finally(() => dirtyHighlights.delete(itemId))
  }, 280)
}

function deleteHighlight(id: string) {
  const itemId = Object.keys(highlights).find((key) => highlights[key]?.some((entry) => entry.id === id))
  if (!itemId) return
  const removed = highlights[itemId]!.find((entry) => entry.id === id)
  dirtyHighlights.add(itemId)
  highlights[itemId] = highlights[itemId]!.filter((entry) => entry.id !== id)
  window.clearTimeout(noteTimers[id])
  delete noteTimers[id]
  delete pendingHighlightPatches[id]
  api.deleteHighlight(id)
    .catch(() => {
      if (removed) highlights[itemId] = [...(highlights[itemId] ?? []), removed]
    })
    .finally(() => dirtyHighlights.delete(itemId))
}

function setPrefs(patch: Partial<UserPreferences>) {
  prefs.value = sanitizePrefs({ ...prefs.value, ...patch })
  applyPrefs(prefs.value)
  const revision = ++preferenceRevision
  window.clearTimeout(preferenceTimer)
  preferenceTimer = window.setTimeout(() => {
    const snapshot = { ...prefs.value }
    api.patchPreferences(snapshot)
      .then((saved) => {
        if (revision !== preferenceRevision) return
        prefs.value = sanitizePrefs(saved)
        applyPrefs(prefs.value)
      })
      .catch(() => undefined)
  }, 160)
}

async function reloadSources() {
  sources.value = await api.sources()
  sourcesError.value = ''
}

async function reloadFolders() {
  folders.value = await api.folders()
}

async function toggleSource(id: string) {
  const source = sources.value.find((entry) => entry.id === id)
  if (!source) return
  const next = await api.patchSource(id, { enabled: !source.enabled })
  sources.value = sources.value.map((entry) => entry.id === id ? next : entry)
}

// rankSource marks a source "more" or "less" for the Mixed feed; the same
// mark again clears it.
async function rankSource(id: string, rank: 'more' | 'less') {
  const source = sources.value.find((entry) => entry.id === id)
  if (!source) return
  const config = { ...(source.config ?? {}) }
  if (config.rank === rank) delete config.rank
  else config.rank = rank
  const next = await api.patchSource(id, { config })
  sources.value = sources.value.map((entry) => entry.id === id ? next : entry)
}

function setNav(list: ListId, rows: RowModel[]) {
  navLists[list] = rows.map((row) => ({ id: row.item.id, title: row.item.title, openMode: row.item.openMode }))
}

// The Undo bar's state, without loading the library: the app shell uses it
// before sign-in.
export function useTrashNotice() {
  return { lastTrashed, restoreItem, dismissTrashed }
}

export function useLibrary() {
  void initialize()
  return {
    prefs,
    sources,
    folders,
    lastFolder,
    reloadFolders,
    ready,
    sourcesError,
    states,
    highlights,
    feedCache,
    listCache,
    highlightCache,
    navLists,
    setNav,
    rememberStates,
    stateFor,
    perform,
    markRead,
    markUnread,
    toggleFavorite,
    saveLater,
    removeLater,
    trashItem,
    restoreItem,
    lastTrashed,
    dismissTrashed,
    setProgress,
    hydrateHighlights,
    addHighlight,
    updateHighlight,
    deleteHighlight,
    setPrefs,
    reloadSources,
    toggleSource,
    rankSource,
  }
}
