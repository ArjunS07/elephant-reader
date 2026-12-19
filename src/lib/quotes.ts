import type { DiscussionQuote, Item } from '../types.ts'

// The server lifts both from metadata onto the item.
export function quotesOf(item: Item): DiscussionQuote[] {
  return item.discussionQuotes ?? []
}

export function tractionOf(item: Item): string | undefined {
  return item.tractionNote ? withoutDotSeparators(item.tractionNote) : undefined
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
