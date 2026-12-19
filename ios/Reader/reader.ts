// The iOS reader page. scripts/build-ios-reader.mjs bundles this file with the
// web app's own markdown, article, and highlight code into
// ios/Elephant/Resources/Reader/reader.js, so articles render the same way on
// both. The app calls window.elephant.render(...) once the page has loaded and
// listens for messages on window.webkit.messageHandlers.elephant.
import { applyHighlights, anchorFromRoot, layoutNotes } from '../../src/lib/highlight.ts'
import { articleHtml } from '../../src/lib/article.ts'
import { escapeHtml } from '../../src/lib/markdown.ts'
import { quotesOf, tractionOf } from '../../src/lib/quotes.ts'
import type { Highlight, Item, Source, UserItemState } from '../../src/types.ts'

interface RenderInput {
  item: Item
  source: Source
  state: UserItemState
  highlights: Highlight[]
  theme: string
  font: string
  fontSize: number
  lineHeight: number
  letterSpacing: number
  // The next article in the list, for "Up next" at the end.
  next?: string | null
}

type Message =
  | { type: 'progress'; value: number }
  | { type: 'finished' }
  | { type: 'highlight'; quote: string; prefix: string; suffix: string }
  | { type: 'tapHighlight'; id: string }
  | { type: 'selection'; active: boolean }
  | { type: 'direction'; up: boolean; atTop: boolean }
  | { type: 'next' }

declare global {
  interface Window {
    webkit?: { messageHandlers?: { elephant?: { postMessage(message: Message): void } } }
    elephant: typeof api
  }
}

function post(message: Message) {
  window.webkit?.messageHandlers?.elephant?.postMessage(message)
}

let prose: HTMLElement | null = null
let armed = false
let finished = false

function commentaryHtml(item: Item): string {
  const parts: string[] = []
  const traction = tractionOf(item)
  if (traction) parts.push(`<p class="traction">${escapeHtml(traction)}</p>`)
  const quotes = quotesOf(item)
  if (quotes.length) {
    parts.push('<section class="commentary"><h2>Discussion</h2>')
    for (const quote of quotes) {
      const speaker = quote.url
        ? `<a href="${escapeHtml(quote.url)}">${escapeHtml(quote.speaker)}</a>`
        : `<span>${escapeHtml(quote.speaker)}</span>`
      const extra = [quote.affiliation, quote.traction].filter(Boolean).map((value) => `<span>${escapeHtml(value!)}</span>`).join('')
      parts.push(`<figure><blockquote>${escapeHtml(quote.text)}</blockquote><figcaption>${speaker}${extra}</figcaption></figure>`)
    }
    parts.push('</section>')
  }
  return parts.join('')
}

function applyAppearance(input: Pick<RenderInput, 'theme' | 'font' | 'fontSize' | 'lineHeight' | 'letterSpacing'>) {
  const root = document.documentElement
  root.dataset.theme = input.theme
  root.dataset.font = input.font
  root.style.setProperty('--reading-size', `${input.fontSize}px`)
  root.style.setProperty('--reading-leading', String(input.lineHeight))
  root.style.setProperty('--reading-tracking', `${input.letterSpacing ?? 0}em`)
}

function render(input: RenderInput) {
  applyAppearance(input)
  const article = document.getElementById('article')!
  article.className = input.item.metadata.kind === 'paper' ? 'article paper' : 'article'
  article.innerHTML = [
    `<header class="article-header"><h1><span>${escapeHtml(input.item.title)}</span></h1></header>`,
    `<div class="article-prose">${articleHtml(input.item, input.source)}</div>`,
    commentaryHtml(input.item),
    '<nav class="up-next" aria-label="Next article" hidden><span>Up next</span><a href="#" id="up-next"></a></nav>',
  ].join('')
  setNext({ title: input.next ?? null })
  prose = article.querySelector<HTMLElement>('.article-prose')
  if (prose) applyHighlights(prose, input.highlights)
  markNotes()
  finished = input.state.readAt != null
  armed = false
  place = null
  requestAnimationFrame(() => {
    const max = document.documentElement.scrollHeight - window.innerHeight
    const progress = input.state.readProgress
    if (progress > 0.02 && progress < 0.98 && max > 0) window.scrollTo({ top: max * progress })
    setTimeout(() => {
      armed = true
      remember()
      onScroll()
    }, 120)
  })
}

