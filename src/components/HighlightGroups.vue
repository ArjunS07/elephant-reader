<template>
  <div v-if="groups.length" class="hl-groups">
    <section v-for="group in groups" :key="group.item.id" class="hl-group">
      <header class="hl-head">
        <RouterLink v-if="group.item.openMode === 'reader'" :to="{ name: 'item', params: { id: group.item.id }, query: { from: 'highlights' } }" class="item-title">{{ group.item.title }}</RouterLink>
        <a v-else :href="group.item.actionUrl" target="_blank" rel="noopener noreferrer" class="item-title">{{ group.item.title }}</a>
        <span class="item-byline">
          <span v-if="group.item.author">{{ group.item.author }}</span>
          <span v-if="group.source.name !== group.item.author">{{ group.source.name }}</span>
        </span>
        <time :datetime="group.highlightedAt" class="item-time">{{ shortDate(group.highlightedAt) }}</time>
      </header>
      <ul class="hl-list">
        <li
          v-for="entry in group.highlights"
          :key="entry.id"
          class="hl"
          :data-color="entry.color"
          :data-open="openId === entry.id"
        >
          <component
            :is="group.item.openMode === 'reader' ? RouterLink : 'a'"
            v-bind="quoteLink(group, entry)"
            class="hl-quote"
          >
            <blockquote>{{ entry.quote }}</blockquote>
          </component>
          <textarea
            v-if="editingId === entry.id"
            ref="noteInput"
            class="hl-note-edit"
            rows="2"
            aria-label="Note"
            :value="entry.note"
            @input="library.updateHighlight(entry, { note: ($event.target as HTMLTextAreaElement).value })"
            @keydown.escape="editingId = ''"
            @blur="editingId = ''"
          />
          <p v-else-if="entry.note.trim()" class="hl-note">{{ entry.note }}</p>
          <div v-if="paletteId === entry.id" class="highlight-palette">
            <button
              v-for="color in COLORS"
              :key="color"
              type="button"
              class="color-swatch"
              :class="{ selected: entry.color === color }"
              :data-color="color"
              :aria-label="color"
              @click="recolor(entry, color)"
            />
          </div>
          <button type="button" class="hl-more" aria-label="Actions" :aria-expanded="openId === entry.id" @click="openId = openId === entry.id ? '' : entry.id">
            <svg viewBox="0 0 16 16" aria-hidden="true"><circle cx="3.5" cy="8" r="1" /><circle cx="8" cy="8" r="1" /><circle cx="12.5" cy="8" r="1" /></svg>
          </button>
          <div class="hl-actions">
            <button type="button" class="hl-color" :data-color="entry.color" aria-label="Color" title="Color" @click="paletteId = paletteId === entry.id ? '' : entry.id" />
            <button type="button" aria-label="Note" title="Note" @click="editNote(entry)">
              <svg viewBox="0 0 16 16" aria-hidden="true"><path d="M3.5 12.5 4 10l6.5-6.5 2 2L6 12z" /></svg>
            </button>
            <button type="button" aria-label="Copy" title="Copy" @click="copy(group, entry)">
              <svg viewBox="0 0 16 16" aria-hidden="true"><rect x="5.5" y="5.5" width="7" height="7" rx="1" /><path d="M3.5 10.5v-7h7" /></svg>
            </button>
            <button type="button" aria-label="Delete" title="Delete" @click="remove(entry)">
              <svg viewBox="0 0 16 16" aria-hidden="true"><path d="M3 4.5h10M6.5 4.5V3h3v1.5M4.5 4.5l.6 8.5h5.8l.6-8.5" /></svg>
            </button>
          </div>
        </li>
      </ul>
    </section>
  </div>
  <p v-else-if="!loading" class="empty-state">Empty</p>
  <div v-if="removed" class="undo-bar" role="status">
    <span class="undo-text">Highlight removed</span>
    <button type="button" @click="undoRemove">Undo</button>
    <button type="button" class="undo-close" aria-label="Dismiss" @click="removed = null">×</button>
  </div>
</template>

<script setup lang="ts">
import { nextTick, onBeforeUnmount, ref } from 'vue'
import { RouterLink } from 'vue-router'
import { useLibrary } from '../lib/store.ts'
import type { Highlight, HighlightColor, HighlightGroup } from '../types.ts'

defineProps<{ groups: HighlightGroup[]; loading: boolean }>()

const COLORS: HighlightColor[] = ['amber', 'coral', 'sage', 'lavender', 'plum']
const library = useLibrary()
const openId = ref('')
const paletteId = ref('')
const editingId = ref('')
const noteInput = ref<HTMLTextAreaElement[]>([])
const removed = ref<Highlight | null>(null)
let removedTimer = 0

function quoteLink(group: HighlightGroup, entry: Highlight) {
  if (group.item.openMode === 'reader') return { to: { name: 'item', params: { id: group.item.id }, query: { from: 'read', h: entry.id } } }
  return { href: group.item.actionUrl, target: '_blank', rel: 'noopener noreferrer' }
}

function shortDate(value: string) {
  const date = new Date(value)
  return Number.isNaN(date.getTime()) ? '' : date.toLocaleDateString(undefined, { month: 'short', day: 'numeric' })
}

function recolor(entry: Highlight, color: HighlightColor) {
  paletteId.value = ''
  library.updateHighlight(entry, { color })
}

async function editNote(entry: Highlight) {
  editingId.value = entry.id
  await nextTick()
  noteInput.value[0]?.focus()
}

function markdown(group: HighlightGroup, entry: Highlight) {
  const quote = `> ${entry.quote.replace(/\n/g, '\n> ')}`
  const note = entry.note.trim() ? `\n\n${entry.note.trim()}` : ''
  const url = group.item.canonicalUrl || group.item.actionUrl
  return `${quote}${note}\n\n— ${url ? `[${group.item.title}](${url})` : group.item.title}`
}

function copy(group: HighlightGroup, entry: Highlight) {
  void navigator.clipboard?.writeText(markdown(group, entry))
  openId.value = ''
}

function remove(entry: Highlight) {
  library.deleteHighlight(entry)
  openId.value = ''
  removed.value = entry
  window.clearTimeout(removedTimer)
  removedTimer = window.setTimeout(() => { removed.value = null }, 6000)
}

function undoRemove() {
  if (removed.value) library.restoreHighlight(removed.value)
  removed.value = null
}

onBeforeUnmount(() => window.clearTimeout(removedTimer))
</script>
