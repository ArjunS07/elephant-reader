<template>
  <main class="page">
    <header class="page-title split-title sources-title">
      <h1>Sources</h1>
      <div class="toolbar-actions">
        <button type="button" class="button secondary" @click="adding = !adding">{{ adding ? 'Cancel' : 'Add source' }}</button>
        <button type="button" class="button secondary" @click="fileInput?.click()">Import</button>
        <template v-if="exporting">
          <a class="button secondary" href="/v1/sources/export?format=opml" download @click="exporting = false">OPML</a>
          <a class="button secondary" href="/v1/sources/export?format=json" download @click="exporting = false">JSON</a>
        </template>
        <button v-else type="button" class="button secondary" title="Download your sources as OPML or JSON" @click="exporting = true">Export</button>
        <button type="button" class="button secondary" :disabled="busy === 'all'" @click="runSync()">{{ busy === 'all' ? 'Syncing…' : 'Sync all' }}</button>
        <input ref="fileInput" type="file" hidden accept=".csv,.opml,.xml,text/csv,text/xml,application/xml" @change="onFile" />
      </div>
    </header>

    <form v-if="adding" class="source-form" @submit.prevent="save">
      <button v-if="byEmail" type="button" class="inbox-address" title="Copy" @click="copyInbox">
        <span>{{ inbox }}</span>
        <svg v-if="copied" viewBox="0 0 16 16" aria-label="Copied"><path d="m3.5 8.5 3 3 6-7" /></svg>
        <svg v-else viewBox="0 0 16 16" aria-hidden="true"><path d="M5.5 5.5h7v7h-7zM10.5 5.5v-2h-7v7h2" /></svg>
      </button>
      <div v-else class="form-grid">
        <label><span>Name</span><input v-model="name" required /></label>
        <label><span>Feed URL</span><input v-model="feedUrl" type="url" placeholder="https://example.com/feed.xml" /></label>
      </div>
      <div class="form-footer">
        <div class="filter-row">
          <button v-for="entry in addTypes" :key="entry.id" type="button" :aria-pressed="kind === entry.id" @click="kind = entry.id">{{ entry.id }}</button>
        </div>
        <button v-if="!byEmail" class="button primary" type="submit">Add source</button>
      </div>
    </form>

    <div class="source-controls">
      <div class="filter-row" role="tablist" aria-label="Source categories">
        <button v-for="tabName in visibleTabs" :key="tabName" type="button" role="tab" :aria-pressed="activeTab === tabName" @click="tab = tabName">
          {{ tabName }} <span>{{ counts[tabName] }}</span>
        </button>
      </div>
      <label class="search-box compact">
        <svg viewBox="0 0 20 20" aria-hidden="true"><circle cx="8.5" cy="8.5" r="5.5" /><path d="m12.5 12.5 4 4" /></svg>
        <input v-model="query" type="search" placeholder="Filter" aria-label="Filter sources" />
      </label>
    </div>

    <p v-if="!ready && !sources.length" class="status-line">Loading…</p>
    <p v-if="error" class="status-line error">{{ error }}</p>
    <p v-if="notice" class="status-line success">{{ notice }}</p>
    <div class="source-list">
      <article v-for="source in visibleSources" :key="source.id" class="source-row" :class="{ paused: !source.enabled }">
        <RouterLink :to="{ name: 'feed', query: { source: source.id } }" class="source-copy">
          <strong>{{ source.name }}</strong>
          <span v-if="cue(source)">{{ cue(source) }}</span>
        </RouterLink>
        <div class="source-actions">
          <template v-if="pendingDelete === source.id">
            <span class="confirm-prompt">Delete source?</span>
            <button type="button" class="danger-link confirm" :disabled="busy === source.id" @click="remove(source)">Confirm</button>
            <button type="button" :disabled="busy === source.id" @click="pendingDelete = ''">Cancel</button>
          </template>
          <template v-else>
            <button v-for="mark in rankMarks" :key="mark.rank" type="button" class="rank-mark" :data-on="source.config?.rank === mark.rank" :title="mark.title" :aria-label="mark.title" :aria-pressed="source.config?.rank === mark.rank" @click="rankSource(source.id, mark.rank)">
              <svg viewBox="0 0 16 16" aria-hidden="true"><path :d="mark.path" /></svg>
            </button>
            <button type="button" @click="toggleSource(source.id)">{{ source.enabled ? 'Pause' : 'Resume' }}</button>
            <button v-if="source.feedUrl || source.sourceType === 'hn'" type="button" :disabled="busy === source.id" @click="runSync(source.id)">{{ busy === source.id ? 'Syncing…' : 'Sync' }}</button>
            <button type="button" class="danger-link" @click="pendingDelete = source.id">Delete</button>
          </template>
        </div>
      </article>
    </div>
  </main>
</template>

<script setup lang="ts">
import { computed, ref } from 'vue'
import { createSource, deleteSource, importSources, syncAllAndWait, syncSource } from '../api.ts'
import { hostname, relativeTime } from '../lib/format.ts'
import { FORMAT_LABELS, sourceInFormat, sourceTabNames } from '../lib/folders.ts'
import { useLibrary } from '../lib/store.ts'
import type { Source } from '../types.ts'

