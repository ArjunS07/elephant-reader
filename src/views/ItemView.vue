<template>
  <main class="reader-page">
    <div v-if="loading" class="reader-skeleton reader-status" role="status" aria-label="Loading article">
      <span class="skeleton-line short" />
      <span class="skeleton-line title" />
      <span class="skeleton-line title shorter" />
      <span class="skeleton-line meta" />
      <span v-for="n in 6" :key="n" class="skeleton-line" />
    </div>
    <div v-else-if="error" class="error-state reader-status">
      <p>{{ error }}</p>
      <button type="button" class="button secondary" @click="load">Try again</button>
    </div>
    <article v-else-if="detail && state" class="article" :class="{ paper: detail.item.metadata.kind === 'paper' }">
      <header class="article-header">
        <div class="reader-kicker">
          <button type="button" class="back-link" @click="goBack">← Back to {{ from }}</button>
          <div class="kicker-tools">
            <button v-if="noteCount" type="button" class="notes-link" :aria-label="`Show notes (${noteCount})`" @click="focusFirstNote">
              <svg viewBox="0 0 16 16" aria-hidden="true"><path d="M3.25 3.75h9.5v6.25H6.4L3.25 12.4V3.75z" /></svg>
              <span>{{ noteCount }}</span>
            </button>
            <a v-if="original" :href="original" class="original-link" title="Open original" aria-label="Open original" v-bind="externalAttrs(original)">
              <svg viewBox="0 0 20 20" aria-hidden="true"><path d="M7 5H4.5v10.5H15V13M10 4.5h5.5V10M15.5 4.5 8.5 11.5" /></svg>
            </a>
          </div>
        </div>
        <h1 ref="heading" tabindex="-1">{{ detail.item.title }}</h1>
      </header>
      <div ref="prose" class="article-prose" @mouseup="onMouseUp" @click="onProseClick" @keydown="onProseKey" />

      <a v-if="thin && original" :href="original" class="continue-link" v-bind="externalAttrs(original)">
        Continue reading on {{ hostname(original) }} →
      </a>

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

      <nav v-if="neighbors.next" class="up-next" aria-label="Next article">
        <span>Up next in {{ from }}</span>
        <RouterLink :to="itemRoute(neighbors.next.id)" replace>{{ neighbors.next.title }}</RouterLink>
      </nav>
    </article>

    <div
      v-if="selection"
      class="selection-menu"
      :class="{ below: selection.below }"
      :style="{ top: `${selection.top}px`, left: `${selection.left}px` }"
      @mousedown.prevent
      @pointerdown="menuPressed = true"
    >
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

    <div v-if="zoomed" class="image-zoom" role="dialog" aria-label="Image" @click="zoomed = null">
      <img :src="zoomed.src" :alt="zoomed.alt" referrerpolicy="no-referrer" />
    </div>

    <div v-if="detail && state" class="reader-actions">
      <button type="button" class="step-button" :disabled="!neighbors.previous" aria-label="Previous article" title="Previous (k)" @click="go(-1)">
        <svg viewBox="0 0 16 16" aria-hidden="true"><path d="M10 3.5 5.5 8l4.5 4.5" /></svg>
      </button>
      <div class="reader-actions-main">
        <button type="button" class="favorite-action" :aria-pressed="state.favoritedAt != null" :aria-label="state.favoritedAt ? 'Favorited' : 'Favorite'" @click="library.toggleFavorite(detail.item.id)">
          <span aria-hidden="true">{{ state.favoritedAt ? '★' : '☆' }}</span><span class="action-label" aria-hidden="true">{{ state.favoritedAt ? ' Favorited' : ' Favorite' }}</span>
        </button>
        <template v-if="state.readAt">
          <button type="button" class="primary-action" @click="library.saveLater(detail.item.id)">Move to Later</button>
          <button type="button" @click="markUnread">Mark unread</button>
        </template>
        <template v-else>
          <button type="button" @click="toggleLater">{{ state.inLater ? 'Remove from Later' : 'Read later' }}</button>
          <button type="button" class="primary-action" @click="library.markRead(detail.item.id)">Mark read</button>
        </template>
      </div>
      <button type="button" class="step-button" :disabled="!neighbors.next" aria-label="Next article" title="Next (j)" @click="go(1)">
        <svg viewBox="0 0 16 16" aria-hidden="true"><path d="M6 3.5 10.5 8 6 12.5" /></svg>
      </button>
    </div>
  </main>