function setNext(next: { title: string | null }) {
  const nav = document.querySelector<HTMLElement>('.up-next')
  const link = document.getElementById('up-next')
  if (!nav || !link) return
  nav.hidden = !next.title
  link.textContent = next.title ?? ''
}

// On a wide iPad reader the margin notes sit in the right-hand gutter, like
// the web app's; the column only makes room for them when there are some.
function markNotes() {
  document.documentElement.classList.toggle('has-notes', Boolean(prose?.querySelector('.margin-note')))
}

// Rotating an iPad, resizing the split view, changing the type size, or an
// image loading above you reflows the article. Keep the paragraph you were
// reading where it was, instead of the same pixel offset (which lands
// somewhere else entirely).
const PLACE_Y = 120
const blocks = 'p, li, blockquote, h1, h2, h3, h4, h5, h6, pre, figure, img, table, hr'
let place: { block: Element; within: number } | null = null

function remember() {
  if (!prose) return
  if (window.scrollY < 40) {
    place = null
    return
  }
  const box = prose.getBoundingClientRect()
  const hit = document.elementFromPoint(box.left + Math.min(24, box.width / 2), PLACE_Y)
  const block = hit?.closest(blocks)
  if (!block || !prose.contains(block)) return
  const rect = block.getBoundingClientRect()
  place = { block, within: rect.height > 0 ? (PLACE_Y - rect.top) / rect.height : 0 }
}

function restore() {
  if (!place || !place.block.isConnected) return
  const rect = place.block.getBoundingClientRect()
  const drift = rect.top + place.within * rect.height - PLACE_Y
  if (Math.abs(drift) < 1) return
  window.scrollBy(0, drift)
  // Not a scroll by the reader: don't show or hide the bars for it.
  lastY = window.scrollY
}

let lastWidth = window.innerWidth
new ResizeObserver(() => {
  if (prose) layoutNotes(prose)
  if (armed) restore()
  if (window.innerWidth !== lastWidth) {
    lastWidth = window.innerWidth
    // Progress is a share of the page height, which reflowing changed.
    onScroll()
  }
}).observe(document.getElementById('article')!)

function setHighlights(highlights: Highlight[]) {
  if (!prose) return
  for (const note of prose.querySelectorAll('.margin-note')) note.remove()
  for (const mark of [...prose.querySelectorAll('mark.quote-mark')]) mark.replaceWith(...mark.childNodes)
  prose.normalize()
  applyHighlights(prose, highlights)
  markNotes()
}

// Called from the native edit menu's Highlight command.
function highlightSelection(): boolean {
  const selection = window.getSelection()
  if (!prose || !selection || selection.rangeCount === 0 || selection.isCollapsed) return false
  const range = selection.getRangeAt(0)
  if (!prose.contains(range.commonAncestorContainer)) return false
  const anchor = anchorFromRoot(prose, range)
  if (!anchor) return false
  selection.removeAllRanges()
  post({ type: 'highlight', ...anchor })
  return true
}

function onScroll() {
  if (!armed) return
  const max = document.documentElement.scrollHeight - window.innerHeight
  // A page within a finger's width of fitting counts as fitting: the
  // padding alone can leave a few pixels to scroll.
  const value = max <= 48 ? 1 : Math.min(1, Math.max(0, window.scrollY / max))
  post({ type: 'progress', value })
  // Reaching the end of an article, or opening one too short to scroll, reads it.
  if (!finished && value >= 0.98) {
    finished = true
    post({ type: 'finished' })
  }
}

