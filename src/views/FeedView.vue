<template>
  <main class="page page-feed">
    <div class="feed-head">
      <div class="filter-row" aria-label="Feed filters">
        <button v-for="name in shownFilters" :key="name" type="button" :aria-pressed="!sourceId && filter === name" @click="setFilter(name)">{{ name }}</button>
        <button v-if="activeSource" type="button" aria-pressed="true" @click="setFilter('All')">{{ activeSource.name }}</button>
      </div>
      <DayNav
        v-if="data?.day"
        :day="data.day"
        :earliest="data.earliest || data.day"
        :latest="data.latest || data.day"
        :counts="data.counts"
        @day="goDay"
      />
    </div>
    <p v-if="loading && !data" class="status-line">Loading…</p>
    <div v-else-if="error && !data" class="error-state">
      <p>{{ error }}</p>
      <button type="button" class="button secondary" @click="load">Try again</button>
    </div>
    <ItemList
      v-if="data"
      :rows="rows"
      from="feed"
      :loading="loading"
      @later="saveLater"
      @remove-later="removeLater"
      @read="markRead"
      @unread="markUnread"
    />
    <p v-if="error && data" class="status-line error">Couldn’t refresh: {{ error }}</p>
  </main>
</template>

<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { feed } from '../api.ts'
import DayNav from '../components/DayNav.vue'
import ItemList from '../components/ItemList.vue'
import { isDayKey } from '../lib/format.ts'
import { feedFilterNames } from '../lib/folders.ts'
import { useLibrary } from '../lib/store.ts'
import type { FeedResponse } from '../types.ts'

const route = useRoute()
const router = useRouter()
const { sources, feedCache, stateFor, rememberStates, saveLater, removeLater, markRead, markUnread } = useLibrary()
const data = ref<FeedResponse | null>(null)
const loading = ref(true)
const error = ref('')
let requestId = 0

const filter = computed(() => {
  const value = typeof route.query.folder === 'string' ? route.query.folder.trim() : ''
  if (!value || value === 'All' || value.length > 48) return 'All'
  return /^[\p{L}\p{N}][\p{L}\p{N} .&+'/-]*$/u.test(value) ? value : 'All'
})
const sourceId = computed(() => typeof route.query.source === 'string' ? route.query.source : '')
const day = computed(() => typeof route.params.day === 'string' && isDayKey(route.params.day) ? route.params.day : '')
const activeSource = computed(() => sources.value.find((source) => source.id === sourceId.value))
const filters = computed(() => feedFilterNames(sources.value))
const shownFilters = computed(() => filter.value !== 'All' && !filters.value.includes(filter.value)
  ? [filters.value[0] ?? 'All', filter.value, ...filters.value.slice(1)]
  : filters.value)
const cacheKey = computed(() => JSON.stringify({ day: day.value, filter: filter.value, source: sourceId.value }))
const rows = computed(() => (data.value?.items ?? []).map((row) => ({ ...row, state: stateFor(row.item.id, row.state) })))

async function load() {
  const id = ++requestId
  const key = cacheKey.value
  const cached = feedCache.get(key)
  if (cached) data.value = cached
  loading.value = true
  error.value = ''
  try {
    const next = await feed({ day: day.value || undefined, folder: filter.value, sourceId: sourceId.value || undefined })
    if (id !== requestId) return
    data.value = next
    rememberStates(next.items.map((row) => [row.item.id, row.state]))
    feedCache.set(key, next)
    const canonicalKey = JSON.stringify({ day: next.day, filter: filter.value, source: sourceId.value })
    feedCache.set(canonicalKey, next)
    // /feed stays a plain URL that always shows the newest day, so a bookmark
    // or pinned tab never freezes on the day it was saved.
  } catch (reason) {
    if (id === requestId) error.value = reason instanceof Error ? reason.message : 'Could not load the feed'
  } finally {
    if (id === requestId) loading.value = false
  }
}

function setFilter(name: string) {
  const query = { ...route.query }
  delete query.source
  if (name === 'All') delete query.folder
  else query.folder = name
  void router.push({ name: 'feed', params: { day: day.value || undefined }, query })
}

function goDay(nextDay: string) {
  // The newest day lives at plain /feed; only older days get a dated URL.
  const latest = nextDay === data.value?.latest
  void router.push({ name: 'feed', params: { day: latest ? undefined : nextDay }, query: route.query })
}

watch(() => route.fullPath, load, { immediate: true })
</script>
