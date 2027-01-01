import { reactive, ref } from 'vue'
import * as api from '../api.ts'
import { askedAt, dated } from './asked.ts'
import type { Folder, FeedResponse, Highlight, HighlightColor, HighlightGroup, OpenMode, RowModel, Source, UserItemState, UserPreferences } from '../types.ts'
import { Changes, EMPTY, type HighlightEdit } from './changes.ts'
import type { Answer } from './loaded.ts'
import { applyPrefs, defaultPrefs, PREFS_KEY, sanitizePrefs } from './preferences.ts'
import { can, patchFor, toggle, type Action, type ListId } from './shelf.ts'

// Everything done here goes through this: saved in the browser at once, sent
// when it can be, and applied on top of every copy of the server's data.
const changes = new Changes({
  storage: localStorage,
  send: api.sendChanges,
  exclusive: async (run) => {
    if (navigator.locks) await navigator.locks.request('elephant-changes', run)
    else await run()
  },
})
const { states, highlights } = changes
window.addEventListener('online', () => changes.flush())
window.addEventListener('pagehide', () => changes.flush())
document.addEventListener('visibilitychange', () => changes.flush())
window.addEventListener('storage', (event) => {
  if (event.storageArea === localStorage) changes.refresh()
})

const prefs = ref<UserPreferences>(savedPrefs())
const sources = ref<Source[]>([])
const folders = ref<Folder[]>([])
// The folder the feed showed last, so Back from an article opened by link returns to it.
const lastFolder = ref('')
const ready = ref(false)
const sourcesError = ref('')
const feedCache = new Map<string, Answer<FeedResponse>>()
// Later and Read keep their last result across visits, like feedCache, so
// coming back from an article shows the list at once and at your place.
const listCache = new Map<string, Answer<RowModel[]>>()
const highlightCache = new Map<string, Answer<HighlightGroup[]>>()
// The list you opened an article from, in the order you saw it, for the
// reader's next and previous.
export interface NavEntry { id: string; title: string; openMode: OpenMode }
const navLists = reactive<Partial<Record<ListId, NavEntry[]>>>({})
// The item trashed last, for the Undo bar. Cleared after a few seconds.
interface TrashedNotice { id: string; title: string }
const lastTrashed = ref<TrashedNotice | null>(null)
let trashTimer = 0
let initialized = false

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
  changes.flush()
  const results = await Promise.allSettled([api.preferences(), api.sources(), api.folders()])
  const prefResult = results[0]
  const sourceResult = results[1]
  if (results[2].status === 'fulfilled') folders.value = results[2].value
  if (prefResult.status === 'fulfilled') {
    prefs.value = sanitizePrefs(changes.preferences(prefResult.value, askedAt(prefResult.value)))
    applyPrefs(prefs.value)
  }
  if (sourceResult.status === 'fulfilled') sources.value = sourceResult.value
  else sourcesError.value = String((sourceResult.reason as Error)?.message ?? '')
  ready.value = true
}

// Takes in the rows of an answer, and hands it back.
function remember<Row extends RowModel>(answer: Row[]): Row[] {
  changes.remember(answer, askedAt(answer))
  return answer
}

function rememberItem(detail: api.ItemDetail) {
  const asked = askedAt(detail)
  changes.remember([{ item: detail.item, source: detail.source, state: detail.state, highlightCount: detail.highlights.length }], asked)
  changes.rememberHighlights(detail.item.id, detail.highlights, asked)
}

function stateFor(id: string, fallback: UserItemState): UserItemState {
  return states[id] ?? fallback
}

// What a list shows now, from the rows last loaded for it. whole is false
// for a search.
function rowsIn(list: ListId, loaded: RowModel[], whole = true): RowModel[] {
  return changes.rowsIn(list, loaded, askedAt(loaded), whole)
}

function highlightGroups(loaded: HighlightGroup[], color: HighlightColor | null, whole: boolean): HighlightGroup[] {
  return changes.groups(loaded, askedAt(loaded), color, whole)
}

// Takes in a day of the feed, and returns it as feedCache keeps it. Rows it lost to a change made here stay in
// it, hidden, so undoing that shows them again.
function rememberFeed(key: string, answer: FeedResponse): FeedResponse {
  const asked = askedAt(answer)
  changes.remember(answer.items, asked)
  const previous = feedCache.get(key)?.value
  const items = previous?.day === answer.day ? changes.keeping(previous.items, answer.items, asked) : answer.items
  return dated({ ...answer, items: dated(items, asked) }, asked)
}

// Every state change goes through here, so no surface can offer or perform
// an action the item doesn't take (a trashed item only restores).
function perform(id: string, action: Action, fallback: UserItemState = EMPTY): boolean {
  const current = states[id] ?? fallback
  if (!can(current, action)) return false
  changes.change(id, patchFor(action, new Date().toISOString()), current)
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
  changes.change(id, { readProgress: progress }, current)
}

function addHighlight(input: Omit<Highlight, 'id' | 'createdAt' | 'updatedAt'>): Highlight {
  const now = new Date().toISOString()
  const highlight: Highlight = { ...input, id: crypto.randomUUID(), createdAt: now, updatedAt: now }
  changes.addHighlight(highlight)
  return highlight
}

const updateHighlight = (highlight: Highlight, edit: HighlightEdit) => changes.editHighlight(highlight, edit)
const deleteHighlight = (highlight: Highlight) => changes.removeHighlight(highlight)
const restoreHighlight = (highlight: Highlight) => changes.addHighlight(highlight)

function setPrefs(patch: Partial<UserPreferences>) {
  prefs.value = sanitizePrefs({ ...prefs.value, ...patch })
  applyPrefs(prefs.value)
  const fields = Object.keys(patch) as Array<keyof UserPreferences>
  changes.setPreferences(Object.fromEntries(fields.map((field) => [field, prefs.value[field]])))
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

// Signing in sends what waited for it. Signing out sends what it can, then
// leaves nothing behind.
export const sendChanges = () => changes.flushed()
export const clearChanges = () => changes.clear()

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
    remember,
    rememberItem,
    rememberFeed,
    rowsIn,
    highlightGroups,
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
    addHighlight,
    updateHighlight,
    deleteHighlight,
    restoreHighlight,
    setPrefs,
    reloadSources,
    toggleSource,
    rankSource,
  }
}
