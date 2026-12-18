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
        :previous="data.prevDay"
        :next="data.nextDay"
        @day="goDay"
      />
      <div class="feed-tools">
        <span v-if="updated" class="feed-updated" :title="newestFetch ?? ''">{{ refreshing ? 'Refreshing…' : `Updated ${updated}` }}</span>
        <button
          type="button"
          class="order-toggle"
          :aria-label="order === 'mixed' ? 'Mixed order. Switch to newest first' : 'Newest first. Switch to mixed order'"
          :title="order === 'mixed' ? 'Mixed: sources and topics spread out' : 'Newest first'"
          @click="setOrder(order === 'mixed' ? 'newest' : 'mixed')"
        >
          <svg v-if="order === 'mixed'" viewBox="0 0 20 20" aria-hidden="true"><path d="M3.5 6h3.2c1.4 0 2.2.6 3 1.8l1.6 2.4c.8 1.2 1.6 1.8 3 1.8h2.2M3.5 14h3.2c1.4 0 2.2-.6 3-1.8M11.8 7.8c.8-1.2 1.6-1.8 3-1.8h1.7M14.5 4l2 2-2 2M14.5 12l2 2-2 2" /></svg>
          <svg v-else viewBox="0 0 20 20" aria-hidden="true"><path d="M4 5h12M4 9h9M4 13h6M15 11v6M13 15l2 2 2-2" /></svg>
        </button>
        <button type="button" :disabled="refreshing" @click="refresh">Refresh</button>
      </div>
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
import { computed, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { feed, syncAll, syncStatus, type FeedOrder } from '../api.ts'
import DayNav from '../components/DayNav.vue'
import ItemList from '../components/ItemList.vue'
import { isDayKey, relativeTime } from '../lib/format.ts'
import { feedFilterNames } from '../lib/folders.ts'
import { useLibrary } from '../lib/store.ts'
import type { FeedResponse } from '../types.ts'

const route = useRoute()
const router = useRouter()
const { sources, feedCache, stateFor, rememberStates, saveLater, removeLater, markRead, markUnread, reloadSources } = useLibrary()
const data = ref<FeedResponse | null>(null)
const loading = ref(true)
const error = ref('')
let requestId = 0
// Mixed spreads topics and sources through the day; Newest is plain time
// order. The choice is per browser.
const ORDER_KEY = 'elephant.feedOrder'
const order = ref<FeedOrder>(localStorage.getItem(ORDER_KEY) === 'newest' ? 'newest' : 'mixed')
function setOrder(next: FeedOrder) {
  if (order.value === next) return
  order.value = next
  localStorage.setItem(ORDER_KEY, next)
  void load()
}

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
const cacheKey = computed(() => JSON.stringify({ day: day.value, filter: filter.value, source: sourceId.value, order: order.value }))
const rows = computed(() => (data.value?.items ?? []).map((row) => ({ ...row, state: stateFor(row.item.id, row.state) })))
const refreshing = ref(false)
const clock = ref(Date.now())
let clockTimer = 0
// The newest successful fetch of any source the feed is showing.
const newestFetch = computed(() => {
  const shown = sourceId.value ? sources.value.filter((source) => source.id === sourceId.value) : sources.value
  return shown.map((source) => source.lastFetchedAt).filter((at): at is string => !!at).sort().at(-1) ?? null
})
const updated = computed(() => relativeTime(newestFetch.value, clock.value))

async function load() {
  const id = ++requestId
  const key = cacheKey.value
  const cached = feedCache.get(key)
  if (cached) data.value = cached
  loading.value = true
  error.value = ''
  try {
    const next = await feed({ day: day.value || undefined, folder: filter.value, sourceId: sourceId.value || undefined, order: order.value })
    if (id !== requestId) return
    data.value = next
    rememberStates(next.items.map((row) => [row.item.id, row.state]))
    feedCache.set(key, next)
    const canonicalKey = JSON.stringify({ day: next.day, filter: filter.value, source: sourceId.value, order: order.value })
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

// Runs a sync of every source, waits for it, then reloads the feed.
async function refresh() {
  if (refreshing.value) return
  refreshing.value = true
  try {
    let status = await syncAll()
    while (status.running) {
      await new Promise((resolve) => setTimeout(resolve, 1500))
      status = await syncStatus()
    }
    await reloadSources()
    await load()
  } catch (reason) {
    error.value = reason instanceof Error ? reason.message : 'Could not refresh'
  } finally {
    refreshing.value = false
  }
}

// ← and → move between days that have items.
function onKey(event: KeyboardEvent) {
  if (event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return
  const target = event.target
  if (target instanceof HTMLElement && target.closest('input, textarea, select, [contenteditable="true"]')) return
  const dest = event.key === 'ArrowLeft' ? data.value?.prevDay : event.key === 'ArrowRight' ? data.value?.nextDay : null
  if (!dest) return
  event.preventDefault()
  goDay(dest)
}

onMounted(() => {
  window.addEventListener('keydown', onKey)
  clockTimer = window.setInterval(() => { clock.value = Date.now() }, 60_000)
})
onBeforeUnmount(() => {
  window.removeEventListener('keydown', onKey)
  window.clearInterval(clockTimer)
})

watch(() => route.fullPath, load, { immediate: true })
</script>
