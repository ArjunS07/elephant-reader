// Checks the web's shelf model against spec/library.json, which the server
// generates from its real queries. Run with `npm test`.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { test } from 'node:test'
import type { UserItemState } from '../types.ts'
import { ACTIONS, applyFacets, available, fixed, LISTS, nextState, type Action, type Facets, type ListId } from './shelf.ts'

interface Spec {
  lists: Record<ListId, { sortKey: string; fixed: Partial<Facets> }>
  states: Array<{ state: Facets; lists: ListId[]; available: Action[]; apply: Record<Action, Facets> }>
}

const spec: Spec = JSON.parse(readFileSync(new URL('../../spec/library.json', import.meta.url), 'utf8'))
const order = Object.keys(LISTS) as ListId[]

function toState(f: Facets): UserItemState {
  const at = '2026-12-01T00:00:00Z'
  return { inLater: f.later, savedAt: f.later ? at : null, readAt: f.read ? at : null, readProgress: 0, favoritedAt: f.favorite ? at : null, trashedAt: f.trashed ? at : null }
}

function toFacets(s: UserItemState): Facets {
  return { read: s.readAt != null, later: s.inLater, favorite: s.favoritedAt != null, trashed: s.trashedAt != null }
}

test('lists: the same lists, sort keys and fixed facets as the server', () => {
  assert.deepEqual(new Set(order), new Set(Object.keys(spec.lists)))
  for (const list of order) {
    assert.equal(LISTS[list].sortKey, spec.lists[list].sortKey, list)
    assert.deepEqual(fixed(list), spec.lists[list].fixed, list)
  }
})

test('membership matches the server queries', () => {
  for (const entry of spec.states) {
    const lists = order.filter((list) => LISTS[list].member(entry.state))
    assert.deepEqual(new Set(lists), new Set(entry.lists), JSON.stringify(entry.state))
  }
})

test('actions match PatchState', () => {
  for (const entry of spec.states) {
    assert.deepEqual(available(toState(entry.state)), entry.available, JSON.stringify(entry.state))
    for (const action of ACTIONS) {
      const want = entry.apply[action]
      assert.deepEqual(applyFacets(entry.state, action), want, `${JSON.stringify(entry.state)} ${action}`)
      assert.deepEqual(toFacets(nextState(toState(entry.state), action, '2026-12-02T00:00:00Z')), want, `${JSON.stringify(entry.state)} ${action} (timestamps)`)
    }
  }
})
