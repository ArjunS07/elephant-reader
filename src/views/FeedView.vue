<template>
  <main class="page page-feed">
    <div class="feed-head">
      <div class="filter-row" aria-label="Folders">
        <button v-for="(entry, index) in folders.length > 1 || sourceId ? folders : []" :key="entry.id" type="button" :aria-pressed="!sourceId && folderId === entry.id" :title="index < 9 ? `${entry.name} (${index + 1})` : entry.name" @click="setFolder(entry.id)">{{ entry.name }}</button>
        <button v-if="activeSource" type="button" aria-pressed="true" @click="setFolder(folderId)">{{ activeSource.name }}</button>
        <RouterLink :to="{ name: 'folder', params: { id: folderId } }" class="chip-icon" title="Folder rules" aria-label="Folder rules">
          <svg viewBox="0 0 20 20" aria-hidden="true"><path d="M3 6h9M15 6h2M3 14h2M8 14h9" /><circle cx="13.5" cy="6" r="1.6" /><circle cx="6.5" cy="14" r="1.6" /></svg>
        </RouterLink>
        <RouterLink :to="{ name: 'folder', params: { id: 'new' } }" class="chip-icon" title="New folder" aria-label="New folder">
          <svg viewBox="0 0 20 20" aria-hidden="true"><path d="M10 4.5v11M4.5 10h11" /></svg>
        </RouterLink>
      </div>
      <DayNav
        v-if="data?.day"
        :day="value?.day ?? (day || data.latest || data.day)"
        :earliest="data.earliest || data.day"
        :latest="data.latest || data.day"
        :counts="data.counts"
        :previous="data.prevDay"
        :next="data.nextDay"
        @day="goDay"
      />
      <div class="feed-tools">
        <span v-if="updated" class="feed-updated" :title="newestFetch ?? ''">Updated {{ updated }}</span>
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
        <button type="button" :disabled="refreshing" :aria-busy="refreshing" @click="refresh">Refresh</button>
      </div>
    </div>
    <ItemList v-if="value" :rows="rows" list="feed" :one-source="!!sourceId" />
    <ListStatus :status="status(!rows.length)" :error="error" @retry="load" />
    <p v-if="refreshError || (error && rows.length)" class="status-line error">{{ refreshError || error }}</p>
  </main>
</template>

<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { RouterLink, useRoute, useRouter } from 'vue-router'
import { feed, feedRequest, markSeen, syncAllAndWait, type FeedOrder } from '../api.ts'
import DayNav from '../components/DayNav.vue'
import ItemList from '../components/ItemList.vue'
import ListStatus from '../components/ListStatus.vue'
import { useLoaded } from '../lib/loaded.ts'
import { isDayKey, relativeTime } from '../lib/format.ts'
import { inList } from '../lib/shelf.ts'
import { useLibrary } from '../lib/store.ts'
import type { FeedResponse } from '../types.ts'

const route = useRoute()
const router = useRouter()
const { sources, folders, lastFolder, feedCache, stateFor, rememberStates, reloadSources } = useLibrary()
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

const INBOX = 'fld_inbox'
// A folder id from the URL; anything else, including old label links, is Inbox.
const folderId = computed(() => {
  const value = typeof route.query.folder === 'string' ? route.query.folder : ''
  return /^fld_[\w-]{1,40}$/.test(value) ? value : INBOX
})
const sourceId = computed(() => typeof route.query.source === 'string' ? route.query.source : '')
const day = computed(() => typeof route.params.day === 'string' && isDayKey(route.params.day) ? route.params.day : '')
const activeSource = computed(() => sources.value.find((source) => source.id === sourceId.value))
function feedKey(dayKey: string, folder: string, source: string) {
  return JSON.stringify({ day: dayKey, folder, source, order: order.value })
}
const cacheKey = computed(() => feedKey(day.value, folderId.value, sourceId.value))
const { held, value, error, status, load: loadPage } = useLoaded<FeedResponse>({
  key: () => cacheKey.value,
  request: () => feedRequest({ day: day.value || undefined, folder: folderId.value, sourceId: sourceId.value || undefined, order: order.value }),
  cache: feedCache,
  onAnswer: (next) => rememberStates(next.items.map((row) => [row.item.id, row.state])),
})
// The day bar keeps the last page's days until the next one comes.
const data = computed(() => held.value?.value ?? null)
const rows = computed(() => (value.value?.items ?? [])
  .map((row) => ({ ...row, state: stateFor(row.item.id, row.state) }))
  .filter((row) => inList('feed', row.state)))
