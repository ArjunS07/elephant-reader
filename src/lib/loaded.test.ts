import assert from 'node:assert/strict'
import { test } from 'node:test'
import { ref } from 'vue'
import { dated } from './asked.ts'
import { useLoaded, type Answer, type ListRequest } from './loaded.ts'

function pending() {
  let resolve!: (value: number[]) => void
  let reject!: (reason: Error) => void
  const promise = new Promise<number[]>((yes, no) => { resolve = yes; reject = no })
  return { promise, resolve, reject }
}

function setup(saved?: number[], asked?: number) {
  const key = ref('read')
  const calls: ReturnType<typeof pending>[] = []
  const list = useLoaded<number[]>({
    key: () => key.value,
    cache: new Map<string, Answer<number[]>>(),
    standIn: (held, next) => held.split(':')[0] === next.split(':')[0],
    take: (value) => value,
    request: (): ListRequest<number[]> => ({
      fetch: () => { const call = pending(); calls.push(call); return call.promise.then((value) => dated(value, asked ?? Date.now())) },
      saved: async () => saved && dated(saved, 0),
    }),
  })
  const status = () => list.status(!list.value.value?.length)
  return { key, calls, list, status }
}

test('a list nobody fetched is never empty', async () => {
  const { key, calls, list, status } = setup()
  assert.equal(status(), 'loading')
  const read = list.load()
  calls[0]!.resolve([])
  await read
  assert.equal(status(), 'empty')
  // The bug: Read had loaded, so Highlights said it was empty.
  key.value = 'highlights'
  assert.equal(status(), 'loading')
})

test('a failure is not empty, and a retry waits again', async () => {
  const { calls, list, status } = setup()
  const load = list.load()
  calls[0]!.reject(new Error('offline'))
  await load
  assert.equal(status(), 'failed')
  assert.equal(list.error.value, 'offline')
  void list.load()
  assert.equal(status(), 'loading')
})

test('a saved copy shows at once but proves nothing', async () => {
  const empty = setup([])
  void empty.list.load()
  await new Promise(setImmediate)
  assert.equal(empty.status(), 'loading')
  const rows = setup([1])
  const load = rows.list.load()
  await new Promise(setImmediate)
  assert.deepEqual(rows.list.value.value, [1])
  rows.calls[0]!.resolve([1, 2])
  await load
  assert.deepEqual(rows.list.value.value, [1, 2])
})

test('an old answer never replaces a newer list, and stands in only for its kind', async () => {
  const { key, calls, list, status } = setup()
  const slow = list.load()
  key.value = 'read:sea'
  const fast = list.load()
  calls[1]!.resolve([2])
  await fast
  calls[0]!.resolve([1])
  await slow
  assert.deepEqual(list.value.value, [2])
  key.value = 'read:seas'
  assert.deepEqual(list.value.value, [2])
  key.value = 'trash'
  assert.equal(list.value.value, null)
  assert.equal(status(), 'loading')
  // Known from before, so no wait.
  key.value = 'read'
  void list.load()
  assert.deepEqual(list.value.value, [1])
})

test('offline, an empty copy is not an empty list', async () => {
  const { calls, list, status } = setup(undefined, 1)
  const load = list.load()
  calls[0]!.resolve([])
  await load
  assert.equal(status(), 'failed')
  assert.equal(list.error.value, 'Offline')
})
