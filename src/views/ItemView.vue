<template>
  <main class="reader-page">
    <p v-if="loading" class="status-line reader-status">Loading article…</p>
    <div v-else-if="error" class="error-state reader-status">
      <p>{{ error }}</p>
      <button type="button" class="button secondary" @click="load">Try again</button>
    </div>
    <article v-else-if="detail && state" class="article" :class="{ paper: detail.item.metadata.kind === 'paper' }">
      <header class="article-header">
        <div class="reader-kicker">
          <button type="button" class="back-link" @click="goBack">← Back to {{ from }}</button>
          <button v-if="noteCount" type="button" class="notes-link" aria-label="Show notes" @click="focusFirstNote">
            <svg viewBox="0 0 16 16"><path d="M3.25 3.75h9.5v6.25H6.4L3.25 12.4V3.75z" /></svg>
            <span>{{ noteCount }}</span>
          </button>
        </div>
        <h1>
          <span>{{ detail.item.title }}</span>
          <a :href="detail.item.actionUrl" class="original-link" title="Open original" aria-label="Open original" v-bind="externalAttrs(detail.item.actionUrl)">
            <svg viewBox="0 0 20 20"><path d="M7 5H4.5v10.5H15V13M10 4.5h5.5V10M15.5 4.5 8.5 11.5" /></svg>
          </a>
        </h1>
      </header>
      <div ref="prose" class="article-prose" @mouseup="onMouseUp" @click="onProseClick" @keydown="onProseKey" v-html="articleContent" />

      <p v-if="tractionOf(detail.item)" class="traction">{{ tractionOf(detail.item) }}</p>
      <section v-if="quotesOf(detail.item).length" class="commentary">
        <h2>Discussion</h2>
        <figure v-for="(quote, index) in quotesOf(detail.item)" :key="index">
          <blockquote>{{ quote.text }}</blockquote>
          <figcaption>
            <a v-if="quote.url" :href="quote.url" target="_blank" rel="noopener noreferrer">{{ quote.speaker }}</a>
            <span v-else>{{ quote.speaker }}</span>
            <span v-if="quote.affiliation">{{ quote.affiliation }}</span>
            <span v-if="quote.traction">{{ quote.traction }}</span>
          </figcaption>
        </figure>
      </section>
    </article>

    <div v-if="selection" class="selection-menu" :style="{ top: `${selection.top}px`, left: `${selection.left}px` }" @mousedown.prevent>
      <button
        v-for="color in highlightColors"
        :key="color"
        type="button"
        class="color-swatch"
        :data-color="color"
        :aria-label="`Highlight ${color}`"
        @click="createHighlight(color, false)"
      />
      <button type="button" class="add-note-button" @click="createHighlight('amber', true)">Add note</button>
    </div>

    <div v-if="editor && liveHighlight" class="note-editor" :data-color="liveHighlight.color" :style="editorStyle" role="dialog" aria-label="Edit note">
      <div class="note-editor-head">
        <strong>Note</strong>
        <button type="button" aria-label="Close note editor" @click="editor = null">Done</button>
      </div>
      <textarea
        ref="noteInput"
        rows="5"
        :value="liveHighlight.note"
        placeholder="Add a thought about this passage…"
        @input="library.updateHighlight(liveHighlight.id, { note: ($event.target as HTMLTextAreaElement).value })"
      />
      <div class="highlight-palette" aria-label="Highlight color">
        <button
          v-for="color in highlightColors"
          :key="color"
          type="button"
          class="color-swatch"
          :class="{ selected: liveHighlight.color === color }"
          :data-color="color"
          :aria-label="color"
          :aria-pressed="liveHighlight.color === color"
          @click="library.updateHighlight(liveHighlight.id, { color })"
        />
      </div>
      <button type="button" class="remove-note" @click="removeCurrentHighlight">Remove highlight</button>
    </div>

    <div v-if="detail && state" class="reader-actions">
      <button type="button" :aria-pressed="state.favoritedAt != null" @click="library.toggleFavorite(detail.item.id)">{{ state.favoritedAt ? '★ Favorited' : '☆ Favorite' }}</button>
      <template v-if="state.readAt">
        <button type="button" class="primary-action" @click="library.saveLater(detail.item.id)">Move to Later</button>
        <button type="button" @click="markUnread">Mark unread</button>
      </template>
      <template v-else>
        <button type="button" @click="toggleLater">{{ state.inLater ? 'Remove from Later' : 'Read later' }}</button>
        <button type="button" class="primary-action" @click="library.markRead(detail.item.id)">Mark read</button>
      </template>
    </div>
  </main>
