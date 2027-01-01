// The log of changes: what lists show from it, and how it is sent.
import assert from 'node:assert/strict'
import { test } from 'node:test'
import type { Highlight, RowModel, UserItemState } from '../types.ts'
import { Changes, EMPTY, type ChangeResult, type OutgoingChange } from './changes.ts'
import { applyPatch, patchFor, type Action } from './shelf.ts'

class MemoryStorage {
  private items = new Map<string, string>()
  get length() { return this.items.size }
  key(index: number) { return [...this.items.keys()][index] ?? null }
  getItem(key: string) { return this.items.get(key) ?? null }
  setItem(key: string, value: string) { this.items.set(key, value) }
  removeItem(key: string) { this.items.delete(key) }
}

function row(id: string, state: Partial<UserItemState> = {}): RowModel {
  return {
    item: { id, title: id, publishedAt: '2026-12-01T00:00:00Z', plainText: 'long' } as RowModel['item'],
    source: { id: 'src' } as RowModel['source'],
    state: { ...EMPTY, ...state },
    highlightCount: 0,
  }
}

function highlight(id: string, itemId: string): Highlight {
  const at = '2026-12-05T00:00:00.000Z'
  return { id, itemId, quote: 'q', prefix: '', suffix: '', note: '', color: 'amber', createdAt: at, updatedAt: at }
}

// A browser and a server whose states it changes.
function setup(storage = new MemoryStorage()) {
  const world = {
    online: true,
    clock: Date.parse('2026-12-10T00:00:00Z'),
    received: [] as OutgoingChange[],
    server: new Map<string, UserItemState>(),
    refuse: false,
  }
  const open = () => new Changes({
    storage,
    now: () => (world.clock += 1),
    send: async (batch): Promise<ChangeResult[]> => {
      if (!world.online) throw new TypeError('Failed to fetch')
      if (world.refuse) return batch.map(() => ({ status: 404 }))
      world.received.push(...structuredClone(batch))
      return batch.map(({ change }) => {
        if (!('state' in change)) return { status: 200 }
        const { itemId, patch } = change.state
        const state = applyPatch(world.server.get(itemId) ?? EMPTY, patch, new Date(world.clock).toISOString())
        world.server.set(itemId, state)
        return { status: 200, state }
      })
    },
  })
  return { world, open, act: (changes: Changes, id: string, action: Action) => changes.change(id, patchFor(action, new Date(world.clock).toISOString())) }
}

const ids = (rows: RowModel[]) => rows.map((entry) => entry.item.id)
const LATER = { inLater: true, savedAt: '2026-12-02T00:00:00Z' }

test('finishing an article offline lasts, shows in every list, and is sent later', async () => {
  const { world, open, act } = setup()
  world.online = false
  const loaded = [row('a', LATER), row('b', { ...LATER, savedAt: '2026-12-01T00:00:00Z' })]
  const asked = world.clock
  const changes = open()
  changes.remember(loaded, asked)
  changes.change('a', { readProgress: 0.5 })
  changes.change('a', { readProgress: 0.98 })
  act(changes, 'a', 'read')
  await changes.flushed()

  // The page reloads, still offline, on the lists kept from before.
  const reopened = open()
  reopened.remember(loaded, asked)
  assert.equal(reopened.states.a!.readProgress, 0.98)
  assert.deepEqual(ids(reopened.rowsIn('later', loaded, asked)), ['b'])
  assert.deepEqual(ids(reopened.rowsIn('read', [], asked)), ['a'])

  world.online = true
  await reopened.flushed()
  assert.equal(world.received.length, 2, 'reading position goes once')
  assert.ok(world.received.every((entry) => entry.age > 0))
  assert.ok(world.server.get('a')!.readAt)
  assert.equal(reopened.hasPending, false)
  // The old copies are still missing it; a new one is the server's word.
  assert.deepEqual(ids(reopened.rowsIn('later', loaded, asked)), ['b'])
  assert.deepEqual(ids(reopened.rowsIn('read', [], world.clock + 1)), [])
  reopened.clear()
  changes.clear()
})