</template>

<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { RouterLink, useRoute, useRouter } from 'vue-router'
import { ApiError, feed, item as getItem, later, read, type ItemDetail } from '../api.ts'
import { articleHtml } from '../lib/article.ts'
import { hostname, isHttpUrl, openAction, originalUrl } from '../lib/format.ts'
import { anchorFromRoot, applyHighlights, layoutNotes } from '../lib/highlight.ts'
import { quotesOf, tractionOf } from '../lib/quotes.ts'
import { useLibrary, type NavEntry, type NavList } from '../lib/store.ts'
import type { HighlightColor } from '../types.ts'

interface SelectionMenu { quote: string; prefix: string; suffix: string; top: number; left: number; below: boolean }
interface Editor { id: string; top: number; left: number }

const route = useRoute()
const router = useRouter()
const library = useLibrary()
const detail = ref<ItemDetail | null>(null)
const loading = ref(true)
const error = ref('')
const prose = ref<HTMLElement | null>(null)
const heading = ref<HTMLElement | null>(null)
const noteInput = ref<HTMLTextAreaElement | null>(null)
const selection = ref<SelectionMenu | null>(null)
const editor = ref<Editor | null>(null)
const zoomed = ref<{ src: string; alt: string } | null>(null)
let resizeObserver: ResizeObserver | null = null
let progressTimer = 0
let selectionTimer = 0
let hideSelectionTimer = 0
let armed = false
let latestProgress = 0
// The menu was pressed: the tap that follows may clear the text selection
// (touch screens do), but the highlight still applies to what was selected.
let menuPressed = false
let liveRange: Range | null = null
// Whether this visit may still mark the article read on its own. Marking it
// unread by hand turns that off until you open it again.
let autoRead = false
let loadId = 0
let renderedId = ''
const highlightColors: HighlightColor[] = ['amber', 'coral', 'sage', 'lavender', 'plum']
const coarse = window.matchMedia('(pointer: coarse)')
const reducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)')

const id = computed(() => String(route.params.id ?? ''))
const state = computed(() => detail.value ? library.stateFor(detail.value.item.id, detail.value.state) : null)
const highlights = computed(() => detail.value ? (library.highlights[detail.value.item.id] ?? detail.value.highlights) : [])
const highlightKey = computed(() => highlights.value.map((entry) => `${entry.id}:${entry.quote}:${entry.note}:${entry.color}`).join('|'))
const liveHighlight = computed(() => highlights.value.find((entry) => entry.id === editor.value?.id) ?? null)
const noteCount = computed(() => highlights.value.filter((entry) => entry.note.trim()).length)
const articleContent = computed(() => detail.value ? articleHtml(detail.value.item, detail.value.source) : '')
const original = computed(() => detail.value ? originalUrl(detail.value.item.actionUrl) : null)
// A feed that sends only a summary leaves the reader with a line or two:
// point at the full article instead of looking broken.
const thin = computed(() => {
  const item = detail.value?.item
  if (!item || item.metadata.kind === 'paper') return false
  const words = (item.plainText || '').split(/\s+/).filter(Boolean).length
  return words < 120
})
const from = computed<NavList>(() => {
  const value = route.query.from
  if (value === 'later' || value === 'read' || value === 'feed') return value
  if (state.value?.readAt) return 'read'
  if (state.value?.inLater) return 'later'
  return 'feed'
})
// Only articles that open here; links that open elsewhere are skipped.
const navItems = computed<NavEntry[]>(() => library.navLists[from.value].filter((entry) => entry.openMode === 'reader' || entry.id === id.value))
const neighbors = computed(() => {
  const index = navItems.value.findIndex((entry) => entry.id === id.value)
  if (index < 0) return { previous: null, next: null }
  return { previous: navItems.value[index - 1] ?? null, next: navItems.value[index + 1] ?? null }
})
const editorStyle = computed(() => editor.value ? { top: `${editor.value.top}px`, left: `${editor.value.left}px` } : {})

function itemRoute(itemId: string) {
  return { name: 'item', params: { id: itemId }, query: { from: from.value } }
}

