// The iOS reader page. apple/scripts/build-reader.mjs bundles this file with the
// web app's own markdown, article, and highlight code into
// apple/iOS/Elephant/Resources/Reader/reader.js, so articles render the same way on
// both. The app calls window.elephant.render(...) once the page has loaded and
// listens for messages on window.webkit.messageHandlers.elephant.
import { applyHighlights, anchorFromRoot, layoutNotes, revealHighlight } from '../../../src/lib/highlight.ts'
import { articleHtml } from '../../../src/lib/article.ts'
import { safeUrl } from '../../../src/lib/format.ts'
import { escapeHtml } from '../../../src/lib/markdown.ts'
import { quotesOf, tractionOf } from '../../../src/lib/quotes.ts'
import { followFootnote, placeAt, placeDrift, type Place } from '../../../src/lib/reader-dom.ts'
import type { Highlight, Item, Source, UserItemState } from '../../../src/types.ts'

interface RenderInput {
  item: Item
  source: Source
  state: UserItemState
  highlights: Highlight[]
  /** Addresses of the images the app has downloaded, as in the Markdown. */
  images: string[]
  theme: string
  font: string
  fontSize: number
  lineHeight: number
  letterSpacing: number
  /** A highlight to scroll to and pulse, instead of the saved position. */
  reveal?: string
}

type Message =
  | { type: 'progress'; value: number }
  | { type: 'finished' }
  | { type: 'highlight'; quote: string; prefix: string; suffix: string }
  | { type: 'tapHighlight'; id: string }
  | { type: 'direction'; up: boolean; atTop: boolean }
  | { type: 'tap' }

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
      const url = safeUrl(quote.url)
      const speaker = url
        ? `<a href="${escapeHtml(url)}">${escapeHtml(quote.speaker)}</a>`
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

// Points downloaded images at the app's copies, so they show offline. The
// app serves them (DownloadedImages in ReaderWebView.swift); one it can't,
// because the download was just removed, loads from its address after all.
function useDownloads(content: DocumentFragment, id: string, images: string[]) {
  if (!images.length) return
  const stored = new Map<string, string>()
  for (const address of images) {
    const url = address.replace(/^http:\/\//, 'https://')
    if (URL.canParse(url)) stored.set(new URL(url).href, address)
  }
  for (const image of content.querySelectorAll('img')) {
    const remote = image.src
    const address = stored.get(remote)
    if (address == null) continue
    image.addEventListener('error', () => { image.src = remote }, { once: true })
    image.src = `elephant-download://image?${new URLSearchParams({ id, url: address }).toString().replaceAll('+', '%20')}`
  }
}

function render(input: RenderInput) {
  applyAppearance(input)
  const article = document.getElementById('article')!
  article.className = input.item.metadata.kind === 'paper' ? 'article paper' : 'article'
  const template = document.createElement('template')
  template.innerHTML = [
    `<header class="article-header"><h1><span>${escapeHtml(input.item.title)}</span></h1></header>`,
    `<div class="article-prose">${articleHtml(input.item, input.source)}</div>`,
    commentaryHtml(input.item),
  ].join('')
  useDownloads(template.content, input.item.id, input.images)
  article.replaceChildren(template.content)
  prose = article.querySelector<HTMLElement>('.article-prose')
  if (prose) applyHighlights(prose, input.highlights)
  markNotes()
  finished = input.state.readAt != null
  armed = false
  place = null
  requestAnimationFrame(() => {
    const max = document.documentElement.scrollHeight - window.innerHeight
    const progress = input.state.readProgress
    const revealed = input.reveal && prose ? revealHighlight(prose, input.reveal) : false
    if (!revealed && progress > 0.02 && progress < 0.98 && max > 0) window.scrollTo({ top: max * progress })
    setTimeout(() => {
      armed = true
      remember()
      onScroll()
    }, 120)
  })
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
const blocks = 'p, li, blockquote, h1, h2, h3, h4, h5, h6, pre, figure, img, table, hr'
let place: Place | null = null

// Turning the device, iOS moves the page on its own, before and after the
// article reflows, sometimes to the very end. Until that has settled a scroll
// isn't the reader's: it doesn't move their place or finish the article.
let lastWidth = window.innerWidth
let turning = 0

function resized(): boolean {
  if (window.innerWidth !== lastWidth) {
    lastWidth = window.innerWidth
    clearTimeout(turning)
    turning = window.setTimeout(settle, 600)
  }
  return turning !== 0
}

function settle() {
  clearTimeout(turning)
  turning = 0
  if (!armed) return
  restore()
  // Progress is a share of the page height, which reflowing changed.
  onScroll()
  remember()
}

// A finger on the page takes over.
document.addEventListener('touchstart', () => { if (turning) settle() }, { passive: true })

function remember() {
  if (prose) place = placeAt(prose, blocks, place)
}

function restore() {
  const drift = placeDrift(place)
  if (!drift) return
  window.scrollBy(0, drift)
  // Not a scroll by the reader: don't show or hide the bars for it.
  lastY = window.scrollY
}

new ResizeObserver(() => {
  resized()
  if (prose) layoutNotes(prose)
  if (armed) restore()
}).observe(document.getElementById('article')!)

function setHighlights(highlights: Highlight[]) {
  if (!prose) return
  for (const note of prose.querySelectorAll('.margin-note')) note.remove()
  for (const mark of [...prose.querySelectorAll('mark.quote-mark')]) mark.replaceWith(...mark.childNodes)
  prose.normalize()
  applyHighlights(prose, highlights)
  markNotes()
}

// The highlights list picked another passage of the open article (iPad,
// where the reader stays open beside the list).
function reveal(id: string) {
  if (prose) revealHighlight(prose, id)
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
  if (resized()) {
    lastY = y
    return
  }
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
    if (resized()) return
    onScroll()
    if (armed) remember()
  }, 100)
}, { passive: true })

document.addEventListener('click', (event) => {
  const target = event.target as HTMLElement | null
  const fragment = target?.closest<HTMLElement>('a.fragment-link')
  if (fragment) {
    event.preventDefault()
    if (prose) followFootnote(prose, fragment)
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

const api = { render, setHighlights, applyAppearance, highlightSelection, reveal }
window.elephant = api
