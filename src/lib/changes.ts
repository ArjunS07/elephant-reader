// What was done in this browser, in order: changes waiting to be sent, and
// those the server has taken, kept because older copies of its data don't
// have them yet.
//
// Everything the app shows is a copy of the server's data, asked for at some
// moment, plus this log: the changes that copy is too old to include are
// applied on top. It is the same rule for a list that just loaded and for
// one the service worker kept last week. Being offline is not an error, only
// a wait. ElephantKit (Changes.swift) does the same. See "Changes" in
// docs/library-model.md.
import { reactive, ref } from 'vue'
import type { Highlight, HighlightColor, HighlightGroup, RowModel, UserItemState, UserPreferences } from '../types.ts'
import { applyPatch, inList, sortTime, type ListId, type StatePatch } from './shelf.ts'

// One thing you did, as POST /v1/changes takes it.
export type Change =
  | { state: { itemId: string; patch: StatePatch } }
  | { addHighlight: { highlight: Highlight } }
  | { editHighlight: { id: string; itemId: string } & HighlightEdit }
  | { removeHighlight: { id: string; itemId: string } }
  | { preferences: { patch: Partial<UserPreferences> } }

export type HighlightEdit = Partial<Pick<Highlight, 'note' | 'color'>>

// age is how many seconds ago the change was made, which holds even if this
// computer's clock is wrong.
export interface OutgoingChange { age: number; change: Change }
export interface ChangeResult { status: number; error?: string; state?: UserItemState }

interface Entry {
  change: Change
  made: number
  // When the server took it. Unset while it waits.
  settled?: number
  // For a state change, the item as the server last had it, so a list can
  // show one it didn't load: saved to Later on a plane, say.
  row?: RowModel
  asked?: number
}

interface Options {
  storage: Pick<Storage, 'getItem' | 'setItem' | 'removeItem' | 'key' | 'length'>
  send: (changes: OutgoingChange[]) => Promise<ChangeResult[]>
  // Runs one sender at a time across every tab.
  exclusive?: (run: () => Promise<void>) => Promise<void>
  now?: () => number
}

export const EMPTY: UserItemState = { inLater: false, savedAt: null, readAt: null, readProgress: 0, favoritedAt: null, trashedAt: null }

// Each change has its own key, so tabs never overwrite each other's.
const PREFIX = 'elephant.change.'
const BATCH = 100
const KEEP = 300
const KEEP_MS = 60 * 86_400_000
const WAITING = Number.POSITIVE_INFINITY

export class Changes {
  // The newest state of every item seen.
  readonly states = reactive<Record<string, UserItemState>>({})
  // The highlights of every article opened.
  readonly highlights = reactive<Record<string, Highlight[]>>({})

  // Items moved between lists here, and when the server took it.
  private readonly moved = reactive<Record<string, number>>({})
  private readonly highlightRevision = ref(0)
  // The log, by key. Keys sort by when the change was first made.
  private entries = new Map<string, Entry>()
  private raw = new Map<string, string>()
  // Changes that didn't fit in storage; they last as long as the page.
  private readonly unsaved = new Set<string>()
  private readonly base = new Map<string, { state: UserItemState; asked: number }>()
  private readonly rows = new Map<string, RowModel>()
  private readonly baseHighlights = new Map<string, { list: Highlight[]; asked: number }>()
  private lastOrder = 0
  private worker: Promise<void> | null = null
  private timer: ReturnType<typeof setTimeout> | undefined
  private failures = 0
  private readonly options: Options

  constructor(options: Options) {
    this.options = options
    this.refresh()
  }

  private now() {
    return this.options.now?.() ?? Date.now()
  }

  // ---- The server's copies ------------------------------------------------

  // Takes in rows from an answer. An old one never replaces a newer one, and
  // what you did since it was asked for still applies.
  remember(rows: RowModel[], asked: number) {
    for (const row of rows) {
      const id = row.item.id
      if ((this.base.get(id)?.asked ?? -1) > asked) continue
      this.base.set(id, { state: row.state, asked })
      this.rows.set(id, light(row, this.rows.get(id)))
      this.publish(id)
    }
  }

