<template>
  <ul v-if="rows.length" class="item-list">
    <li
      v-for="row in rows"
      :key="row.item.id"
      :data-item-id="row.item.id"
      :data-active="activeId === row.item.id"
      :data-read="row.state.readAt != null"
      class="item-row"
    >
      <component
        :is="row.item.openMode === 'reader' ? RouterLink : 'a'"
        v-bind="itemLink(row)"
        class="item-copy"
        @focus="activeId = row.item.id"
        @click="openedExternally(row)"
      >
        <span class="item-title">
          {{ row.item.title }}
          <svg v-if="row.item.openMode !== 'reader'" class="external-icon" viewBox="0 0 16 16" aria-label="Opens externally">
            <path d="M6 4.5H4.5V11.5H11.5V10M8 4.5h3.5V8M11.5 4.5 7 9" />
          </svg>
        </span>
        <span class="item-byline">
          <span v-if="row.item.author">{{ row.item.author }}</span>
          <span v-if="sourceName(row)">{{ sourceName(row) }}</span>
        </span>
        <span v-if="labLine(row.item)" class="item-lab">{{ labLine(row.item) }}</span>
        <span v-if="auxParts(row).length" class="item-meta">
          <span v-for="part in auxParts(row)" :key="part">{{ part }}</span>
        </span>
        <span v-if="from !== 'read' && row.item.excerpt" class="item-excerpt">{{ row.item.excerpt }}</span>
      </component>

      <div class="item-side">
        <time :datetime="eventTime(row)" :title="timeTitle(row)" class="item-time">{{ timeLabel(row) }}</time>
        <div class="item-actions">
          <!-- Read and Later are exclusive: read items offer the way back. -->
          <template v-if="row.state.readAt">
            <button type="button" class="strong" @click="$emit('later', row.item.id)">Move to Later</button>
            <button type="button" @click="$emit('unread', row.item.id)">Mark unread</button>
          </template>
          <template v-else-if="row.state.inLater">
            <button v-if="from === 'later'" type="button" class="strong" @click="$emit('read', row.item.id)">Mark read</button>
            <button type="button" @click="$emit('removeLater', row.item.id)">{{ from === 'later' ? 'Remove' : 'Remove from Later' }}</button>
          </template>
          <button v-else type="button" class="strong" @click="$emit('later', row.item.id)">Read later</button>
          <button
            type="button"
            class="favorite-toggle"
            :data-on="row.state.favoritedAt != null"
            :aria-pressed="row.state.favoritedAt != null"
            :aria-label="row.state.favoritedAt ? 'Remove from favorites' : 'Favorite'"
            :title="row.state.favoritedAt ? 'Remove from favorites' : 'Favorite'"
            @click="toggleFavorite(row.item.id)"
          >
            <svg viewBox="0 0 16 16"><path d="m8 2.6 1.6 3.4 3.7.4-2.8 2.5.8 3.7L8 10.7l-3.3 1.9.8-3.7-2.8-2.5 3.7-.4z" /></svg>
          </button>
          <a v-if="row.item.discussionUrl" :href="row.item.discussionUrl" target="_blank" rel="noopener noreferrer" aria-label="Discussion" title="Discussion" class="discussion-link">
            <svg viewBox="0 0 16 16"><path d="M3.25 3.75h9.5v6.25H6.4L3.25 12.4V3.75z" /></svg>
          </a>
        </div>
      </div>
    </li>
  </ul>
  <p v-else-if="!loading" class="empty-state">Nothing here yet.</p>
</template>

<script setup lang="ts">
import { nextTick, onBeforeUnmount, onMounted, ref } from 'vue'
import { RouterLink, useRouter } from 'vue-router'
import { auxiliaryParts, formatDate, openAction, readPercent } from '../lib/format.ts'
import { labLine } from '../lib/quotes.ts'
import { useLibrary } from '../lib/store.ts'
import type { RowModel } from '../types.ts'