</template>

<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { ApiError, feed, item as getItem, later, read, type ItemDetail } from '../api.ts'
import { articleHtml } from '../lib/article.ts'
import { isHttpUrl, openAction } from '../lib/format.ts'
import { anchorFromRoot, applyHighlights, layoutNotes } from '../lib/highlight.ts'
import { quotesOf, tractionOf } from '../lib/quotes.ts'
import { useLibrary } from '../lib/store.ts'
import type { HighlightColor, OpenMode } from '../types.ts'

interface SelectionMenu { quote: string; prefix: string; suffix: string; top: number; left: number }
interface Editor { id: string; top: number; left: number }
interface NavItem { id: string; openMode: OpenMode; actionUrl: string }

const route = useRoute()
const router = useRouter()
const library = useLibrary()
const detail = ref<ItemDetail | null>(null)
const loading = ref(true)
const error = ref('')
const prose = ref<HTMLElement | null>(null)
const noteInput = ref<HTMLTextAreaElement | null>(null)
const selection = ref<SelectionMenu | null>(null)
const editor = ref<Editor | null>(null)
const navItems = ref<NavItem[]>([])
let resizeObserver: ResizeObserver | null = null
let progressTimer = 0
let scrollArmed = false
let latestProgress = 0
// Whether this visit may still mark the article read on its own. Marking it
// unread by hand turns that off until you open it again.
let autoRead = false
let loadId = 0
const highlightColors: HighlightColor[] = ['amber', 'coral', 'sage', 'lavender', 'plum']

const id = computed(() => String(route.params.id ?? ''))
const state = computed(() => detail.value ? library.stateFor(detail.value.item.id, detail.value.state) : null)
const highlights = computed(() => detail.value ? (library.highlights[detail.value.item.id] ?? detail.value.highlights) : [])
const highlightKey = computed(() => highlights.value.map((entry) => `${entry.id}:${entry.quote}:${entry.note}:${entry.color}`).join('|'))
const liveHighlight = computed(() => highlights.value.find((entry) => entry.id === editor.value?.id) ?? null)
const noteCount = computed(() => highlights.value.filter((entry) => entry.note.trim()).length)
const articleContent = computed(() => detail.value ? articleHtml(detail.value.item, detail.value.source) : '')
const from = computed<'feed' | 'later' | 'read'>(() => {
  const value = route.query.from
  if (value === 'later' || value === 'read' || value === 'feed') return value
  if (state.value?.readAt) return 'read'
  if (state.value?.inLater) return 'later'
  return 'feed'
})
const editorStyle = computed(() => editor.value ? { top: `${editor.value.top}px`, left: `${editor.value.left}px` } : {})

async function load() {
  const current = ++loadId
  loading.value = true
  error.value = ''
  detail.value = null
  try {
    const next = await getItem(id.value)
    if (current !== loadId) return
    detail.value = next
    library.rememberStates([[next.item.id, next.state]])
    library.hydrateHighlights(next.item.id, next.highlights)
    const origin = from.value
    const list = origin === 'later'
      ? await later()
      : origin === 'read'
        ? await read()
        : (await feed({ day: next.item.publishedDay })).items
    if (current === loadId) navItems.value = list.map((row) => ({ id: row.item.id, openMode: row.item.openMode, actionUrl: row.item.actionUrl }))
  } catch (reason) {
    if (current !== loadId) return
    error.value = reason instanceof ApiError && reason.status === 404 ? 'Article not found.' : reason instanceof Error ? reason.message : 'Could not load article'
  } finally {
    if (current === loadId) loading.value = false
  }
}

async function renderArticle() {
  if (!detail.value || !prose.value) return
  prose.value.innerHTML = articleContent.value
  applyHighlights(prose.value, highlights.value)
  resizeObserver?.disconnect()
  resizeObserver = new ResizeObserver(() => prose.value && layoutNotes(prose.value))
  resizeObserver.observe(prose.value)
  await nextTick()
  requestAnimationFrame(() => prose.value && layoutNotes(prose.value))
}