  rememberHighlights(item: string, list: Highlight[], asked: number) {
    if ((this.baseHighlights.get(item)?.asked ?? -1) > asked) return
    this.baseHighlights.set(item, { list, asked })
    this.publishHighlights(item)
  }

  private publish(id: string) {
    const base = this.base.get(id)
    if (!base) return
    let state = base.state
    for (const entry of this.entries.values()) {
      if (!('state' in entry.change) || entry.change.state.itemId !== id || !missing(entry, base.asked)) continue
      state = applyPatch(state, entry.change.state.patch, iso(entry.made))
    }
    // Every row and button watches this, so it changes only when it must.
    if (JSON.stringify(this.states[id]) !== JSON.stringify(state)) this.states[id] = { ...state }
  }

  private publishHighlights(item: string) {
    const base = this.baseHighlights.get(item)
    if (base) this.highlights[item] = this.replayHighlights(item, base.list, base.asked)
  }

  private replayHighlights(item: string, list: Highlight[], asked: number): Highlight[] {
    let out = [...list]
    for (const entry of this.entries.values()) {
      if (!missing(entry, asked)) continue
      const change = entry.change
      if ('addHighlight' in change) {
        const { highlight } = change.addHighlight
        if (highlight.itemId === item && !out.some((known) => known.id === highlight.id)) out.push(highlight)
      } else if ('editHighlight' in change) {
        const { id, itemId, ...edit } = change.editHighlight
        if (itemId === item) out = out.map((known) => known.id === id ? { ...known, ...edit } : known)
      } else if ('removeHighlight' in change) {
        const { id } = change.removeHighlight
        out = out.filter((known) => known.id !== id)
      }
    }
    return out
  }

  preferences(prefs: UserPreferences, asked: number): UserPreferences {
    let out = prefs
    for (const entry of this.entries.values()) {
      if ('preferences' in entry.change && missing(entry, asked)) out = { ...out, ...entry.change.preferences.patch }
    }
    return out
  }

  // ---- Lists ----------------------------------------------------------------

  // The rows a list shows: those the server sent that still belong, and
  // those moved into it here since. whole is false for a search, where only
  // the server can say what else matches.
  rowsIn(list: ListId, fetched: RowModel[], asked: number, whole = true): RowModel[] {
    const live = (row: RowModel) => ({ ...row, state: this.states[row.item.id] ?? row.state })
    const out = fetched.map(live).filter((row) => inList(list, row.state))
    // Every item belongs in the feed, but on its own day and folder.
    if (!whole || list === 'feed' || list === 'search' || list === 'highlights') return out
    const listed = new Set(fetched.map((row) => row.item.id))
    const date = (row: RowModel) => Date.parse(sortTime(list, row))
    const added = Object.entries(this.moved)
      .filter(([id, at]) => at > asked && !listed.has(id))
      .flatMap(([id]) => this.rows.get(id) ?? [])
      .map(live)
      .filter((row) => inList(list, row.state))
      .sort((a, b) => date(b) - date(a))
    for (const row of added) {
      const index = out.findIndex((other) => date(other) < date(row))
      out.splice(index < 0 ? out.length : index, 0, row)
    }
    return out
  }

  // A list's new rows, with the ones it lost to a change made here kept in
  // their place. They stay hidden while they don't belong, and undoing the
  // change shows them again. For the feed, whose other rows only the server
  // can place.
  keeping(previous: RowModel[], next: RowModel[], asked: number): RowModel[] {
    const out = [...next]
    const listed = new Set(next.map((row) => row.item.id))
    let after = ''
    for (const row of previous) {
      const id = row.item.id
      const at = this.moved[id]
      if (!listed.has(id) && at !== undefined && (at > asked || this.states[id]?.trashedAt)) {
        out.splice(out.findIndex((other) => other.item.id === after) + 1, 0, row)
        listed.add(id)
      }
      after = id
    }
    return out
  }