// The app hides its bar while you read down and shows it on any scroll up,
// like Safari, so it hears about direction on every scroll event (only when
// it changes), in pixels rather than as a share of the page.
let lastY = window.scrollY
let lastUp: boolean | null = null
window.addEventListener('scroll', () => {
  const y = window.scrollY
  const delta = y - lastY
  if (Math.abs(delta) < 4) return
  lastY = y
  const up = delta < 0 || y < 40
  if (up !== lastUp) {
    lastUp = up
    post({ type: 'direction', up, atTop: y < 40 })
  }
}, { passive: true })

// Progress is throttled; it only feeds reading position and "finished".
let scrollTimer = 0
window.addEventListener('scroll', () => {
  if (scrollTimer) return
  scrollTimer = window.setTimeout(() => {
    scrollTimer = 0
    onScroll()
    if (armed) remember()
  }, 100)
}, { passive: true })

const SUPERSCRIPT_DIGITS: Record<string, string> = { '⁰': '0', '¹': '1', '²': '2', '³': '3', '⁴': '4', '⁵': '5', '⁶': '6', '⁷': '7', '⁸': '8', '⁹': '9' }

// Footnote links jump within the article (see src/views/ItemView.vue for
// the web reader's version): to the element marked with data-anchor, or,
// for articles converted before anchors, to that item of the last
// numbered list.
function followFragment(link: HTMLElement) {
  if (!prose) return
  const fragment = link.dataset.fragment ?? ''
  let found = prose.querySelector<HTMLElement>(`[data-anchor="${CSS.escape(fragment)}"]`)
  if (!found) {
    const number = Number([...(link.textContent ?? '').trim()].map((c) => SUPERSCRIPT_DIGITS[c] ?? c).join('').replace(/[[\]]/g, ''))
    const lists = prose.querySelectorAll('ol')
    if (Number.isInteger(number) && number > 0) found = lists[lists.length - 1]?.querySelectorAll<HTMLElement>(':scope > li')[number - 1] ?? null
  }
  const block = found?.closest<HTMLElement>('li, p, h2, h3, h4, h5, h6, blockquote, td') ?? found
  if (!block) return
  const reduce = matchMedia('(prefers-reduced-motion: reduce)').matches
  block.scrollIntoView({ block: 'center', behavior: reduce ? 'auto' : 'smooth' })
  block.classList.remove('jumped-to')
  void block.offsetWidth
  block.classList.add('jumped-to')
}

document.addEventListener('click', (event) => {
  const target = event.target as HTMLElement | null
  if (target?.closest('#up-next')) {
    event.preventDefault()
    post({ type: 'next' })
    return
  }
  const fragment = target?.closest<HTMLElement>('a.fragment-link')
  if (fragment) {
    event.preventDefault()
    followFragment(fragment)
    return
  }
  const edit = target?.closest<HTMLElement>('.margin-note-edit')
  const editId = edit?.closest<HTMLElement>('.margin-note')?.dataset.hid
  if (editId) {
    post({ type: 'tapHighlight', id: editId })
    return
  }
  const mark = (event.target as HTMLElement | null)?.closest<HTMLElement>('mark.quote-mark')
  if (!mark?.dataset.hid) {
    // A tap on the page itself, not a link or a control, shows or hides the
    // app's bars, like Instapaper and Books.
    const selection = window.getSelection()
    if (!target?.closest('a, button, input, textarea, summary, .margin-note') && (!selection || selection.isCollapsed)) post({ type: 'tap' })
    return
  }
  const note = prose?.querySelector<HTMLElement>(`.margin-note[data-hid="${CSS.escape(mark.dataset.hid)}"]`)
  if (note) {
    note.classList.toggle('expanded')
    mark.setAttribute('aria-expanded', String(note.classList.contains('expanded')))
  } else {
    post({ type: 'tapHighlight', id: mark.dataset.hid })
  }
})

document.addEventListener('selectionchange', () => {
  const selection = window.getSelection()
  post({ type: 'selection', active: Boolean(selection && !selection.isCollapsed) })
})

const api = { render, setHighlights, applyAppearance, highlightSelection, setNext }
window.elephant = api