async function load() {
  const current = ++loadId
  saveProgressNow()
  loading.value = true
  error.value = ''
  detail.value = null
  place = null
  renderedId = ''
  selection.value = null
  editor.value = null
  try {
    const next = await getItem(id.value)
    if (current !== loadId) return
    library.rememberStates([[next.item.id, next.state]])
    library.hydrateHighlights(next.item.id, next.highlights)
    detail.value = next
    // Show the article now. The list for next and previous loads behind it.
    loading.value = false
    void loadNav(next, current)
  } catch (reason) {
    if (current !== loadId) return
    error.value = reason instanceof ApiError && reason.status === 404
      ? 'Article not found.'
      : !navigator.onLine
        ? 'You’re offline, and this article isn’t saved on this device yet.'
        : reason instanceof Error ? reason.message : 'Could not load article'
    loading.value = false
  }
}

// Opening an article from a list already knows the list. A link or a reload
// doesn't, so fetch it, without holding up the article.
async function loadNav(next: ItemDetail, current: number) {
  const list = from.value
  if (library.navLists[list].some((entry) => entry.id === next.item.id)) return
  try {
    const rows = list === 'later'
      ? (library.listCache.get('later') ?? await later())
      : list === 'read'
        ? (library.listCache.get('read:read:') ?? await read())
        : (await feed({ day: next.item.publishedDay })).items
    if (current === loadId) library.setNav(list, rows)
  } catch {
    // Next and previous stay off; the article is unaffected.
  }
}

function renderArticle() {
  const root = prose.value
  if (!detail.value || !root) return
  // Keep your place across a re-render (a new highlight, a note's edit),
  // which replaces every element: hold on to the paragraph by its position.
  const blocks = place ? [...root.querySelectorAll(BLOCKS)] : []
  const index = place ? blocks.indexOf(place.block) : -1
  const within = place?.within ?? 0
  root.innerHTML = articleContent.value
  if (index >= 0) {
    const block = root.querySelectorAll(BLOCKS)[index]
    place = block ? { block, within } : null
  }
  applyHighlights(root, highlights.value)
  layoutNotes(root)
  resizeObserver?.disconnect()
  resizeObserver = new ResizeObserver(() => {
    if (!prose.value) return
    layoutNotes(prose.value)
    keepPlace()
  })
  resizeObserver.observe(root)
  requestAnimationFrame(() => prose.value && layoutNotes(prose.value))
  keepPlace()
}

// ---- Reading position -----------------------------------------------------

// Fonts swapping in, images loading, the window resizing, rotating a phone,
// or changing the text size all reflow the article. Keep the paragraph you
// were reading where it was on screen, rather than the same pixel offset,
// which lands somewhere else entirely. Same as the iOS reader.
const PLACE_Y = 120
const BLOCKS = 'p, li, blockquote, h2, h3, h4, h5, h6, pre, figure, img, table, hr, .table-scroll'
let place: { block: Element; within: number } | null = null
let adjusting = false

function remember() {
  const root = prose.value
  if (!root) return
  if (window.scrollY < 40) {
    place = null
    return
  }
  const box = root.getBoundingClientRect()
  const hit = document.elementFromPoint(box.left + Math.min(24, box.width / 2), PLACE_Y)
  const block = hit?.closest(BLOCKS)
  if (!block || !root.contains(block)) return
  const rect = block.getBoundingClientRect()
  place = { block, within: rect.height > 0 ? (PLACE_Y - rect.top) / rect.height : 0 }
}

function keepPlace() {
  if (!place || !place.block.isConnected) return
  const rect = place.block.getBoundingClientRect()
  const drift = rect.top + place.within * rect.height - PLACE_Y
  if (Math.abs(drift) < 1) return
  adjusting = true
  window.scrollBy(0, drift)
  requestAnimationFrame(() => { adjusting = false })
}

function wait(ms: number) {
  return new Promise<void>((resolve) => window.setTimeout(resolve, ms))
}

async function restoreProgress() {
  if (!detail.value) return
  const itemId = detail.value.item.id
  const target = detail.value.state.readProgress
  latestProgress = target
  armed = false
  place = null
  autoRead = !detail.value.state.readAt
  // Web fonts change line breaks, so measure after them (but not for long).
  await Promise.race([document.fonts?.ready, wait(700)])
  await new Promise(requestAnimationFrame)
  if (detail.value?.item.id !== itemId) return
  const max = document.documentElement.scrollHeight - window.innerHeight
  if (target > 0.02 && target < 0.98 && max > 0) window.scrollTo({ top: max * target })
  else window.scrollTo({ top: 0 })
  remember()
  window.setTimeout(() => {
    if (detail.value?.item.id !== itemId) return
    armed = true
    checkFinished()
  }, 80)
}

