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
      <button type="button" :aria-pressed="scope === 'highlights'" @click="scope = 'highlights'">Highlights</button>
      <button type="button" :aria-pressed="scope === 'trash'" @click="scope = 'trash'">Trash</button>
      <button v-if="query.trim() && scope !== 'highlights'" type="button" :aria-pressed="scope === 'all'" @click="scope = 'all'">Search everything</button>
      <span v-if="scope === 'highlights'" class="color-filter" aria-label="Color">
        <button
          v-for="value in COLORS"
          :key="value"
          type="button"
          class="color-dot"
          :data-color="value"
          :aria-label="value"
          :aria-pressed="color === value"
          @click="color = color === value ? null : value"
        />
      </span>
    </div>
    <p v-if="loading && !hasLoaded" class="status-line">{{ query.trim() ? 'Searching…' : 'Loading…' }}</p>
    <div v-else-if="error && !hasLoaded" class="error-state">
      <p>{{ error }}</p>
      <button type="button" class="button secondary" @click="load">Try again</button>
    </div>
    <HighlightGroups
      v-if="scope === 'highlights'"
      :groups="groups"
      :color="color"
      :loading="loading"
      @restored="onRestored"
    />
    <ItemList
      v-else
      :rows="rows"
      from="read"
      :dims-read="scope === 'all'"
      :loading="loading"
    />
  </main>
</template>

<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { highlights, read, type SearchScope } from '../api.ts'
import HighlightGroups from '../components/HighlightGroups.vue'
import ItemList from '../components/ItemList.vue'
import { useLibrary } from '../lib/store.ts'
import type { Highlight, HighlightColor, HighlightGroup, RowModel } from '../types.ts'

type Scope = SearchScope | 'highlights'
const COLORS: HighlightColor[] = ['amber', 'coral', 'sage', 'lavender', 'plum']
const SCOPES: Scope[] = ['all', 'favorites', 'trash', 'highlights']

const route = useRoute()
const router = useRouter()
const { listCache, stateFor, rememberStates } = useLibrary()
const query = ref(typeof route.query.q === 'string' ? route.query.q : '')
const scope = ref<Scope>(SCOPES.find((value) => value === route.query.scope) ?? 'read')
const color = ref<HighlightColor | null>(COLORS.find((value) => value === route.query.color) ?? null)
const key = () => `read:${scope.value}:${query.value}`
const loaded = ref<RowModel[]>(listCache.get(key()) ?? [])
const groups = ref<HighlightGroup[]>([])
const loading = ref(true)
const error = ref('')
const hasLoaded = computed(() => scope.value === 'highlights' ? groups.value.length > 0 : loaded.value.length > 0)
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
    if (scope.value === 'highlights') {
      // The server filters by color too, so a color's articles page fully.
      const result = await highlights(query.value, color.value)
      if (id !== requestId) return
      groups.value = result
      rememberStates(result.map((group) => [group.item.id, group.state]))
      return
    }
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

// Undo put a removed highlight back under a new id.
function onRestored(oldId: string, highlight: Highlight) {
  groups.value = groups.value.map((group) => ({
    ...group,
    highlights: group.highlights.map((entry) => entry.id === oldId ? highlight : entry),
  }))
}

// "Search everything" only makes sense with a query.
watch(query, (value) => { if (!value.trim() && scope.value === 'all') scope.value = 'read' })
watch([query, scope, color], () => {
  window.clearTimeout(timer)
  const next: Record<string, string> = {}
  if (query.value) next.q = query.value
  if (scope.value === 'favorites' || scope.value === 'trash' || scope.value === 'highlights') next.scope = scope.value
  else if (query.value && scope.value === 'all') next.scope = 'all'
  if (scope.value === 'highlights' && color.value) next.color = color.value
  void router.replace({ query: next })
  timer = window.setTimeout(load, 180)
})
onMounted(load)
onBeforeUnmount(() => window.clearTimeout(timer))
</script>