const refreshing = ref(false)
const refreshError = ref('')
const clock = ref(Date.now())
let clockTimer = 0
// The newest successful fetch of any source the feed is showing.
const newestFetch = computed(() => {
  const shown = sourceId.value ? sources.value.filter((source) => source.id === sourceId.value) : sources.value
  return shown.map((source) => source.lastFetchedAt).filter((at): at is string => !!at).sort().at(-1) ?? null
})
const updated = computed(() => relativeTime(newestFetch.value, clock.value))

async function load() {
  const folder = folderId.value
  const source = sourceId.value
  const next = await loadPage()
  if (!next) return
  lastFolder.value = folder
  feedCache.set(feedKey(next.day, folder, source), { value: next, asked: held.value?.asked ?? Date.now() })
  if (!source) {
    pinShown(folder, next)
    prefetchFolders()
  }
  // /feed stays a plain URL that always shows the newest day, so a bookmark
  // or pinned tab never freezes on the day it was saved.
}

function setFolder(id: string) {
  const query = { ...route.query }
  delete query.source
  if (id === INBOX) delete query.folder
  else query.folder = id
  void router.push({ name: 'feed', params: { day: day.value || undefined }, query })
}

// Items a folder has shown keep their place when a cap would swap them for
// a better arrival. Each item is sent once per page load.
const pinned = new Set<string>()
function pinShown(folder: string, response: FeedResponse) {
  const ids = response.items.map((row) => row.item.id).filter((itemId) => !pinned.has(`${folder}:${itemId}`))
  if (!ids.length) return
  for (const itemId of ids) pinned.add(`${folder}:${itemId}`)
  void markSeen(folder, ids).catch(() => { for (const itemId of ids) pinned.delete(`${folder}:${itemId}`) })
}

// Once the shown folder is in, fetch every other folder's newest day while
// the browser is idle, so switching shows a list at once. The server answers
// 304 when a folder hasn't changed.
let prefetchedOrder = ''
function prefetchFolders() {
  if (prefetchedOrder === order.value) return
  prefetchedOrder = order.value
  const run = async () => {
    for (const entry of folders.value) {
      const key = feedKey('', entry.id, '')
      if (entry.id === folderId.value || feedCache.has(key)) continue
      try {
        const asked = Date.now()
        const next = await feed({ folder: entry.id, order: order.value })
        const answer = { value: next, asked }
        feedCache.set(key, answer)
        feedCache.set(feedKey(next.day, entry.id, ''), answer)
      } catch {
        // A miss only means that folder loads when opened.
      }
    }
  }
  if (typeof window.requestIdleCallback === 'function') window.requestIdleCallback(() => void run(), { timeout: 3000 })
  else setTimeout(() => void run(), 1000)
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
  refreshError.value = ''
  try {
    await syncAllAndWait()
    await reloadSources()
    await load()
  } catch (reason) {
    refreshError.value = reason instanceof Error ? reason.message : 'Could not refresh'
  } finally {
    refreshing.value = false
  }
}

// ← and → move between days that have items; 1 to 9 switch folders.
function onKey(event: KeyboardEvent) {
  if (event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return
  const target = event.target
  if (target instanceof HTMLElement && target.closest('input, textarea, select, [contenteditable="true"]')) return
  if (/^[1-9]$/.test(event.key)) {
    const entry = folders.value[Number(event.key) - 1]
    if (entry) {
      event.preventDefault()
      setFolder(entry.id)
    }
    return
  }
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