// The end of the article is on screen: either you scrolled there, or it's
// short enough to read without scrolling. Waits for images that haven't
// loaded, which would otherwise make every article look short at first.
function checkFinished() {
  const root = prose.value
  if (!armed || !root || !autoRead) return
  const pending = [...root.querySelectorAll('img')].some((img) => !img.complete && !img.getAttribute('height'))
  if (pending) return
  const max = document.documentElement.scrollHeight - window.innerHeight
  const bar = document.querySelector('.reader-actions')?.getBoundingClientRect().height ?? 0
  const end = root.getBoundingClientRect().bottom
  if (max <= 48 || latestProgress >= 0.97 || end <= window.innerHeight - bar) finishReading()
}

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

function saveProgressNow() {
  window.clearTimeout(progressTimer)
  if (armed && detail.value) library.setProgress(detail.value.item.id, latestProgress)
  armed = false
}

// ---- Scrolling ------------------------------------------------------------

// Reading down hides the top bar and the action bar, like Safari and the iOS
// app; any scroll up, or reaching the end, brings them back.
let lastY = window.scrollY
function setBarsHidden(hidden: boolean) {
  document.documentElement.classList.toggle('reading-bars-hidden', hidden)
}

function onScroll() {
  const y = window.scrollY
  const max = document.documentElement.scrollHeight - window.innerHeight
  if (!adjusting) {
    const delta = y - lastY
    if (Math.abs(delta) >= 6) {
      const nearEnd = max - y < 80
      setBarsHidden(delta > 0 && y > 120 && !nearEnd && !selection.value && !editor.value)
      lastY = y
    }
  } else {
    lastY = y
  }
  if (selection.value) positionSelection()
  if (editor.value) positionEditor()
  if (!armed || !detail.value) return
  latestProgress = max <= 0 ? 0 : Math.min(1, y / max)
  if (!adjusting) remember()
  checkFinished()
  window.clearTimeout(progressTimer)
  const itemId = detail.value.item.id
  const value = latestProgress
  progressTimer = window.setTimeout(() => library.setProgress(itemId, value), 240)
}

// ---- Highlighting ---------------------------------------------------------

function readSelection(): boolean {
  const root = prose.value
  const chosen = window.getSelection()
  if (!root || !chosen || chosen.isCollapsed || !chosen.rangeCount) return false
  const range = chosen.getRangeAt(0)
  if (!root.contains(range.commonAncestorContainer)) return false
  const anchor = anchorFromRoot(root, range)
  if (!anchor) return false
  liveRange = range.cloneRange()
  selection.value = { ...anchor, top: 0, left: 0, below: coarse.matches }
  positionSelection()
  setBarsHidden(false)
  return true
}

// On a touch screen the system's copy menu sits above the selection, so the
// highlight menu goes below it. It follows the text as the page scrolls.
function positionSelection() {
  if (!selection.value || !liveRange) return
  const rect = liveRange.getBoundingClientRect()
  const left = Math.min(window.innerWidth - 120, Math.max(120, rect.left + rect.width / 2))
  const top = selection.value.below ? Math.min(window.innerHeight - 60, rect.bottom) : Math.max(8, rect.top)
  selection.value = { ...selection.value, top, left }
}

function onMouseUp() {
  if (coarse.matches) return
  if (!readSelection()) selection.value = null
}

// Touch screens select by long-press and drag handles, which send no mouseup.
function onSelectionChange() {
  window.clearTimeout(selectionTimer)
  selectionTimer = window.setTimeout(() => {
    const chosen = window.getSelection()
    if (chosen && !chosen.isCollapsed) {
      window.clearTimeout(hideSelectionTimer)
      if (coarse.matches) readSelection()
      return
    }
    if (!selection.value) return
    // A tap on the menu clears the selection before its click arrives.
    window.clearTimeout(hideSelectionTimer)
    hideSelectionTimer = window.setTimeout(() => {
      if (!menuPressed) selection.value = null
      menuPressed = false
    }, 350)
  }, coarse.matches ? 220 : 0)
}

