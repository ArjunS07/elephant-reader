<template>
  <main class="page">
    <header class="page-title split-title">
      <h1>Read</h1>
      <label class="search-box">
        <svg viewBox="0 0 20 20" aria-hidden="true"><circle cx="8.5" cy="8.5" r="5.5" /><path d="m12.5 12.5 4 4" /></svg>
        <input v-model="query" type="search" placeholder="Search" aria-label="Search" />
      </label>
    </header>
    <div v-if="query.trim()" class="filter-row search-scope" aria-label="Search in">
      <button type="button" :aria-pressed="scope === 'read'" @click="scope = 'read'">Read</button>
      <button type="button" :aria-pressed="scope === 'all'" @click="scope = 'all'">Everything</button>
    </div>
    <p v-if="loading && !loaded.length" class="status-line">{{ query.trim() ? 'Searching…' : 'Loading…' }}</p>
    <div v-else-if="error && !loaded.length" class="error-state">
      <p>{{ error }}</p>
      <button type="button" class="button secondary" @click="load">Try again</button>
    </div>
    <ItemList
      :rows="rows"
      from="read"
      :loading="loading"
      @later="saveLater"
      @remove-later="removeLater"
      @read="markRead"
      @unread="markUnread"
    />
  </main>
</template>

<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { read, type SearchScope } from '../api.ts'
import ItemList from '../components/ItemList.vue'
import { useLibrary } from '../lib/store.ts'
import type { RowModel } from '../types.ts'

let cached: RowModel[] = []
let cachedKey = ''
const route = useRoute()
const router = useRouter()
const { stateFor, rememberStates, saveLater, removeLater, markRead, markUnread } = useLibrary()
const query = ref(typeof route.query.q === 'string' ? route.query.q : '')
const scope = ref<SearchScope>(route.query.scope === 'all' ? 'all' : 'read')
const key = () => `${scope.value}:${query.value}`
const loaded = ref<RowModel[]>(key() === cachedKey ? cached : [])
const loading = ref(!loaded.value.length)
const error = ref('')
let timer = 0
let requestId = 0
// Searching everything keeps unread results; otherwise rows leave once marked unread.
const rows = computed(() => loaded.value
  .map((row) => ({ ...row, state: stateFor(row.item.id, row.state) }))
  .filter((row) => (scope.value === 'all' && query.value.trim()) || row.state.readAt != null))

async function load() {
  const id = ++requestId
  loading.value = true
  error.value = ''
  try {
    const result = await read(query.value, scope.value)
    if (id !== requestId) return
    loaded.value = result
    cached = result
    cachedKey = key()
    rememberStates(result.map((row) => [row.item.id, row.state]))
  } catch (reason) {
    if (id === requestId) error.value = reason instanceof Error ? reason.message : 'Could not search'
  } finally {
    if (id === requestId) loading.value = false
  }
}

watch([query, scope], () => {
  window.clearTimeout(timer)
  const next: Record<string, string> = {}
  if (query.value) next.q = query.value
  if (query.value && scope.value === 'all') next.scope = 'all'
  void router.replace({ query: next })
  timer = window.setTimeout(load, 180)
})
onMounted(load)
onBeforeUnmount(() => window.clearTimeout(timer))
</script>