  // The highlights list: new ones join their article, or bring it to the
  // top, and an article whose last highlight went leaves.
  groups(fetched: HighlightGroup[], asked: number, color: HighlightColor | null = null, whole = true): HighlightGroup[] {
    void this.highlightRevision.value
    const groups = [...fetched]
    if (whole) {
      const listed = new Set(fetched.map((group) => group.item.id))
      for (const entry of this.entries.values()) {
        if (!('addHighlight' in entry.change) || !missing(entry, asked)) continue
        const id = entry.change.addHighlight.highlight.itemId
        const row = this.rows.get(id)
        if (!row || listed.has(id)) continue
        listed.add(id)
        groups.push({ ...row, highlights: [], highlightedAt: '' })
      }
    }
    return groups
      .filter((group) => !(this.states[group.item.id] ?? group.state).trashedAt)
      .map((group) => {
        const known = new Set(group.highlights.map((entry) => entry.id))
        const highlights = this.replayHighlights(group.item.id, group.highlights, asked)
          .filter((entry) => (!color || entry.color === color) && (whole || known.has(entry.id)))
        const highlightedAt = [group.highlightedAt, ...highlights.map((entry) => entry.createdAt)]
          .reduce((a, b) => (Date.parse(b) || 0) > (Date.parse(a) || 0) ? b : a)
        return { ...group, highlights, highlightedAt }
      })
      .filter((group) => group.highlights.length > 0)
      .sort((a, b) => Date.parse(b.highlightedAt) - Date.parse(a.highlightedAt))
  }

  // ---- Changing -------------------------------------------------------------

  // Changes an item's state. fallback is the state shown for an item that
  // hasn't come in any answer yet.
  change(id: string, patch: StatePatch, fallback: UserItemState = EMPTY) {
    if (!this.base.has(id)) this.base.set(id, { state: fallback, asked: 0 })
    this.record({ state: { itemId: id, patch } })
  }

  addHighlight(highlight: Highlight) {
    this.record({ addHighlight: { highlight } })
  }

  editHighlight(highlight: Highlight, edit: HighlightEdit) {
    this.record({ editHighlight: { id: highlight.id, itemId: highlight.itemId, ...edit } }, 280)
  }

  removeHighlight(highlight: Highlight) {
    this.record({ removeHighlight: { id: highlight.id, itemId: highlight.itemId } })
  }

  setPreferences(patch: Partial<UserPreferences>) {
    this.record({ preferences: { patch } }, 160)
  }

  // Saves a change, then sends it: at once, or after a pause while you type
  // or drag a slider.
  private record(change: Change, pause = 0) {
    this.refresh()
    const now = this.now()
    const last = [...this.entries].filter(([, entry]) => subject(entry.change) === subject(change)).at(-1)
    const merged = last && last[1].settled === undefined ? merge(last[1].change, change) : null
    if (last && merged) {
      // If that one is on its way, settling it finds it changed and sends it again.
      this.write(last[0], { ...last[1], change: merged, made: now })
    } else {
      this.lastOrder = Math.max(now, this.lastOrder + 1)
      const entry: Entry = { change, made: now }
      if ('state' in change) {
        const id = change.state.itemId
        const row = this.rows.get(id)
        const base = this.base.get(id)
        if (row && base) Object.assign(entry, { row: { ...row, state: base.state }, asked: base.asked })
      }
      this.write(`${PREFIX}${this.lastOrder}-${Math.random().toString(36).slice(2, 8)}`, entry)
    }
    this.show(change)
    if (pause) this.schedule(pause)
    else this.flush()
  }

  // Brings what is on screen up to date with a change added or removed.
  private show(change: Change) {
    if ('state' in change) {
      const id = change.state.itemId
      let at: number | undefined
      for (const entry of this.entries.values()) {
        if ('state' in entry.change && entry.change.state.itemId === id && !isProgress(entry.change)) at = entry.settled ?? WAITING
      }
      if (at === undefined) delete this.moved[id]
      else if (this.moved[id] !== at) this.moved[id] = at
      this.publish(id)
    } else if (!('preferences' in change)) {
      this.highlightRevision.value++
      this.publishHighlights('addHighlight' in change ? change.addHighlight.highlight.itemId : 'editHighlight' in change ? change.editHighlight.itemId : change.removeHighlight.itemId)
    }
  }

