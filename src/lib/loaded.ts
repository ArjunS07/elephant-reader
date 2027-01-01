// What was loaded and the request it answers, so a list can only say it is
// empty once the server has said so about that very list. The web's copy of
// ElephantKit's Loaded.swift.
import { computed, shallowRef, type ShallowRef } from 'vue'
import { askedAt } from './asked.ts'

export type ListStatus = 'rows' | 'loading' | 'failed' | 'empty'

export interface Answer<V> {
  value: V
  // A copy the browser kept, which shows but proves nothing.
  saved?: boolean
}

export interface ListRequest<V> {
  // Offline, the service worker answers this with its copy.
  fetch(): Promise<V>
  // The last answer to the same request, from the service worker's cache.
  saved(): Promise<V | undefined>
}

interface Options<V> {
  // Names the list on screen.
  key: () => string
  request: () => ListRequest<V>
  // This session's answers, kept across visits.
  cache: Pick<Map<string, Answer<V>>, 'get' | 'set'>
  // Whether another list's answer may show until this one's comes, such as
  // a search's last results while you type.
  standIn?: (held: string, key: string) => boolean
  // Takes in each answer, and returns what to keep of it.
  take: (value: V, key: string) => V
}

export function useLoaded<V extends object>(options: Options<V>) {
  const held: ShallowRef<(Answer<V> & { key: string }) | null> = shallowRef(null)
  const failure = shallowRef<{ key: string; message: string } | null>(null)
  let latest = 0

  function show(key: string, answer: Answer<V>) {
    held.value = { ...answer, key }
  }

  const first = options.key()
  const known = options.cache.get(first)
  if (known) held.value = { ...known, key: first }

  const value = computed<V | null>(() => {
    const key = options.key()
    const answer = held.value
    if (!answer) return null
    if (answer.key === key) return answer.value
    if (failure.value?.key === key || !options.standIn?.(answer.key, key)) return null
    return answer.value
  })
  const error = computed(() => failure.value?.key === options.key() ? failure.value.message : '')

  // isEmpty is whether the list shows no rows, however they were filtered.
  function status(isEmpty: boolean): ListStatus {
    if (!isEmpty) return 'rows'
    const answer = held.value
    if (answer && answer.key === options.key() && !answer.saved) return 'empty'
    return error.value ? 'failed' : 'loading'
  }

  // Returns the fresh answer, or null if it failed or another load replaced
  // this one.
  async function load(): Promise<V | null> {
    const id = ++latest
    const key = options.key()
    const request = options.request()
    if (failure.value?.key === key) failure.value = null
    if (held.value?.key !== key) {
      const cached = options.cache.get(key)
      if (cached) show(key, cached)
      else void request.saved().then((copy) => {
        // Only while nothing newer is here.
        if (copy && id === latest && held.value?.key !== key) show(key, { value: options.take(copy, key), saved: true })
      }).catch(() => undefined)
    }
    const asked = Date.now()
    try {
      const body = await request.fetch()
      // Older than the question: nobody reached the server.
      const saved = askedAt(body) < asked
      const answer = { value: options.take(body, key), saved }
      options.cache.set(key, answer)
      if (id !== latest) return null
      failure.value = saved ? { key, message: 'Offline' } : null
      show(key, answer)
      return answer.value
    } catch (reason) {
      if (id === latest) failure.value = { key, message: reason instanceof Error ? reason.message : String(reason) }
      return null
    }
  }

  return { held, value, error, status, load }
}
