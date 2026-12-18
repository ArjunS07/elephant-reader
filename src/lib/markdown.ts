import MarkdownIt from 'markdown-it'
import { isHttpUrl, safeUrl } from './format.ts'

export function escapeHtml(value: string): string {
  return value
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
}

// Stored content is CommonMark with GFM tables and strikethrough, produced by
// internal/content. Raw HTML inside it is shown as text, never rendered.
// typographer stays off: it is the source of markdown-it's known DoS issues.
const md = new MarkdownIt({ html: false, linkify: true, typographer: false })

interface RenderEnv {
  // Whether each open link rendered an <a>, so its close tag can match.
  links: boolean[]
  // The article's own URL. Links to it with a #fragment are footnotes.
  page: string
}

function linkStack(env: unknown): boolean[] {
  return (env as unknown as RenderEnv).links
}

const FRAGMENT_ID = /^[\w:.-]{1,200}$/

// The id a link jumps to within the article: "#fn1", or the article's own
// URL with a fragment (how articles converted before that change stored
// footnotes). Null for every other link.
function fragmentOf(raw: string, page: string): string | null {
  let id: string | null = null
  if (raw.startsWith('#')) id = raw.slice(1)
  else if (page) {
    try {
      const url = new URL(raw)
      const base = new URL(page)
      if (url.hash && url.origin === base.origin && url.pathname === base.pathname && url.search === base.search) id = url.hash.slice(1)
    } catch {
      id = null
    }
  }
  if (id == null) return null
  try {
    id = decodeURIComponent(id)
  } catch {
    return null
  }
  return FRAGMENT_ID.test(id) ? id : null
}

// A link whose URL safeUrl rejects (relative, javascript:, …) renders as its
// text alone, as it did before markdown-it. Footnote links stay in the page:
// the reader scrolls to the element whose link carries data-anchor.
md.renderer.rules.link_open = (tokens, idx, options, env, self) => {
  const token = tokens[idx]!
  const raw = String(token.attrGet('href') ?? '')
  // internal/content puts a link's own id in its title: "id:fnref1".
  const title = String(token.attrGet('title') ?? '')
  const anchor = title.startsWith('id:') && FRAGMENT_ID.test(title.slice(3)) ? title.slice(3) : null
  if (title.startsWith('id:')) token.attrs = (token.attrs ?? []).filter(([name]) => name !== 'title')
  const fragment = fragmentOf(raw, (env as unknown as RenderEnv).page)
  if (fragment) {
    linkStack(env).push(true)
    token.attrs = [['href', `#${fragment}`], ['class', 'fragment-link'], ['data-fragment', fragment]]
    if (anchor) token.attrs.push(['data-anchor', anchor])
    return self.renderToken(tokens, idx, options)
  }
  const href = safeUrl(raw)
  linkStack(env).push(href != null)
  if (href == null) return ''
  if (anchor) token.attrSet('data-anchor', anchor)
  if (isHttpUrl(href)) {
    token.attrSet('target', '_blank')
    token.attrSet('rel', 'noopener noreferrer')
  }
  return self.renderToken(tokens, idx, options)
}
md.renderer.rules.link_close = (tokens, idx, options, env, self) =>
  linkStack(env).pop() ? self.renderToken(tokens, idx, options) : ''

const renderImage = md.renderer.rules.image!
md.renderer.rules.image = (tokens, idx, options, env, self) => {
  const token = tokens[idx]!
  let src = String(token.attrGet('src') ?? '')
  if (!isHttpUrl(src)) return ''
  // The page only loads https images (its CSP, and mixed content). Most
  // hosts serve both, so ask for https rather than show a broken image.
  if (src.startsWith('http://')) {
    src = `https://${src.slice('http://'.length)}`
    token.attrSet('src', src)
  }
  // internal/content puts the image's size in its title, "size:800x600", so
  // the browser reserves the space and the text below doesn't jump.
  const size = /^size:(\d{1,5})x(\d{1,5})$/.exec(String(token.attrGet('title') ?? ''))
  if (size) {
    token.attrs = (token.attrs ?? []).filter(([name]) => name !== 'title')
    token.attrSet('width', size[1]!)
    token.attrSet('height', size[2]!)
  }
  token.attrSet('loading', 'lazy')
  token.attrSet('decoding', 'async')
  token.attrSet('referrerpolicy', 'no-referrer')
  return renderImage(tokens, idx, options, env, self)
}

// Wide tables scroll inside the reading column instead of widening it.
md.renderer.rules.table_open = () => '<div class="table-scroll"><table>\n'
md.renderer.rules.table_close = () => '</table></div>\n'

// html-to-markdown separated adjacent lists with a literal <!--THE END-->
// line, which raw-HTML-off rendering shows as text. Articles stored before
// internal/content stopped writing it still have it: switch the next list's
// bullet instead, which CommonMark also reads as a new list. Mirrors tidy()
// in internal/content.
const END_MARKER = '<!--THE END-->'
export function tidyMarkdown(source: string): string {
  if (!source.includes(END_MARKER)) return source
  let alter = false
  let previous = false
  const out: string[] = []
  for (let line of source.split('\n')) {
    if (line.trim() === END_MARKER) {
      alter = !previous
      continue
    }
    if (line === '' || line.startsWith(' ') || line.startsWith('\t')) {
      // Blank or indented: still inside the list.
    } else if (line.startsWith('- ')) {
      if (alter) line = `* ${line.slice(2)}`
    } else if (/^\d{1,9}\. /.test(line)) {
      if (alter) line = line.replace(/^(\d{1,9})\. /, '$1) ')
    } else {
      alter = false
    }
    previous = alter
    out.push(line)
  }
  return out.join('\n')
}

// page is the article's URL, so links to its own footnotes stay in the page.
export function markdownToHtml(source: string, page = ''): string {
  const env: RenderEnv = { links: [], page }
  return md.render(tidyMarkdown(source), env as unknown as Record<string, unknown>)
}
