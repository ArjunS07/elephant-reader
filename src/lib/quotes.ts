import type { DiscussionQuote, Item } from '../types.ts'

export function quotesOf(item: Item): DiscussionQuote[] {
  const shared = item.discussionQuotes ?? []
  if (shared.length) return shared
  if (item.metadata.kind === 'paper' || item.metadata.kind === 'generic') return item.metadata.discussionQuotes ?? []
  return []
}

export function tractionOf(item: Item): string | undefined {
  if (item.tractionNote) return withoutDotSeparators(item.tractionNote)
  if (item.metadata.kind === 'paper' && item.metadata.tractionNote) return withoutDotSeparators(item.metadata.tractionNote)
  return undefined
}

function withoutDotSeparators(value: string): string {
  return value.replace(/\s*·\s*/g, ', ')
}

export function labLine(item: Item): string | null {
  if (item.metadata.kind !== 'paper') return null
  const parts = [...(item.metadata.affiliations ?? [])]
  if (item.metadata.venue) parts.push(item.metadata.venue)
  return parts.length ? parts.join(', ') : null
}