const addTypes = ([
  { sourceType: 'papers', openMode: 'reader' },
  { sourceType: 'rss', openMode: 'reader' },
  { sourceType: 'newsletter', openMode: 'reader' },
  { sourceType: 'hn', openMode: 'reader' },
  { sourceType: 'podcast', openMode: 'reader' },
  { sourceType: 'youtube', openMode: 'external' },
  { sourceType: 'snapshot', openMode: 'external' },
] as const).map((entry) => ({ ...entry, id: FORMAT_LABELS[entry.sourceType], folder: FORMAT_LABELS[entry.sourceType] }))

const { sources, inbox, ready, reloadSources, toggleSource, rankSource } = useLibrary()
const tab = ref('All')
const query = ref('')
const adding = ref(false)
const exporting = ref(false)
const name = ref('')
const feedUrl = ref('')
const kind = ref('RSS')
const copied = ref(false)
const notice = ref('')
const error = ref('')
const busy = ref('')
const pendingDelete = ref('')
const fileInput = ref<HTMLInputElement | null>(null)

// Emailed newsletters add themselves when their first letter arrives, so
// adding one means signing up with the inbox address.
const byEmail = computed(() => kind.value === FORMAT_LABELS.newsletter && Boolean(inbox.value))

async function copyInbox() {
  await navigator.clipboard.writeText(inbox.value)
  copied.value = true
  setTimeout(() => { copied.value = false }, 1500)
}

const rankMarks = [
  { rank: 'more', title: 'More in Mixed', path: 'M4 10l4-4 4 4' },
  { rank: 'less', title: 'Less in Mixed', path: 'M4 6l4 4 4-4' },
] as const

function cue(source: Source) {
  const details = [source.lastError?.trim() || source.emailAlias || (source.feedUrl ? hostname(source.feedUrl) : ''), relativeTime(source.lastFetchedAt)]
  return details.filter(Boolean).join(', ')
}
const visibleTabs = computed(() => sourceTabNames(sources.value))
const activeTab = computed(() => visibleTabs.value.includes(tab.value) ? tab.value : 'All')
const counts = computed(() => Object.fromEntries(visibleTabs.value.map((value) => [value, sources.value.filter((source) => sourceInFormat(source, value)).length])))
const visibleSources = computed(() => {
  const needle = query.value.trim().toLowerCase()
  return sources.value.filter((source) => sourceInFormat(source, activeTab.value) && (!needle || [source.name, source.feedUrl, source.emailAlias].join(' ').toLowerCase().includes(needle)))
})

function youtubeFeed(value: string) {
  try {
    const url = new URL(value)
    const parts = url.pathname.split('/').filter(Boolean)
    const index = parts.indexOf('channel')
    if (index >= 0 && parts[index + 1]) return `https://www.youtube.com/feeds/videos.xml?channel_id=${parts[index + 1]}`
  } catch { /* server will validate */ }
  return value
}

async function save() {
  const spec = addTypes.find((entry) => entry.id === kind.value) ?? addTypes[1]
  error.value = ''
  try {
    const url = spec.sourceType === 'youtube' ? youtubeFeed(feedUrl.value.trim()) : feedUrl.value.trim()
    const created = await createSource({ name: name.value.trim(), sourceType: spec.sourceType, folder: spec.folder, defaultOpenMode: spec.openMode, defaultQueue: 'feed', feedUrl: url })
    notice.value = `Added ${created.name}`
    // Fetch it now rather than at the next scheduled sync.
    if (created.feedUrl || created.sourceType === 'hn') {
      void syncSource(created.id).then((result) => {
        notice.value = `Added ${created.name}: ${result.itemsAdded} ${result.itemsAdded === 1 ? 'item' : 'items'}.`
        return reloadSources()
      }, () => undefined)
    }
    name.value = ''
    feedUrl.value = ''
    adding.value = false
    await reloadSources()
  } catch (reason) {
    error.value = reason instanceof Error ? reason.message : 'Could not add source'
  }
}

async function runSync(id?: string) {
  busy.value = id ?? 'all'
  error.value = ''
  try {
    if (id) {
      const result = await syncSource(id)
      notice.value = `Synced ${result.synced}; ${result.itemsAdded} new, ${result.notModified} unchanged, ${result.failed} failed.`
    } else {
      // Sync all runs in the background on the server; follow it to the end.
      const status = await syncAllAndWait((progress) => {
        notice.value = `Syncing ${progress.completed + progress.failed} of ${progress.total} sources…`
      })
      notice.value = `Synced ${status.completed} of ${status.total} sources${status.failed ? `; ${status.failed} failed` : ''}.`
    }
    await reloadSources()
  } catch (reason) {
    error.value = reason instanceof Error ? reason.message : 'Could not sync'
  } finally { busy.value = '' }
}

async function remove(source: Source) {
  busy.value = source.id
  try {
    await deleteSource(source.id)
    pendingDelete.value = ''
    await reloadSources()
  } catch (reason) {
    error.value = reason instanceof Error ? reason.message : 'Could not delete source'
  } finally { busy.value = '' }
}

async function onFile(event: Event) {
  const input = event.target as HTMLInputElement
  const file = input.files?.[0]
  input.value = ''
  if (!file) return
  try {
    const result = await importSources(file)
    notice.value = `Added ${result.added} sources; ${result.skipped} skipped.`
    await reloadSources()
  } catch (reason) {
    error.value = reason instanceof Error ? reason.message : 'Could not import sources'
  }
}
</script>
