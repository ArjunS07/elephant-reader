// Reading-position and footnote logic shared by the web reader
// (src/views/ItemView.vue) and the iOS reader page (apple/iOS/ReaderPage/reader.ts).

// Fonts swapping in, images loading, resizing, rotating or changing the text
// size all reflow the article. Keep the paragraph being read where it was on
// screen, rather than the same pixel offset, which lands somewhere else.
export const PLACE_Y = 120

export interface Place {
  block: Element
  within: number
}

// The block under PLACE_Y and how far into it. Near the top there is no
// place to keep; where no block is found the current place stands.
export function placeAt(root: HTMLElement, blocks: string, current: Place | null): Place | null {
  if (window.scrollY < 40) return null
  const box = root.getBoundingClientRect()
  const hit = document.elementFromPoint(box.left + Math.min(24, box.width / 2), PLACE_Y)
  const block = hit?.closest(blocks)
  if (!block || !root.contains(block)) return current
  const rect = block.getBoundingClientRect()
  return { block, within: rect.height > 0 ? (PLACE_Y - rect.top) / rect.height : 0 }
}

// How far to scroll so the place is back under PLACE_Y; 0 when it is.
export function placeDrift(place: Place | null): number {
  if (!place || !place.block.isConnected) return 0
  const rect = place.block.getBoundingClientRect()
  const drift = rect.top + place.within * rect.height - PLACE_Y
  return Math.abs(drift) < 1 ? 0 : drift
}

const SUPERSCRIPT_DIGITS: Record<string, string> = { '⁰': '0', '¹': '1', '²': '2', '³': '3', '⁴': '4', '⁵': '5', '⁶': '6', '⁷': '7', '⁸': '8', '⁹': '9' }

function footnoteLabel(link: Element): string {
  return [...(link.textContent ?? '').trim()].map((c) => SUPERSCRIPT_DIGITS[c] ?? c).join('').replace(/[[\]]/g, '')
}

// Where a footnote link goes. Converted articles mark the target with
// data-anchor. Older ones don't: a numbered link goes to that item of the
// last numbered list (where footnotes live), and a back link to the
// reference with the same number.
function footnoteTarget(root: HTMLElement, link: HTMLElement): HTMLElement | null {
  const fragment = link.dataset.fragment
  if (!fragment) return null
  const marked = root.querySelector<HTMLElement>(`[data-anchor="${CSS.escape(fragment)}"]`)
  if (marked) return marked
  const number = Number(footnoteLabel(link))
  if (Number.isInteger(number) && number > 0) {
    const lists = root.querySelectorAll('ol')
    return lists[lists.length - 1]?.querySelectorAll<HTMLElement>(':scope > li')[number - 1] ?? null
  }
  const owner = link.closest('li')
  const siblings = owner?.parentElement ? [...owner.parentElement.children] : []
  const index = owner ? siblings.indexOf(owner) + 1 : 0
  if (index > 0) {
    return [...root.querySelectorAll<HTMLElement>('a.fragment-link')].find((candidate) =>
      footnoteLabel(candidate) === String(index) && !candidate.closest('li')?.isSameNode(owner)) ?? null
  }
  return null
}

// Scrolls to a footnote link's target and flashes it. Returns the block it
// landed on, or null when the target is missing.
export function followFootnote(root: HTMLElement, link: HTMLElement): HTMLElement | null {
  const found = footnoteTarget(root, link)
  if (!found) return null
  const block = found.closest<HTMLElement>('li, p, h2, h3, h4, h5, h6, blockquote, td') ?? found
  const reduce = matchMedia('(prefers-reduced-motion: reduce)').matches
  block.scrollIntoView({ block: 'center', behavior: reduce ? 'auto' : 'smooth' })
  block.classList.remove('jumped-to')
  void block.offsetWidth
  block.classList.add('jumped-to')
  return block
}
