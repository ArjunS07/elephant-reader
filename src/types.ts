export type SourceType = 'rss' | 'newsletter' | 'youtube' | 'hn' | 'papers' | 'podcast' | 'snapshot' | 'manual'

export type OpenMode = 'reader' | 'external'

// auto follows the device: Warm in light mode, Dark in dark mode.
export type ThemeName = 'light' | 'warm' | 'dark' | 'auto'

export type FontFamily = 'inter' | 'lora' | 'newsreader' | 'bitter' | 'charter' | 'atkinson'

export type ColumnWidth = 'cozy' | 'standard' | 'wide'

export type ColumnAlign = 'left' | 'center'

export type HighlightColor = 'amber' | 'coral' | 'sage' | 'lavender' | 'plum'

export interface Source {
  id: string
  name: string
  sourceType: SourceType
  folder: string
  defaultOpenMode: OpenMode
  defaultQueue: 'feed' | 'later'
  feedUrl?: string
  emailAlias?: string
  config?: Record<string, unknown>
  enabled: boolean
  lastFetchedAt?: string | null
  lastError?: string | null
  createdAt?: string
  updatedAt?: string
}

export interface PaperLink {
  label: string
  url: string
}

export type QuoteKind = 'announcement' | 'qt' | 'reply' | 'self-reply'

export interface QuoteReply {
  text: string
  url?: string
  traction?: string
}

export interface DiscussionQuote {
  speaker: string
  affiliation?: string
  text: string
  url?: string
  kind?: QuoteKind
  traction?: string
  replies?: QuoteReply[]
}

export interface PaperMetadata {
  kind: 'paper'
  authors?: string[]
  affiliations?: string[]
  arxivId?: string
  venue?: string
  abstract?: string
  links?: PaperLink[]
}

export interface HnMetadata {
  kind: 'hn'
  points: number
  commentCount: number
}

export interface PodcastMetadata {
  kind: 'podcast'
  durationMin: number
  showName: string
}

export interface YoutubeMetadata {
  kind: 'youtube'
  channelName: string
  durationMin: number
}

export interface GenericMetadata {
  kind: 'generic'
  // When a page saved by the extension or share sheet says it was published.
  originalPublishedAt?: string
}

export type ItemMetadata = PaperMetadata | HnMetadata | PodcastMetadata | YoutubeMetadata | GenericMetadata

export interface Item {
  id: string
  sourceId: string
  externalId: string
  canonicalUrl: string
  discussionUrl?: string
  title: string
  author: string
  publishedAt: string
  publishedDay: string
  openMode: OpenMode
  actionUrl: string
  contentMarkdown?: string
  plainText: string
  excerpt?: string
  tractionNote?: string
  discussionQuotes?: DiscussionQuote[]
  metadata: ItemMetadata
  createdAt?: string
  updatedAt?: string
}

export interface UserItemState {
  inLater: boolean
  savedAt: string | null
  readAt: string | null
  readProgress: number
  // Set while the item is a favorite; independent of Read and Later.
  favoritedAt: string | null
  // Set while the item is in the trash. Trashed items leave every list but Trash.
  trashedAt: string | null
}

export interface Highlight {
  id: string
  itemId: string
  quote: string
  prefix: string
  suffix: string
  note: string
  color: HighlightColor
  createdAt: string
  updatedAt: string
}

export interface UserPreferences {
  theme: ThemeName
  fontFamily: FontFamily
  fontSize: number
  lineHeight: number
  /** Extra space between letters in the reader, in em. */
  letterSpacing: number
  columnWidth: ColumnWidth
  align: ColumnAlign
  updatedAt?: string
}

export interface RowModel {
  item: Item
  source: Source
  state: UserItemState
  highlightCount: number
}

export interface HighlightGroup extends RowModel {
  highlights: Highlight[]
  // The newest highlight's creation time.
  highlightedAt: string
}

export interface FeedResponse {
  day: string
  prevDay: string | null
  nextDay: string | null
  earliest: string | null
  latest: string | null
  counts: Record<string, number>
  items: RowModel[]
}

// A folder is a feed: the main feed, filtered by its rules.
export interface Folder {
  id: string
  name: string
  position: number
  isInbox: boolean
  createdAt?: string
  updatedAt?: string
}

// A rule sends one source, or every source of a type, into a folder. A null
// capCount means no cap and 0 excludes. A type rule's cap is shared by the
// type; a source rule overrides it.
export interface FolderRule {
  match: 'source' | 'type'
  value: string
  capCount: number | null
  capPeriod?: 'day' | 'week'
}

export interface FolderPreview {
  days: Record<string, number>
  perDay: number
  min: number
  max: number
  sampleDay: string
  sample: Array<{ id: string; title: string; sourceName: string }>
}
