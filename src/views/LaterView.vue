<template>
  <main class="page">
    <h1 class="visually-hidden">Later</h1>
    <ItemList :rows="rows" list="later" show-progress />
    <ListStatus :status="status(!rows.length)" :error="error" symbol="later" @retry="load" />
  </main>
</template>

<script setup lang="ts">
import { computed, onMounted } from 'vue'
import { laterRequest } from '../api.ts'
import ItemList from '../components/ItemList.vue'
import ListStatus from '../components/ListStatus.vue'
import { useLoaded } from '../lib/loaded.ts'
import { warmOffline } from '../lib/offline.ts'
import { inList } from '../lib/shelf.ts'
import { useLibrary } from '../lib/store.ts'
import type { RowModel } from '../types.ts'

const { listCache, stateFor, rememberStates } = useLibrary()
const { value: loaded, error, status, load } = useLoaded<RowModel[]>({
  key: () => 'later',
  request: laterRequest,
  cache: listCache,
  onAnswer: (next) => rememberStates(next.map((row) => [row.item.id, row.state])),
})
const rows = computed(() => (loaded.value ?? [])
  .map((row) => ({ ...row, state: stateFor(row.item.id, row.state) }))
  .filter((row) => inList('later', row.state)))

onMounted(async () => {
  const next = await load()
  if (next) warmOffline(next)
})
</script>
