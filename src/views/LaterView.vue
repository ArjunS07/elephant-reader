<template>
  <main class="page">
    <header class="page-title">
      <h1>Read later</h1>
    </header>
    <p v-if="loading && !loaded.length" class="status-line">Loading your queue…</p>
    <div v-else-if="error && !loaded.length" class="error-state">
      <p>{{ error }}</p>
      <button type="button" class="button secondary" @click="load">Try again</button>
    </div>
    <ItemList
      :rows="rows"
      from="later"
      show-progress
      :loading="loading"
      @later="saveLater"
      @remove-later="removeLater"
      @read="markRead"
      @unread="markUnread"
    />
  </main>
</template>

<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import { later } from '../api.ts'
import ItemList from '../components/ItemList.vue'
import { useLibrary } from '../lib/store.ts'
import type { RowModel } from '../types.ts'

let cached: RowModel[] = []
const { stateFor, rememberStates, saveLater, removeLater, markRead, markUnread } = useLibrary()
const loaded = ref<RowModel[]>(cached)
const loading = ref(!cached.length)
const error = ref('')
const rows = computed(() => loaded.value
  .map((row) => ({ ...row, state: stateFor(row.item.id, row.state) }))
  .filter((row) => row.state.inLater && !row.state.readAt))

async function load() {
  loading.value = true
  error.value = ''
  try {
    loaded.value = await later()
    cached = loaded.value
    rememberStates(loaded.value.map((row) => [row.item.id, row.state]))
  } catch (reason) {
    error.value = reason instanceof Error ? reason.message : 'Could not load saved articles'
  } finally {
    loading.value = false
  }
}
onMounted(load)
</script>
