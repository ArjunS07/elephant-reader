<template>
  <main class="page">
    <header class="page-title split-title">
      <h1 class="visually-hidden">Read</h1>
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
    <HighlightGroups
      v-if="scope === 'highlights'"
      :groups="groups"
      :color="color"
      @restored="onRestored"
    />
    <ItemList v-else :rows="rows" :list="list" />
    <ListStatus :status="current.status(isEmpty)" :error="current.error.value" :symbol="query.trim() ? 'search' : list" @retry="load" />
  </main>
</template>

<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { highlightsRequest, readRequest, type SearchScope } from '../api.ts'
import HighlightGroups from '../components/HighlightGroups.vue'
import ItemList from '../components/ItemList.vue'
import ListStatus from '../components/ListStatus.vue'
import { useLoaded } from '../lib/loaded.ts'
import { inList, type ListId } from '../lib/shelf.ts'
import { useLibrary } from '../lib/store.ts'
import type { Highlight, HighlightColor, HighlightGroup, RowModel } from '../types.ts'

type Scope = SearchScope | 'highlights'
const COLORS: HighlightColor[] = ['amber', 'coral', 'sage', 'lavender', 'plum']
const SCOPES: Scope[] = ['all', 'favorites', 'trash', 'highlights']

const route = useRoute()
const router = useRouter()
const { listCache, highlightCache, highlights: liveHighlights, stateFor, rememberStates } = useLibrary()
const query = ref(typeof route.query.q === 'string' ? route.query.q : '')
const scope = ref<Scope>(SCOPES.find((value) => value === route.query.scope) ?? 'read')
const color = ref<HighlightColor | null>(COLORS.find((value) => value === route.query.color) ?? null)
const scopeQuery = (key: string) => key.split(':', 2).join(':')
const items = useLoaded<RowModel[]>({
  key: () => `read:${scope.value}:${query.value}`,
  request: () => readRequest(query.value, scope.value === 'highlights' ? 'read' : scope.value),
  cache: listCache,
  // Until a search answers, the last one's results stay.
  standIn: (held, key) => scopeQuery(held) === scopeQuery(key),
  onAnswer: (next) => rememberStates(next.map((row) => [row.item.id, row.state])),
})
const quotes = useLoaded<HighlightGroup[]>({
  key: () => `${color.value ?? ''}:${query.value}`,
  // The server filters by color too, so a color's articles page fully.
  request: () => highlightsRequest(query.value, color.value),
  cache: highlightCache,
  // Until a color answers, the quotes here in that color.
  standIn: () => true,
  onAnswer: (next) => rememberStates(next.map((group) => [group.item.id, group.state])),
})
const groups = computed(() => quotes.value.value ?? [])
const current = computed(() => scope.value === 'highlights' ? quotes : items)
const load = () => current.value.load()
let timer = 0
// The list the scope shows. Searching everything only exists with a query.
const list = computed<ListId>(() => {
  if (scope.value === 'all') return query.value.trim() ? 'search' : 'read'
  return scope.value
})
// Rows leave the list once they no longer belong to it.
const rows = computed(() => (items.value.value ?? [])
  .map((row) => ({ ...row, state: stateFor(row.item.id, row.state) }))
  .filter((row) => inList(list.value, row.state)))

// Quotes as shown: one removed here is gone, and the color filter applies.
const isEmpty = computed(() => scope.value !== 'highlights'
  ? !rows.value.length
  : !groups.value.some((group) => {
      const live = liveHighlights[group.item.id]
      const ids = live && new Set(live.map((entry) => entry.id))
      return group.highlights.some((entry) => (!ids || ids.has(entry.id)) && (!color.value || entry.color === color.value))
    }))

// Undo put a removed highlight back under a new id.
function onRestored(oldId: string, highlight: Highlight) {
  quotes.edit((held) => held.map((group) => ({
    ...group,
    highlights: group.highlights.map((entry) => entry.id === oldId ? highlight : entry),
  })))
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
onMounted(() => { void load() })
onBeforeUnmount(() => window.clearTimeout(timer))
</script>
