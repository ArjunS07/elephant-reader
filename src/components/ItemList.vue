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
          <button v-if="from === 'feed'" type="button" :class="{ strong: !row.state.inLater }" @click="emitLater(row)">
            {{ row.state.inLater ? 'Remove from later' : 'Read later' }}
          </button>
          <button v-if="from === 'feed' && row.state.readAt" type="button" @click="$emit('unread', row.item.id)">Unread</button>
          <button v-if="from === 'later'" type="button" @click="$emit('read', row.item.id)">Mark read</button>
          <button v-if="from === 'later'" type="button" @click="$emit('removeLater', row.item.id)">Remove</button>
          <button v-if="from === 'read'" type="button" class="strong" @click="$emit('unread', row.item.id)">Mark unread</button>
          <button v-if="from === 'read'" type="button" @click="emitLater(row)">
            {{ row.state.inLater ? 'Remove from later' : 'Read later' }}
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
  return row.item.createdAt ?? row.item.publishedAt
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
  } else openAction(row.item.actionUrl)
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
  } else if (row && event.key === 's') {
    event.preventDefault()
    emitLater(row)
  } else if (row && event.key === 'r') {
    event.preventDefault()
    emitRead(row)
  }
}

onMounted(() => window.addEventListener('keydown', onKey))
onBeforeUnmount(() => window.removeEventListener('keydown', onKey))
</script>