function createHighlight(color: HighlightColor, withNote: boolean) {
  menuPressed = false
  if (!selection.value || !detail.value) return
  const saved = library.addHighlight({ itemId: detail.value.item.id, quote: selection.value.quote, prefix: selection.value.prefix, suffix: selection.value.suffix, note: '', color })
  const location = selection.value
  selection.value = null
  liveRange = null
  window.getSelection()?.removeAllRanges()
  if (withNote) openEditor(saved.id, location.top + 28, location.left - 130)
}

function openEditor(noteId: string, top: number, left: number) {
  selection.value = null
  window.getSelection()?.removeAllRanges()
  editor.value = { id: noteId, top: Math.min(window.innerHeight - 260, Math.max(8, top)), left: Math.min(window.innerWidth - 300, Math.max(8, left)) }
  setBarsHidden(false)
  nextTick(() => noteInput.value?.focus())
}

// The note editor stays beside its passage as you scroll.
function positionEditor() {
  if (!editor.value) return
  const mark = prose.value?.querySelector<HTMLElement>(`mark[data-hid="${CSS.escape(editor.value.id)}"]`)
  if (!mark) return
  const rect = mark.getBoundingClientRect()
  editor.value = { ...editor.value, top: Math.min(window.innerHeight - 260, Math.max(8, rect.bottom + 10)) }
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

function scrollBehavior(): ScrollBehavior {
  return reducedMotion.matches ? 'auto' : 'smooth'
}

function focusFirstNote(event: MouseEvent) {
  const firstHighlight = highlights.value.find((entry) => entry.note.trim())
  if (!firstHighlight) return
  const first = prose.value?.querySelector<HTMLElement>('mark[data-has-note="true"]')
  if (first) {
    first.scrollIntoView({ block: 'center', behavior: scrollBehavior() })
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

// ---- Footnotes and images -------------------------------------------------

const SUPERSCRIPT_DIGITS: Record<string, string> = { '⁰': '0', '¹': '1', '²': '2', '³': '3', '⁴': '4', '⁵': '5', '⁶': '6', '⁷': '7', '⁸': '8', '⁹': '9' }

// Where a footnote link goes. Converted articles mark the target with
// data-anchor. Older ones don't: a numbered link goes to that item of the
// last numbered list (where footnotes live), and a back link to the
// reference with the same number.
function fragmentTarget(link: HTMLElement): HTMLElement | null {
  const root = prose.value
  const fragment = link.dataset.fragment
  if (!root || !fragment) return null
  const marked = root.querySelector<HTMLElement>(`[data-anchor="${CSS.escape(fragment)}"]`)
  if (marked) return marked
  const text = [...(link.textContent ?? '').trim()].map((c) => SUPERSCRIPT_DIGITS[c] ?? c).join('').replace(/[[\]]/g, '')
  const number = Number(text)
  if (Number.isInteger(number) && number > 0) {
    const lists = root.querySelectorAll('ol')
    return lists[lists.length - 1]?.querySelectorAll<HTMLElement>(':scope > li')[number - 1] ?? null
  }
  const owner = link.closest('li')
  const lists = owner?.parentElement ? [...owner.parentElement.children] : []
  const index = owner ? lists.indexOf(owner) + 1 : 0
  if (index > 0) {
    return [...root.querySelectorAll<HTMLElement>('a.fragment-link')].find((candidate) => {
      const label = [...(candidate.textContent ?? '').trim()].map((c) => SUPERSCRIPT_DIGITS[c] ?? c).join('').replace(/[[\]]/g, '')
      return label === String(index) && !candidate.closest('li')?.isSameNode(owner)
    }) ?? null
  }
  return null
}

function followFragment(link: HTMLElement) {
  const found = fragmentTarget(link)
  if (!found) return
  const block = found.closest<HTMLElement>('li, p, h2, h3, h4, h5, h6, blockquote, td') ?? found
  block.scrollIntoView({ block: 'center', behavior: scrollBehavior() })
  block.classList.remove('jumped-to')
  void block.offsetWidth
  block.classList.add('jumped-to')
  // Keyboard and screen reader users land there too.
  const focusable = block.matches('a') ? block : block.querySelector<HTMLElement>('a.fragment-link') ?? null
  focusable?.focus({ preventScroll: true })
}

function onProseClick(event: MouseEvent) {
  const target = event.target
  if (!(target instanceof HTMLElement)) return
  const fragment = target.closest<HTMLElement>('a.fragment-link')
  if (fragment) {
    event.preventDefault()
    followFragment(fragment)
    return
  }
  if (target instanceof HTMLImageElement && !target.closest('a') && window.getSelection()?.isCollapsed) {
    zoomed.value = { src: target.currentSrc || target.src, alt: target.alt }
    return
  }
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

// Images that finish loading may make the article long enough to scroll.
function onProseLoad(event: Event) {
  if (event.target instanceof HTMLImageElement) checkFinished()
}

function removeCurrentHighlight() {
  if (!liveHighlight.value) return
  library.deleteHighlight(liveHighlight.value.id)
  editor.value = null
}

// ---- Actions and navigation -----------------------------------------------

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

// Next and previous replace this page in history, so Back always returns to
// the list, however many articles you stepped through.
function go(delta: number) {
  const next = delta > 0 ? neighbors.value.next : neighbors.value.previous
  if (!next) return
  void router.replace(itemRoute(next.id))
}

function listRoute() {
  if (from.value !== 'feed') return { name: from.value }
  const day = detail.value?.item.publishedDay
  const folder = library.lastFolder.value
  return { name: 'feed', params: { day: day || undefined }, query: folder && folder !== 'fld_inbox' ? { folder } : {} }
}

// Back returns to the list you came from, at the place you left it (the
// router restores it). Opened directly, it goes to that list.
function goBack() {
  const back = router.options.history.state.back
  if (typeof back === 'string' && !back.startsWith('/item/')) router.back()
  else void router.push(listRoute())
}
function externalAttrs(url: string) {
  return isHttpUrl(url) ? { target: '_blank', rel: 'noopener noreferrer' } : {}
}

function onKey(event: KeyboardEvent) {
  if (event.key === 'Escape') {
    if (zoomed.value) zoomed.value = null
    else if (editor.value || selection.value) { editor.value = null; selection.value = null }
    else goBack()
    return
  }
  if (event.metaKey || event.ctrlKey || event.altKey || !detail.value || !state.value) return
  const target = event.target
  if (target instanceof HTMLElement && target.closest('input, textarea, button, a, [contenteditable="true"]')) return
  if (event.key === 'j') { event.preventDefault(); go(1) }
  else if (event.key === 'k') { event.preventDefault(); go(-1) }
  else if (event.key === 's') { event.preventDefault(); toggleLater() }
  else if (event.key === 'r') { event.preventDefault(); toggleRead() }
  else if (event.key === 'f') { event.preventDefault(); library.toggleFavorite(detail.value.item.id) }
  else if (event.key === 'o') { event.preventDefault(); openAction(detail.value.item.actionUrl) }
}

watch(() => route.params.id, (next) => { if (next) void load() }, { immediate: true })
// Render whenever the article, its highlights, or the element itself change.
// The element appears only after loading ends, which is why it's watched too.
watch([prose, articleContent, highlightKey], async () => {
  await nextTick()
  renderArticle()
  const itemId = detail.value?.item.id
  if (itemId && prose.value && itemId !== renderedId) {
    renderedId = itemId
    // Screen readers and keyboards start at the new article's title.
    heading.value?.focus({ preventScroll: true })
    await restoreProgress()
  }
}, { flush: 'post' })
watch(() => detail.value?.item.title, (title) => {
  if (title) document.title = `${title} | elephant`
})
watch(editor, (value) => { if (value) nextTick(() => noteInput.value?.focus()) })
watch(prose, (element, old) => {
  old?.removeEventListener('load', onProseLoad, true)
  element?.addEventListener('load', onProseLoad, true)
})

// Rotating a phone or resizing the window: the ResizeObserver keeps your
// paragraph in place; the selection menu and note editor follow their text.
function onResize() {
  if (selection.value) positionSelection()
  if (editor.value) positionEditor()
}

onMounted(() => {
  window.addEventListener('scroll', onScroll, { passive: true })
  window.addEventListener('resize', onResize, { passive: true })
  window.addEventListener('keydown', onKey)
  document.addEventListener('selectionchange', onSelectionChange)
})
onBeforeUnmount(() => {
  resizeObserver?.disconnect()
  window.clearTimeout(selectionTimer)
  window.clearTimeout(hideSelectionTimer)
  saveProgressNow()
  setBarsHidden(false)
  window.removeEventListener('scroll', onScroll)
  window.removeEventListener('resize', onResize)
  window.removeEventListener('keydown', onKey)
  document.removeEventListener('selectionchange', onSelectionChange)
})
</script>
