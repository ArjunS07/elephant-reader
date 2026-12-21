import type { Source, SourceType } from '../types.ts'

// Sources group by format only; topics live in folders.
export const FORMAT_LABELS: Record<SourceType, string> = {
  papers: 'Papers', rss: 'RSS', newsletter: 'Newsletters', hn: 'HN', podcast: 'Podcasts', youtube: 'Video', snapshot: 'Briefings', manual: 'Saved',
}

const FORMATS = Object.keys(FORMAT_LABELS) as SourceType[]

export function formatLabel(type: string): string {
  return FORMAT_LABELS[type as SourceType] ?? type
}

export function sourceInFormat(source: Source, tab: string): boolean {
  return tab === 'All' || formatLabel(source.sourceType) === tab
}

// No tabs when there's only one format: they would all show the same list.
export function sourceTabNames(sources: Source[]): string[] {
  const formats = FORMATS.filter((type) => sources.some((source) => source.sourceType === type)).map(formatLabel)
  return formats.length > 1 ? ['All', ...formats] : []
}