const props = withDefaults(defineProps<{
  rows: RowModel[]
  from: 'feed' | 'later' | 'read'
  loading?: boolean
  showProgress?: boolean
}>(), { loading: false, showProgress: false })
const emit = defineEmits<{
  later: [id: string]
  removeLater: [id: string]
  read: [id: string]
  unread: [id: string]
}>()
const router = useRouter()
const { toggleFavorite } = useLibrary()
const activeId = ref<string | null>(null)

function itemLink(row: RowModel) {
  if (row.item.openMode === 'reader') {
    return { to: { name: 'item', params: { id: row.item.id }, query: { from: props.from } } }
  }
  return { href: row.item.actionUrl, target: '_blank', rel: 'noopener noreferrer' }
}

function sourceName(row: RowModel) {
  return row.source.name !== row.item.author ? row.source.name : ''
}

function eventTime(row: RowModel) {
  if (props.from === 'read') return row.state.readAt ?? row.item.publishedAt
  if (props.from === 'later') return row.state.savedAt ?? row.item.publishedAt
  // The feed groups and sorts by publish time, so it shows publish time too.
  return row.item.publishedAt
}

function timeTitle(row: RowModel) {
  const date = new Date(eventTime(row))
  return Number.isNaN(date.getTime()) ? '' : date.toLocaleString()
}

function timeLabel(row: RowModel) {
  if (props.from !== 'feed') return formatDate(eventTime(row))
  const value = new Date(eventTime(row))
  if (Number.isNaN(value.getTime())) return ''
  return value.toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' })
}

function auxParts(row: RowModel) {
  const progress = props.showProgress ? readPercent(row.state.readProgress) : null
  return auxiliaryParts(row.item, progress ? [progress] : [])
}

function openRow(row: RowModel) {
  if (row.item.openMode === 'reader') {
    void router.push({ name: 'item', params: { id: row.item.id }, query: { from: props.from } })
  } else {
    openAction(row.item.actionUrl)
    openedExternally(row)
  }
}

// Opening a link post in a new tab is reading it, as a reader marks an
// article read when you finish it.
function openedExternally(row: RowModel) {
  if (row.item.openMode !== 'reader' && !row.state.readAt) emit('read', row.item.id)
}

function emitLater(row: RowModel) {
  if (row.state.inLater) emit('removeLater', row.item.id)
  else emit('later', row.item.id)
}

function emitRead(row: RowModel) {
  if (row.state.readAt) emit('unread', row.item.id)
  else emit('read', row.item.id)
}

async function move(delta: number) {
  if (!props.rows.length) return
  const current = props.rows.findIndex((row) => row.item.id === activeId.value)
  const index = current < 0
    ? (delta > 0 ? 0 : props.rows.length - 1)
    : Math.min(props.rows.length - 1, Math.max(0, current + delta))
  activeId.value = props.rows[index]?.item.id ?? null
  await nextTick()
  if (activeId.value) document.querySelector<HTMLElement>(`[data-item-id="${CSS.escape(activeId.value)}"]`)?.scrollIntoView({ block: 'nearest' })
}

function onKey(event: KeyboardEvent) {
  if (event.metaKey || event.ctrlKey || event.altKey) return
  const target = event.target
  if (target instanceof HTMLElement && target.closest('input, textarea, button, a, [contenteditable="true"]')) return
  const row = props.rows.find((entry) => entry.item.id === activeId.value)
  if (event.key === 'j' || event.key === 'k') {
    event.preventDefault()
    void move(event.key === 'j' ? 1 : -1)
  } else if (row && event.key === 'Enter') {
    event.preventDefault()
    openRow(row)
  } else if (row && event.key === 'o') {
    event.preventDefault()
    openAction(row.item.actionUrl)
    openedExternally(row)
  } else if (row && event.key === 's') {
    event.preventDefault()
    emitLater(row)
  } else if (row && event.key === 'r') {
    event.preventDefault()
    emitRead(row)
  } else if (row && event.key === 'f') {
    event.preventDefault()
    toggleFavorite(row.item.id)
  }
}

onMounted(() => window.addEventListener('keydown', onKey))
onBeforeUnmount(() => window.removeEventListener('keydown', onKey))
</script>
