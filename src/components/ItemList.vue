<template>
  <ul v-if="rows.length" class="item-list">
    <li
      v-for="row in rows"
      :key="row.item.id"
      :data-item-id="row.item.id"
      :data-active="activeId === row.item.id"
      :data-read="marksRead && row.state.readAt != null"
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
        <span v-if="excerpts && row.item.excerpt" class="item-excerpt">{{ row.item.excerpt }}</span>
      </component>

      <div class="item-side">
        <time :datetime="eventTime(row)" :title="timeTitle(row)" class="item-time">{{ timeLabel(row) }}</time>
        <ItemActions :state="row.state" :discussion-url="row.item.discussionUrl" :list="list" @act="act(row, $event)" />
      </div>
    </li>
  </ul>
  <p v-else-if="!loading" class="empty-state">Empty</p>
</template>

<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { RouterLink, useRouter } from 'vue-router'
import { auxiliaryParts, formatDate, openAction, readPercent } from '../lib/format.ts'
import { labLine } from '../lib/quotes.ts'
import { can, leaves, showsExcerpt, showsMark, sortTime, toggle, type Action, type ListId } from '../lib/shelf.ts'
import { useLibrary } from '../lib/store.ts'
import type { RowModel } from '../types.ts'
import ItemActions from './ItemActions.vue'

const props = withDefaults(defineProps<{
  rows: RowModel[]
  list: ListId
  // The feed narrowed to one source: every row has it, so rows drop it.
  oneSource?: boolean
  loading?: boolean
  showProgress?: boolean
}>(), { oneSource: false, loading: false, showProgress: false })
const router = useRouter()
const { perform, trashItem, setNav } = useLibrary()
const activeId = ref<string | null>(null)

// A row marks only what can differ from the rows around it.
const marksRead = computed(() => showsMark(props.list, 'read'))
const excerpts = computed(() => showsExcerpt(props.list))

// The reader's next and previous follow this list as you see it.
watch(() => props.rows, (rows) => setNav(props.list, rows), { immediate: true })

function act(row: RowModel, action: Action) {
  if (action === 'trash') trashItem(row.item.id, row.item.title)
  else perform(row.item.id, action, row.state)
}

function itemLink(row: RowModel) {
  if (row.item.openMode === 'reader') {
    return { to: { name: 'item', params: { id: row.item.id }, query: { from: props.list } } }
  }
  return { href: row.item.actionUrl, target: '_blank', rel: 'noopener noreferrer' }
}

function sourceName(row: RowModel) {
  if (props.oneSource) return ''
  return row.source.name !== row.item.author ? row.source.name : ''
}

function eventTime(row: RowModel) {
  return sortTime(props.list, row)
}

function timeTitle(row: RowModel) {
  const date = new Date(eventTime(row))
  return Number.isNaN(date.getTime()) ? '' : date.toLocaleString()
}

// The feed is one day, so the time of day.
function timeLabel(row: RowModel) {
  if (props.list !== 'feed') return formatDate(eventTime(row))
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
    void router.push({ name: 'item', params: { id: row.item.id }, query: { from: props.list } })
  } else {
    openAction(row.item.actionUrl)
  }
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

// Keys run only what the row offers. When the row leaves the list, the next
// one becomes active.
function keyAction(row: RowModel, key: string): Action | null {
  switch (key) {
    case 's': return toggle(row.state, 'later', 'unlater')
    case 'r': return toggle(row.state, 'read', 'unread')
    case 'f': return toggle(row.state, 'favorite', 'unfavorite')
    // # is Trash's own toggle; Delete only ever deletes.
    case '#': return toggle(row.state, 'trash', 'restore')
    case 'Delete':
    case 'Backspace': return can(row.state, 'trash') ? 'trash' : null
    default: return null
  }
}

function onKey(event: KeyboardEvent) {
  if (event.metaKey || event.ctrlKey || event.altKey) return
  const target = event.target
  if (target instanceof HTMLElement && target.closest('input, textarea, button, a, [contenteditable="true"]')) return
  const row = props.rows.find((entry) => entry.item.id === activeId.value)
  if (event.key === 'j' || event.key === 'k') {
    event.preventDefault()
    void move(event.key === 'j' ? 1 : -1)
    return
  }
  if (!row) return
  if (event.key === 'Enter') {
    event.preventDefault()
    openRow(row)
    return
  }
  if (event.key === 'o') {
    event.preventDefault()
    openAction(row.item.actionUrl)
    return
  }
  const action = keyAction(row, event.key)
  if (!action) return
  event.preventDefault()
  const index = props.rows.indexOf(row)
  const next = props.rows[index + 1] ?? props.rows[index - 1]
  const leaving = leaves(props.list, row.state, action)
  act(row, action)
  if (leaving) activeId.value = next?.item.id ?? null
}

onMounted(() => window.addEventListener('keydown', onKey))
onBeforeUnmount(() => window.removeEventListener('keydown', onKey))
</script>
