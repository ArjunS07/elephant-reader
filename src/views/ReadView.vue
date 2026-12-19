<template>
  <main class="page">
    <header class="page-title split-title">
      <h1>Read</h1>
      <label class="search-box">
        <svg viewBox="0 0 20 20" aria-hidden="true"><circle cx="8.5" cy="8.5" r="5.5" /><path d="m12.5 12.5 4 4" /></svg>
        <input v-model="query" type="search" placeholder="Search" aria-label="Search" />
      </label>
    </header>
    <div class="filter-row search-scope" aria-label="Show">
      <button type="button" :aria-pressed="scope === 'read'" @click="scope = 'read'">Read</button>
      <button type="button" :aria-pressed="scope === 'favorites'" @click="scope = 'favorites'">Favorites</button>
      <button type="button" :aria-pressed="scope === 'trash'" @click="scope = 'trash'">Trash</button>
      <button v-if="query.trim()" type="button" :aria-pressed="scope === 'all'" @click="scope = 'all'">Search everything</button>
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

const route = useRoute()
const router = useRouter()
const { listCache, stateFor, rememberStates, saveLater, removeLater, markRead, markUnread } = useLibrary()
const query = ref(typeof route.query.q === 'string' ? route.query.q : '')
const scope = ref<SearchScope>(route.query.scope === 'all' || route.query.scope === 'favorites' || route.query.scope === 'trash' ? route.query.scope : 'read')
const key = () => `read:${scope.value}:${query.value}`
const loaded = ref<RowModel[]>(listCache.get(key()) ?? [])
const loading = ref(!loaded.value.length)
const error = ref('')
let timer = 0
let requestId = 0
// Rows leave the list once they no longer belong: marked unread on Read,
// unfavorited on Favorites, restored on Trash, trashed anywhere else.
// Searching everything keeps every other result.
const rows = computed(() => loaded.value
  .map((row) => ({ ...row, state: stateFor(row.item.id, row.state) }))
  .filter((row) => {
    if (scope.value === 'trash') return row.state.trashedAt != null
    if (row.state.trashedAt) return false
    if (scope.value === 'favorites') return row.state.favoritedAt != null
    return (scope.value === 'all' && query.value.trim()) || row.state.readAt != null
  }))

async function load() {
  const id = ++requestId
  loading.value = true
  error.value = ''
  try {
    const result = await read(query.value, scope.value)
    if (id !== requestId) return
    loaded.value = result
    listCache.set(key(), result)
    rememberStates(result.map((row) => [row.item.id, row.state]))
  } catch (reason) {
    if (id === requestId) error.value = reason instanceof Error ? reason.message : 'Could not search'
  } finally {
    if (id === requestId) loading.value = false
  }
}

// "Search everything" only makes sense with a query.
watch(query, (value) => { if (!value.trim() && scope.value === 'all') scope.value = 'read' })
watch([query, scope], () => {
  window.clearTimeout(timer)
  const next: Record<string, string> = {}
  if (query.value) next.q = query.value
  if (scope.value === 'favorites' || scope.value === 'trash') next.scope = scope.value
  else if (query.value && scope.value === 'all') next.scope = 'all'
  void router.replace({ query: next })
  timer = window.setTimeout(load, 180)
})
onMounted(load)
onBeforeUnmount(() => window.clearTimeout(timer))
</script>