// Reaching the end of an article, or opening one too short to scroll, reads it.
function finishReading() {
  if (!autoRead || !detail.value || state.value?.readAt) return
  autoRead = false
  library.markRead(detail.value.item.id)
}

function markUnread() {
  if (!detail.value) return
  autoRead = false
  library.markUnread(detail.value.item.id)
}

function restoreProgress() {
  if (!detail.value) return
  latestProgress = detail.value.state.readProgress
  scrollArmed = false
  autoRead = !detail.value.state.readAt
  requestAnimationFrame(() => requestAnimationFrame(() => {
    const max = document.documentElement.scrollHeight - window.innerHeight
    if (max <= 0) finishReading()
    if (latestProgress > 0.02 && latestProgress < 0.98 && max > 0) window.scrollTo({ top: max * latestProgress })
    else window.scrollTo({ top: 0 })
    window.setTimeout(() => { scrollArmed = true }, 80)
  }))
}

function onScroll() {
  if (!scrollArmed || !detail.value) return
  const max = document.documentElement.scrollHeight - window.innerHeight
  latestProgress = max <= 0 ? 0 : Math.min(1, window.scrollY / max)
  if (latestProgress >= 0.97) finishReading()
  window.clearTimeout(progressTimer)
  progressTimer = window.setTimeout(() => detail.value && library.setProgress(detail.value.item.id, latestProgress), 240)
}

function onMouseUp() {
  const root = prose.value
  const chosen = window.getSelection()
  if (!root || !chosen || chosen.isCollapsed || !chosen.rangeCount) { selection.value = null; return }
  const range = chosen.getRangeAt(0)
  if (!root.contains(range.commonAncestorContainer)) { selection.value = null; return }
  const anchor = anchorFromRoot(root, range)
  if (!anchor) return
  const rect = range.getBoundingClientRect()
  selection.value = { ...anchor, top: Math.max(8, rect.top), left: Math.min(window.innerWidth - 80, Math.max(80, rect.left + rect.width / 2)) }
}

function createHighlight(color: HighlightColor, withNote: boolean) {
  if (!selection.value || !detail.value) return
  const saved = library.addHighlight({ itemId: detail.value.item.id, quote: selection.value.quote, prefix: selection.value.prefix, suffix: selection.value.suffix, note: '', color })
  const location = selection.value
  selection.value = null
  window.getSelection()?.removeAllRanges()
  if (withNote) openEditor(saved.id, location.top + 28, location.left - 130)
}

function openEditor(noteId: string, top: number, left: number) {
  selection.value = null
  window.getSelection()?.removeAllRanges()
  editor.value = { id: noteId, top: Math.min(window.innerHeight - 260, Math.max(8, top)), left: Math.min(window.innerWidth - 300, Math.max(8, left)) }
  nextTick(() => noteInput.value?.focus())
}

function noteFor(target: Element) {
  const noteId = (target.closest<HTMLElement>('[data-hid]'))?.dataset.hid
  return noteId ? prose.value?.querySelector<HTMLElement>(`.margin-note[data-hid="${CSS.escape(noteId)}"]`) ?? null : null
}

function toggleInlineNote(target: HTMLElement) {
  const note = noteFor(target)
  if (!note) return false
  const expanded = note.classList.toggle('expanded')
  const mark = prose.value?.querySelector<HTMLElement>(`mark[data-hid="${CSS.escape(note.dataset.hid ?? '')}"]`)
  mark?.setAttribute('aria-expanded', String(expanded))
  return true
}

function focusFirstNote(event: MouseEvent) {
  const firstHighlight = highlights.value.find((entry) => entry.note.trim())
  if (!firstHighlight) return
  const first = prose.value?.querySelector<HTMLElement>('mark[data-has-note="true"]')
  if (first) {
    first.scrollIntoView({ block: 'center', behavior: 'smooth' })
    if (window.matchMedia('(max-width: 979px)').matches) {
      toggleInlineNote(first)
      return
    }
    const note = noteFor(first)
    const rect = (note ?? first).getBoundingClientRect()
    openEditor(firstHighlight.id, rect.bottom + 10, rect.left)
    return
  }
  const rect = (event.currentTarget as HTMLElement).getBoundingClientRect()
  openEditor(firstHighlight.id, rect.bottom + 10, rect.left - 130)
}

