<template>
  <main class="page">
    <header class="page-title split-title">
      <h1>Read</h1>
      <label class="search-box">
        <svg viewBox="0 0 20 20" aria-hidden="true"><circle cx="8.5" cy="8.5" r="5.5" /><path d="m12.5 12.5 4 4" /></svg>
        <input v-model="query" type="search" placeholder="Search history" aria-label="Search reading history" />
      </label>
    </header>
    <p v-if="loading && !loaded.length" class="status-line">Searching your history…</p>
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
import { read } from '../api.ts'
import ItemList from '../components/ItemList.vue'
import { useLibrary } from '../lib/store.ts'
import type { RowModel } from '../types.ts'

let cached: RowModel[] = []
let cachedQuery = ''
const route = useRoute()
const router = useRouter()
const { stateFor, rememberStates, saveLater, removeLater, markRead, markUnread } = useLibrary()
const query = ref(typeof route.query.q === 'string' ? route.query.q : '')
const loaded = ref<RowModel[]>(query.value === cachedQuery ? cached : [])
const loading = ref(!loaded.value.length)
const error = ref('')
let timer = 0
let requestId = 0
const rows = computed(() => loaded.value
  .map((row) => ({ ...row, state: stateFor(row.item.id, row.state) }))
  .filter((row) => row.state.readAt != null))

async function load() {
  const id = ++requestId
  loading.value = true
  error.value = ''
  try {
    const result = await read(query.value)
    if (id !== requestId) return
    loaded.value = result
    cached = result
    cachedQuery = query.value
    rememberStates(result.map((row) => [row.item.id, row.state]))
  } catch (reason) {
    if (id === requestId) error.value = reason instanceof Error ? reason.message : 'Could not search reading history'
  } finally {
    if (id === requestId) loading.value = false
  }
}

watch(query, () => {
  window.clearTimeout(timer)
  void router.replace({ query: query.value ? { q: query.value } : {} })
  timer = window.setTimeout(load, 180)
})
onMounted(load)
onBeforeUnmount(() => window.clearTimeout(timer))
</script>
