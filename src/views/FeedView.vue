<template>
  <main class="page page-feed">
    <div class="feed-head">
      <div class="filter-row" aria-label="Folders">
        <button v-for="(entry, index) in folders" :key="entry.id" type="button" :aria-pressed="!sourceId && folderId === entry.id" :title="index < 9 ? `${entry.name} (${index + 1})` : entry.name" @click="setFolder(entry.id)">{{ entry.name }}</button>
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
        <div class="sort-toggle" role="group" aria-label="Sort order">
          <span class="sort-label">Sort</span>
          <button type="button" :aria-pressed="order === 'mixed'" title="Spread out sources and similar topics" @click="setOrder('mixed')">Mixed</button>
          <button type="button" :aria-pressed="order === 'newest'" title="Newest first, in time order" @click="setOrder('newest')">Newest</button>
        </div>
        <button type="button" :disabled="refreshing" @click="refresh">Refresh</button>
      </div>
    </div>
    <p v-if="order === 'mixed' && !sourceId && !noteDismissed" class="feed-note">
      <span>Mixed spreads out sources and similar topics, so one busy feed like Hacker News doesn’t fill the top. Times can be out of order. Nothing is hidden; choose Newest for time order.</span>
      <button type="button" @click="dismissNote">Got it</button>
    </p>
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
import { RouterLink, useRoute, useRouter } from 'vue-router'
import { feed, markSeen, syncAll, syncStatus, type FeedOrder } from '../api.ts'
import DayNav from '../components/DayNav.vue'
import ItemList from '../components/ItemList.vue'
import { isDayKey, relativeTime } from '../lib/format.ts'
import { useLibrary } from '../lib/store.ts'
import type { FeedResponse } from '../types.ts'

const route = useRoute()
const router = useRouter()
const { sources, folders, lastFolder, feedCache, stateFor, rememberStates, saveLater, removeLater, markRead, markUnread, reloadSources } = useLibrary()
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
// The explanation shows under the header until dismissed once.
const NOTE_KEY = 'elephant.mixedNoteDismissed'
const noteDismissed = ref(localStorage.getItem(NOTE_KEY) === '1')
function dismissNote() {
  noteDismissed.value = true
  localStorage.setItem(NOTE_KEY, '1')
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
    const folder = folderId.value
    const next = await feed({ day: day.value || undefined, folder, sourceId: sourceId.value || undefined, order: order.value })
    if (id !== requestId) return
    data.value = next
    lastFolder.value = folder
    rememberStates(next.items.map((row) => [row.item.id, row.state]))
    feedCache.set(key, next)
    feedCache.set(feedKey(next.day, folder, sourceId.value), next)
    if (!sourceId.value) {
      pinShown(folder, next)
      prefetchFolders()
    }
    // /feed stays a plain URL that always shows the newest day, so a bookmark
    // or pinned tab never freezes on the day it was saved.
  } catch (reason) {
    if (id === requestId) error.value = reason instanceof Error ? reason.message : 'Could not load the feed'
  } finally {
    if (id === requestId) loading.value = false
  }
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
        const next = await feed({ folder: entry.id, order: order.value })
        feedCache.set(key, next)
        feedCache.set(feedKey(next.day, entry.id, ''), next)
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
