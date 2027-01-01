<template>
  <main class="page">
    <h1 class="visually-hidden">Later</h1>
    <p v-if="loading && !loaded.length" class="status-line">Loading…</p>
    <div v-else-if="error && !loaded.length" class="error-state">
      <p>{{ error }}</p>
      <button type="button" class="button secondary" @click="load">Try again</button>
    </div>
    <ItemList
      :rows="rows"
      list="later"
      show-progress
      :loading="loading"
    />
  </main>
</template>

<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import { later } from '../api.ts'
import ItemList from '../components/ItemList.vue'
import { warmOffline } from '../lib/offline.ts'
import { useLibrary } from '../lib/store.ts'
import type { RowModel } from '../types.ts'

const { listCache, rowsIn, remember } = useLibrary()
const loaded = ref<RowModel[]>(listCache.get('later') ?? [])
const loading = ref(!loaded.value.length)
const error = ref('')
const rows = computed(() => rowsIn('later', loaded.value))

async function load() {
  loading.value = true
  error.value = ''
  try {
    loaded.value = await later()
    listCache.set('later', loaded.value)
    warmOffline(loaded.value)
    remember(loaded.value)
  } catch (reason) {
    error.value = reason instanceof Error ? reason.message : 'Could not load saved articles'
  } finally {
    loading.value = false
  }
}
onMounted(load)
</script>
