import type { ColumnAlign, ColumnWidth, FontFamily, ThemeName, UserPreferences } from '../types.ts'

export const COLUMN_WIDTH: Record<ColumnWidth, string> = {
  cozy: '600px',
  standard: '672px',
  wide: '760px',
}

export const FONT_SIZE_MIN = 15
export const FONT_SIZE_MAX = 26

export const defaultPrefs: UserPreferences = {
  theme: 'warm',
  fontFamily: 'inter',
  fontSize: 18,
  lineHeight: 1.65,
  letterSpacing: 0,
  columnWidth: 'standard',
  align: 'left',
}

function clamp(n: number, min: number, max: number): number {
  return Math.min(max, Math.max(min, n))
}

function numberOr(value: unknown, fallback: number): number {
  const n = typeof value === 'number' ? value : Number(value)
  return Number.isFinite(n) ? n : fallback
}

function widthOf(value: unknown): ColumnWidth {
  if (value === 'cozy' || value === 'narrow') return 'cozy'
  if (value === 'wide') return 'wide'
  return 'standard'
}

const FONTS = new Set<FontFamily>(['inter', 'lora', 'newsreader', 'bitter', 'charter', 'atkinson'])

export function sanitizePrefs(input: Partial<UserPreferences> | null | undefined): UserPreferences {
  const theme: ThemeName =
    input?.theme === 'warm' || input?.theme === 'dark' || input?.theme === 'light' || input?.theme === 'auto' ? input.theme : defaultPrefs.theme
  const fontFamily: FontFamily = FONTS.has(input?.fontFamily as FontFamily) ? (input?.fontFamily as FontFamily) : defaultPrefs.fontFamily
  const align: ColumnAlign = input?.align === 'center' || input?.align === 'left' ? input.align : defaultPrefs.align
  const fontSize = clamp(Math.round(numberOr(input?.fontSize, defaultPrefs.fontSize)), FONT_SIZE_MIN, FONT_SIZE_MAX)
  const lineHeight = clamp(Math.round(numberOr(input?.lineHeight, defaultPrefs.lineHeight) * 20) / 20, 1.5, 1.85)
  const letterSpacing = clamp(Math.round(numberOr(input?.letterSpacing, defaultPrefs.letterSpacing) * 100) / 100, -0.02, 0.08)
  return { theme, fontFamily, fontSize, lineHeight, letterSpacing, columnWidth: widthOf(input?.columnWidth), align }
}

// public/boot.js reads this before the first paint, so a reload doesn't
// flash the default theme while preferences load from the server.
export const PREFS_KEY = 'elephant:prefs'

const darkQuery = typeof window !== 'undefined' && window.matchMedia ? window.matchMedia('(prefers-color-scheme: dark)') : null
let current: UserPreferences | null = null
darkQuery?.addEventListener('change', () => { if (current?.theme === 'auto') applyPrefs(current) })

// The theme to draw: auto is Warm in light mode and Dark in dark mode.
export function resolvedTheme(theme: ThemeName): Exclude<ThemeName, 'auto'> {
  if (theme !== 'auto') return theme
  return darkQuery?.matches ? 'dark' : 'warm'
}

export function applyPrefs(prefs: UserPreferences) {
  current = prefs
  const root = document.documentElement
  root.dataset.theme = resolvedTheme(prefs.theme)
  root.dataset.font = prefs.fontFamily
  root.style.setProperty('--reading-size', `${prefs.fontSize}px`)
  root.style.setProperty('--reading-leading', String(prefs.lineHeight))
  root.style.setProperty('--reading-tracking', `${prefs.letterSpacing}em`)
  root.style.setProperty('--column', COLUMN_WIDTH[prefs.columnWidth])
  root.dataset.align = prefs.align
  // Safari's toolbar and the Android status bar take the page's background.
  const meta = document.querySelector<HTMLMetaElement>('meta[name="theme-color"]')
  if (meta) meta.content = getComputedStyle(root).getPropertyValue('--bg').trim() || meta.content
  try {
    localStorage.setItem(PREFS_KEY, JSON.stringify({ ...prefs, column: COLUMN_WIDTH[prefs.columnWidth] }))
  } catch {
    // Private mode or storage full: the flash comes back, nothing breaks.
  }
}
