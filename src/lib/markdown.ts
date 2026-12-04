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

// Whether each open link rendered an <a>, so its close tag can match.
function linkStack(env: unknown): boolean[] {
  return (env as { links: boolean[] }).links
}

// A link whose URL safeUrl rejects (relative, javascript:, …) renders as its
// text alone, as it did before markdown-it.
md.renderer.rules.link_open = (tokens, idx, options, env, self) => {
  const token = tokens[idx]!
  const href = safeUrl(String(token.attrGet('href') ?? ''))
  linkStack(env).push(href != null)
  if (href == null) return ''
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
  if (!isHttpUrl(String(token.attrGet('src') ?? ''))) return ''
  token.attrSet('loading', 'lazy')
  token.attrSet('decoding', 'async')
  token.attrSet('referrerpolicy', 'no-referrer')
  return renderImage(tokens, idx, options, env, self)
}

// Wide tables scroll inside the reading column instead of widening it.
md.renderer.rules.table_open = () => '<div class="table-scroll"><table>\n'
md.renderer.rules.table_close = () => '</table></div>\n'

export function markdownToHtml(source: string): string {
  return md.render(source, { links: [] })
}
