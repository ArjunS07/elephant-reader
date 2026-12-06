// The iOS reader page. scripts/build-ios-reader.mjs bundles this file with the
// web app's own markdown, article, and highlight code into
// ios/Elephant/Resources/Reader/reader.js, so articles render the same way on
// both. The app calls window.elephant.render(...) once the page has loaded and
// listens for messages on window.webkit.messageHandlers.elephant.
import { applyHighlights, anchorFromRoot } from '../../src/lib/highlight.ts'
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
}

type Message =
  | { type: 'progress'; value: number }
  | { type: 'finished' }
  | { type: 'highlight'; quote: string; prefix: string; suffix: string }
  | { type: 'tapHighlight'; id: string }
  | { type: 'selection'; active: boolean }
  | { type: 'direction'; up: boolean; atTop: boolean }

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

function applyAppearance(input: Pick<RenderInput, 'theme' | 'font' | 'fontSize' | 'lineHeight'>) {
  const root = document.documentElement
  root.dataset.theme = input.theme
  root.dataset.font = input.font
  root.style.setProperty('--reading-size', `${input.fontSize}px`)
  root.style.setProperty('--reading-leading', String(input.lineHeight))
}

function render(input: RenderInput) {
  applyAppearance(input)
  const article = document.getElementById('article')!
  article.className = input.item.metadata.kind === 'paper' ? 'article paper' : 'article'
  article.innerHTML = [
    `<header class="article-header"><h1><span>${escapeHtml(input.item.title)}</span></h1></header>`,
    `<div class="article-prose">${articleHtml(input.item, input.source)}</div>`,
    commentaryHtml(input.item),
  ].join('')
  prose = article.querySelector<HTMLElement>('.article-prose')
  if (prose) applyHighlights(prose, input.highlights)
  finished = input.state.readAt != null
  armed = false
  requestAnimationFrame(() => {
    const max = document.documentElement.scrollHeight - window.innerHeight
    const progress = input.state.readProgress
    if (progress > 0.02 && progress < 0.98 && max > 0) window.scrollTo({ top: max * progress })
    setTimeout(() => {
      armed = true
      onScroll()
    }, 120)
  })
}

function setHighlights(highlights: Highlight[]) {
  if (!prose) return
  for (const note of prose.querySelectorAll('.margin-note')) note.remove()
  for (const mark of [...prose.querySelectorAll('mark.quote-mark')]) mark.replaceWith(...mark.childNodes)
  prose.normalize()
  applyHighlights(prose, highlights)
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
  const value = max <= 0 ? 1 : Math.min(1, Math.max(0, window.scrollY / max))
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
  }, 100)
}, { passive: true })

document.addEventListener('click', (event) => {
  const target = event.target as HTMLElement | null
  const edit = target?.closest<HTMLElement>('.margin-note-edit')
  const editId = edit?.closest<HTMLElement>('.margin-note')?.dataset.hid
  if (editId) {
    post({ type: 'tapHighlight', id: editId })
    return
  }
  const mark = (event.target as HTMLElement | null)?.closest<HTMLElement>('mark.quote-mark')
  if (!mark?.dataset.hid) return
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

const api = { render, setHighlights, applyAppearance, highlightSelection }
window.elephant = api