  // ---- Sending --------------------------------------------------------------

  get hasPending() {
    for (const entry of this.entries.values()) if (entry.settled === undefined) return true
    return false
  }

  // Sends what is waiting, oldest first. Runs after every change; the app
  // calls it when the network returns and when its tab comes back too.
  flush() {
    void this.flushed()
  }

  // Sends what is waiting, and resolves when that is done or has failed.
  flushed(): Promise<void> {
    if (this.worker || !this.hasPending) return this.worker ?? Promise.resolve()
    clearTimeout(this.timer)
    const exclusive = this.options.exclusive ?? ((run) => run())
    this.worker = exclusive(() => this.sendPending())
      .then(() => {
        this.failures = 0
        // Something changed just as this finished.
        queueMicrotask(() => this.flush())
      })
      .catch((reason: { status?: number }) => {
        // Signed out: the app asks for the passphrase, and the changes wait.
        if (reason?.status === 401) return
        // Offline, or the server is down. The network returning sends at
        // once; this covers a server that was only asleep.
        this.schedule(Math.min(300_000, 5000 * 2 ** Math.min(this.failures++, 6)))
      })
      .finally(() => { this.worker = null })
    return this.worker
  }

  private schedule(ms: number) {
    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.flush(), ms)
  }

  private async sendPending() {
    for (;;) {
      // Another tab may have sent some, or added more.
      this.refresh()
      const batch = [...this.entries].filter(([, entry]) => entry.settled === undefined).slice(0, BATCH)
      if (!batch.length) return
      const now = this.now()
      const results = await this.options.send(batch.map(([, entry]) => ({ age: Math.max(0, now - entry.made) / 1000, change: entry.change })))
      this.refresh()
      const settled = this.now()
      batch.slice(0, results.length).forEach(([key, sent], index) => this.settle(key, sent, results[index]!, settled))
      this.prune(settled)
      // The server stopped partway: the rest goes again later.
      if (results.length < batch.length) throw new Error('unfinished')
    }
  }

  private settle(key: string, sent: Entry, result: ChangeResult, now: number) {
    const taken = result.status >= 200 && result.status < 300
    const entry = this.entries.get(key)
    if ('state' in sent.change && result.state) {
      const id = sent.change.state.itemId
      this.base.set(id, { state: result.state, asked: now })
    }
    // Typed or scrolled on since it was sent: the newer value goes next.
    if (entry && JSON.stringify(entry.change) === JSON.stringify(sent.change)) {
      if (!taken) {
        // Refused: take it back.
        this.forget(key)
      } else {
        if ('state' in entry.change && isProgress(entry.change)) this.forgetOlderProgress(key, entry.change.state.itemId)
        const fresh = entry.row && result.state ? { row: { ...entry.row, state: result.state }, asked: now } : {}
        this.write(key, { ...entry, ...fresh, settled: now })
      }
    }
    this.show(sent.change)
  }

  // One reading position per article is enough to keep.
  private forgetOlderProgress(key: string, item: string) {
    for (const [other, entry] of this.entries) {
      if (other !== key && entry.settled !== undefined && 'state' in entry.change && entry.change.state.itemId === item && isProgress(entry.change)) this.forget(other)
    }
  }

  // Forgets changes the server took long enough ago that every copy worth
  // showing has them.
  private prune(now: number, keep = KEEP) {
    const settled = [...this.entries].filter(([, entry]) => entry.settled !== undefined)
    settled.forEach(([key, entry], index) => {
      if (index < settled.length - keep || entry.settled! < now - KEEP_MS) this.forget(key)
    })
  }

  // ---- Storage --------------------------------------------------------------

  // Reads the log, which other tabs write to as well, and shows what they did.
  refresh() {
    const { storage } = this.options
    const keys: string[] = []
    try {
      for (let index = 0; index < storage.length; index++) {
        const key = storage.key(index)
        if (key?.startsWith(PREFIX)) keys.push(key)
      }
    } catch {
      return
    }
    const next = new Map<string, Entry>()
    for (const key of [...keys, ...this.unsaved].sort()) {
      const raw = this.unsaved.has(key) ? null : storage.getItem(key)
      const known = this.entries.get(key)
      if (raw === null || raw === this.raw.get(key)) {
        if (known) next.set(key, known)
        continue
      }
      try {
        next.set(key, JSON.parse(raw) as Entry)
        this.raw.set(key, raw)
      } catch {
        storage.removeItem(key)
      }
    }
    const before = this.entries
    this.entries = next
    const touched = [...next].filter(([key, entry]) => before.get(key) !== entry).map(([, entry]) => entry)
    for (const [key, entry] of before) if (!next.has(key)) touched.push(entry)
    for (const entry of touched) {
      if (entry.row) this.remember([entry.row], entry.asked ?? 0)
      this.show(entry.change)
    }
  }

  private write(key: string, entry: Entry) {
    const raw = JSON.stringify(entry)
    // Setting an existing key keeps its place; a new one is always newest.
    this.entries.set(key, entry)
    this.raw.set(key, raw)
    try {
      this.options.storage.setItem(key, raw)
      this.unsaved.delete(key)
    } catch {
      // Full: make room by keeping only what hasn't been sent.
      this.unsaved.add(key)
      this.prune(this.now(), 0)
      try {
        this.options.storage.setItem(key, raw)
        this.unsaved.delete(key)
      } catch {
        // It is still sent, unless the page closes first.
      }
    }
  }

  private forget(key: string) {
    this.entries.delete(key)
    this.raw.delete(key)
    this.unsaved.delete(key)
    try {
      this.options.storage.removeItem(key)
    } catch {
      // Storage is off.
    }
  }

  // On signing out.
  clear() {
    clearTimeout(this.timer)
    this.refresh()
    for (const key of [...this.entries.keys()]) this.forget(key)
    this.base.clear()
    this.rows.clear()
    this.baseHighlights.clear()
    for (const record of [this.states, this.highlights, this.moved] as Array<Record<string, unknown>>) {
      for (const id of Object.keys(record)) delete record[id]
    }
    this.highlightRevision.value++
  }
}