function onProseClick(event: MouseEvent) {
  const target = event.target
  if (!(target instanceof HTMLElement)) return
  const annotation = target.closest<HTMLElement>('mark.quote-mark, .margin-note')
  if (!annotation || !annotation.dataset.hid || !window.getSelection()?.isCollapsed) return
  const mobile = window.matchMedia('(max-width: 979px)').matches
  if (mobile && target.closest('.margin-note-edit')) {
    const rect = annotation.getBoundingClientRect()
    openEditor(annotation.dataset.hid, rect.bottom + 10, rect.left)
    return
  }
  if (mobile) {
    toggleInlineNote(annotation)
    return
  }
  const rect = annotation.getBoundingClientRect()
  openEditor(annotation.dataset.hid, rect.bottom + 10, rect.left)
}

function onProseKey(event: KeyboardEvent) {
  const target = event.target
  if (!(target instanceof HTMLElement) || !target.matches('mark[data-has-note]') || !['Enter', ' '].includes(event.key)) return
  event.preventDefault()
  if (window.matchMedia('(max-width: 979px)').matches) toggleInlineNote(target)
  else {
    const rect = target.getBoundingClientRect()
    openEditor(target.dataset.hid ?? '', rect.bottom + 10, rect.left)
  }
}

function removeCurrentHighlight() {
  if (!liveHighlight.value) return
  library.deleteHighlight(liveHighlight.value.id)
  editor.value = null
}

function toggleRead() {
  if (!detail.value || !state.value) return
  if (state.value.readAt) markUnread()
  else library.markRead(detail.value.item.id)
}
function toggleLater() {
  if (!detail.value || !state.value) return
  if (state.value.inLater) library.removeLater(detail.value.item.id)
  else library.saveLater(detail.value.item.id)
}
function goBack() {
  if (window.history.length > 1) router.back()
  else void router.push(`/${from.value}`)
}
function externalAttrs(url: string) {
  return isHttpUrl(url) ? { target: '_blank', rel: 'noopener noreferrer' } : {}
}

function onKey(event: KeyboardEvent) {
  if (event.key === 'Escape') {
    if (editor.value || selection.value) { editor.value = null; selection.value = null }
    else goBack()
    return
  }
  if (event.metaKey || event.ctrlKey || event.altKey || !detail.value || !state.value) return
  const target = event.target
  if (target instanceof HTMLElement && target.closest('input, textarea, button, a, [contenteditable="true"]')) return
  const index = navItems.value.findIndex((entry) => entry.id === detail.value?.item.id)
  const go = (delta: number) => {
    const next = navItems.value[index + delta]
    if (next) void router.push({ name: 'item', params: { id: next.id }, query: { from: from.value } })
  }
  if (event.key === 'j') { event.preventDefault(); go(1) }
  else if (event.key === 'k') { event.preventDefault(); go(-1) }
  else if (event.key === 's') { event.preventDefault(); toggleLater() }
  else if (event.key === 'r') { event.preventDefault(); toggleRead() }
  else if (event.key === 'f') { event.preventDefault(); library.toggleFavorite(detail.value.item.id) }
  else if (event.key === 'o') { event.preventDefault(); openAction(detail.value.item.actionUrl) }
}

watch(() => route.params.id, load, { immediate: true })
watch([() => detail.value?.item.id, articleContent, highlightKey], async ([articleId], [oldArticleId]) => {
  await nextTick()
  await renderArticle()
  if (articleId && articleId !== oldArticleId) restoreProgress()
}, { flush: 'post' })
watch(() => detail.value?.item.title, (title) => {
  if (title) document.title = `${title} | elephant`
})
watch(editor, (value) => { if (value) nextTick(() => noteInput.value?.focus()) })
onMounted(() => {
  window.addEventListener('scroll', onScroll, { passive: true })
  window.addEventListener('keydown', onKey)
})
onBeforeUnmount(() => {
  resizeObserver?.disconnect()
  window.clearTimeout(progressTimer)
  window.removeEventListener('scroll', onScroll)
  window.removeEventListener('keydown', onKey)
  if (scrollArmed && detail.value) library.setProgress(detail.value.item.id, latestProgress)
})
</script>