test('undo brings a row back after the list was loaded without it', async () => {
  const { world, open, act } = setup()
  const changes = open()
  const first = [row('a', { ...LATER, savedAt: '2026-12-03T00:00:00Z' }), row('b', LATER)]
  for (const entry of first) world.server.set(entry.item.id, entry.state)
  changes.remember(first, world.clock)
  act(changes, 'a', 'trash')
  await changes.flushed()
  const asked = ++world.clock
  const second = [row('b', LATER)]
  changes.remember(second, asked)
  assert.deepEqual(ids(changes.rowsIn('later', second, asked)), ['b'])
  act(changes, 'a', 'restore')
  assert.deepEqual(ids(changes.rowsIn('later', second, asked)), ['a', 'b'])

  // The feed, whose rows only the server can place, keeps its own.
  act(changes, 'a', 'trash')
  await changes.flushed()
  const feed = changes.keeping(first, second, ++world.clock)
  assert.deepEqual(ids(feed), ['a', 'b'])
  assert.deepEqual(ids(changes.rowsIn('feed', feed, world.clock)), ['b'])
  act(changes, 'a', 'restore')
  assert.deepEqual(ids(changes.rowsIn('feed', feed, world.clock)), ['a', 'b'])
  await changes.flushed()
  changes.clear()
})

test('an old copy never undoes a change', async () => {
  const { world, open, act } = setup()
  const changes = open()
  const asked = world.clock
  act(changes, 'a', 'favorite')
  await changes.flushed()
  changes.remember([row('a')], asked)
  assert.ok(changes.states.a!.favoritedAt)
  // Undone elsewhere since: the newer answer wins.
  changes.remember([row('a')], ++world.clock)
  assert.equal(changes.states.a!.favoritedAt, null)
  changes.clear()
})

test('a refused change is taken back', async () => {
  const { world, open, act } = setup()
  const changes = open()
  changes.remember([row('a')], world.clock)
  world.refuse = true
  act(changes, 'a', 'later')
  assert.equal(changes.states.a!.inLater, true)
  await changes.flushed()
  assert.equal(changes.states.a!.inLater, false)
  assert.equal(changes.hasPending, false)
})

test('a note typed while the last one is on its way is sent too', async () => {
  const { world, open } = setup()
  const changes = open()
  const entry = highlight('h', 'a')
  changes.rememberHighlights('a', [entry], world.clock)
  changes.editHighlight(entry, { note: 'one' })
  const sending = changes.flushed()
  changes.editHighlight(entry, { note: 'one two' })
  await sending
  assert.deepEqual(world.received.map(({ change }) => 'editHighlight' in change && change.editHighlight.note), ['one', 'one two'])
  assert.equal(changes.highlights.a![0]!.note, 'one two')
  changes.clear()
})

test('highlights: added, removed and put back while offline', async () => {
  const { world, open } = setup()
  world.online = false
  const changes = open()
  const asked = world.clock
  changes.remember([row('a')], asked)
  changes.rememberHighlights('a', [], asked)
  const entry = highlight('h', 'a')
  changes.addHighlight(entry)
  assert.deepEqual(changes.groups([], asked).map((group) => group.item.id), ['a'])
  assert.deepEqual(changes.groups([], asked, 'plum'), [])
  changes.removeHighlight(entry)
  assert.deepEqual(changes.groups([], asked), [])
  assert.deepEqual(changes.highlights.a, [])
  changes.addHighlight(entry)
  assert.equal(changes.highlights.a!.length, 1)
  await changes.flushed()
  changes.clear()
})

test('two tabs share one log', async () => {
  const { world, open, act } = setup()
  world.online = false
  const one = open()
  const two = open()
  for (const tab of [one, two]) tab.remember([row('a'), row('b')], world.clock)
  act(one, 'a', 'later')
  act(two, 'b', 'later')
  await Promise.all([one.flushed(), two.flushed()])
  one.refresh()
  assert.equal(one.states.b!.inLater, true)
  assert.equal(two.states.a!.inLater, true)
  world.online = true
  await one.flushed()
  await two.flushed()
  assert.equal(world.received.length, 2)
  two.refresh()
  assert.equal(two.hasPending, false)
  one.clear()
  two.clear()
})

test('full storage still changes and sends', async () => {
  const storage = new MemoryStorage()
  storage.setItem = () => { throw new Error('QuotaExceededError') }
  const { world, open, act } = setup(storage)
  const changes = open()
  act(changes, 'a', 'read')
  assert.ok(changes.states.a!.readAt)
  await changes.flushed()
  assert.equal(world.received.length, 1)
  changes.clear()
})