// Whether a copy asked for at a time may lack a change.
function missing(entry: Entry, asked: number) {
  return entry.settled === undefined || entry.settled > asked
}

function iso(time: number) {
  return new Date(time).toISOString()
}

// Only moves the reading position, which no list is built from.
function isProgress(change: Change) {
  return 'state' in change && Object.keys(change.state.patch).every((key) => key === 'readProgress')
}

// What a change is about. Changes to different things don't affect each other.
function subject(change: Change): string {
  if ('state' in change) return `item:${change.state.itemId}`
  if ('addHighlight' in change) return `highlight:${change.addHighlight.highlight.id}`
  if ('editHighlight' in change) return `highlight:${change.editHighlight.id}`
  if ('removeHighlight' in change) return `highlight:${change.removeHighlight.id}`
  return 'preferences'
}

// Two changes to the same thing as one, where the later simply replaces the
// earlier: reading position, a note being typed, a slider. null where both
// have to happen.
function merge(old: Change, next: Change): Change | null {
  if ('state' in old && 'state' in next && isProgress(old) && isProgress(next)) return next
  if ('editHighlight' in old && 'editHighlight' in next) return { editHighlight: { ...old.editHighlight, ...next.editHighlight } }
  if ('preferences' in old && 'preferences' in next) return { preferences: { patch: { ...old.preferences.patch, ...next.preferences.patch } } }
  return null
}

// A row without the article, which lists don't show.
function light(row: RowModel, known?: RowModel): RowModel {
  const { contentMarkdown: _content, ...item } = { ...known?.item, ...row.item, plainText: '' }
  return { item, source: row.source, state: row.state, highlightCount: row.highlightCount }
}
