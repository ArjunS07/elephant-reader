#!/usr/bin/env node
// Import an Instapaper CSV export (Settings → Export → CSV) into elephant.
//
//   node scripts/import-instapaper.mjs instapaper-export.csv            # dry run
//   ELEPHANT_API_TOKEN=... node scripts/import-instapaper.mjs instapaper-export.csv --send
//
// Each page is fetched and run through the Chrome extension's extractor
// (chrome-extension/vendor/Readability.js + chrome-extension/extract.js) in
// jsdom. The cleaned HTML goes to the server, which converts it like pages
// saved from Chrome, so imported articles open in elephant's reader. Pages that can't be read (PDFs, paywalls, X, YouTube,
// pages that need JavaScript) are kept as links that open the original.
//
// Items go into an "Instapaper" manual source (src_instapaper, created if
// missing) through POST /v1/ingest, so no server change or deploy is needed.
//   Unread (and any custom folder) → in Later, unread
//   Archive                        → read, at the time it was saved
// The Instapaper save time becomes the item's date, and items are sent oldest
// first so Later keeps Instapaper's order. Highlighted selections become the
// excerpt. Re-running is safe: items are matched by URL and updated in place.
//
// Options:
//   --send           post to the server (default is a dry run that still fetches)
//   --links-only     skip fetching; import titles and links only
//   --server URL     defaults to $ELEPHANT_URL or https://elephant-reader-arjun.fly.dev
//   --out FILE       also write the ingest payload as JSON
//   --concurrency N  pages fetched at once (default 6)

import { readFileSync, writeFileSync } from 'node:fs'

const SOURCE = {
  id: 'src_instapaper',
  name: 'Instapaper',
  sourceType: 'manual',
  folder: 'Blogs',
  defaultOpenMode: 'external',
  defaultQueue: 'later',
}
const MAX_BATCH_BYTES = 4 << 20 // the server reads at most 8 MB per ingest request
const MAX_BATCH_ITEMS = 100
const MIN_READER_CHARS = 280 // same threshold as the Chrome extension
const FETCH_TIMEOUT_MS = 25_000
const MAX_PAGE_BYTES = 10 << 20
const USER_AGENT =
  'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36'
const TRACKING = /^(utm_[a-z]+|fbclid|gclid|mc_cid|mc_eid|igshid|ref_src)$/i

function parseArgs(argv) {
  const opts = {
    file: '',
    send: false,
    linksOnly: false,
    out: '',
    concurrency: 6,
    server: process.env.ELEPHANT_URL || 'https://elephant-reader-arjun.fly.dev',
  }
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i]
    if (arg === '--send') opts.send = true
    else if (arg === '--links-only') opts.linksOnly = true
    else if (arg === '--out') opts.out = argv[++i] || ''
    else if (arg === '--server') opts.server = argv[++i] || ''
    else if (arg === '--concurrency') opts.concurrency = Math.max(1, Number(argv[++i]) || 6)
    else if (arg === '-h' || arg === '--help') opts.help = true
    else if (!opts.file) opts.file = arg
    else throw new Error(`unexpected argument: ${arg}`)
  }
  opts.server = opts.server.replace(/\/+$/, '')
  return opts
}

// RFC 4180: quoted fields may hold commas, doubled quotes, and newlines.
export function parseCSV(text) {
  const rows = []
  let row = []
  let field = ''
  let quoted = false
  text = text.replace(/^﻿/, '')
  for (let i = 0; i < text.length; i += 1) {
    const ch = text[i]
    if (quoted) {
      if (ch === '"' && text[i + 1] === '"') {
        field += '"'
        i += 1
      } else if (ch === '"') quoted = false
      else field += ch
    } else if (ch === '"') quoted = true
    else if (ch === ',') {
      row.push(field)
      field = ''
    } else if (ch === '\n' || ch === '\r') {
      if (ch === '\r' && text[i + 1] === '\n') i += 1
      row.push(field)
      rows.push(row)
      row = []
      field = ''
    } else field += ch
  }
  if (field || row.length) {
    row.push(field)
    rows.push(row)
  }
  return rows.filter((r) => r.some((cell) => cell.trim() !== ''))
}

function cleanUrl(raw) {
  let url
  try {
    url = new URL(raw.trim())
  } catch {
    return ''
  }
  if (url.protocol !== 'http:' && url.protocol !== 'https:') return ''
  for (const key of [...url.searchParams.keys()]) if (TRACKING.test(key)) url.searchParams.delete(key)
  // Substack share links carry a referral code (?r=) that makes the same post
  // look like a different URL from the one the Chrome extension saves.
  if (url.pathname.startsWith('/p/')) {
    url.searchParams.delete('r')
    url.searchParams.delete('triedRedirect')
  }
  return url.href
}

function arxivId(href) {
  const url = new URL(href)
  if (!url.hostname.endsWith('arxiv.org')) return ''
  const match = url.pathname.match(/^\/(?:abs|pdf)\/([^/]+?)(?:\.pdf)?$/)
  return match ? match[1] : ''
}

function fallbackTitle(href) {
  const arxiv = arxivId(href)
  if (arxiv) return `arXiv ${arxiv}`
  const url = new URL(href)
  const last = url.pathname.split('/').filter(Boolean).pop() || ''
  let name = last
  try {
    name = decodeURIComponent(last)
  } catch {
    // keep the raw segment
  }
  const host = url.hostname.replace(/^www\./, '')
  return name ? `${host}: ${name}` : host
}

function clip(text, max) {
  const flat = text.replace(/\s+/g, ' ').trim()
  if (flat.length <= max) return flat
  const cut = flat.lastIndexOf(' ', max - 1)
  return `${flat.slice(0, cut > max / 2 ? cut : max - 1)}…`
}

// Items whose CSV row had no title; the fetched page's title replaces the fallback.
const untitled = new WeakSet()

export function toItems(rows) {
  const [header, ...body] = rows
  const col = Object.fromEntries(header.map((name, i) => [name.trim().toLowerCase(), i]))
  for (const need of ['url', 'title', 'folder', 'timestamp']) {
    if (!(need in col)) throw new Error(`CSV is missing the ${need} column. Is this an Instapaper export?`)
  }
  const byUrl = new Map()
  const skipped = []
  for (const row of body) {
    const get = (name) => (col[name] === undefined ? '' : (row[col[name]] ?? '').trim())
    const url = cleanUrl(get('url'))
    if (!url) {
      skipped.push(get('url') || '(empty)')
      continue
    }
    const seconds = Number(get('timestamp'))
    const saved = Number.isFinite(seconds) && seconds > 0 ? new Date(seconds * 1000) : new Date()
    const folder = get('folder') || 'Unread'
    const selection = get('selection')
    let tags = []
    try {
      tags = JSON.parse(get('tags') || '[]')
    } catch {
      tags = []
    }
    const savedAt = saved.toISOString()
    const metadata = { kind: 'generic', importedFrom: 'instapaper', instapaperFolder: folder, savedAt }
    if (selection) metadata.instapaperSelection = selection
    if (Array.isArray(tags) && tags.length) metadata.instapaperTags = tags
    const archived = folder.toLowerCase() === 'archive'
    const title = get('title')
    const item = {
      sourceId: SOURCE.id,
      canonicalUrl: url,
      title: clip(title || fallbackTitle(url), 500),
      publishedAt: savedAt,
      openMode: 'external',
      metadata,
      initialState: archived ? { inLater: false, readAt: savedAt } : { inLater: true },
    }
    if (!title) untitled.add(item)
    if (selection) item.excerpt = clip(selection, 600)
    const previous = byUrl.get(url)
    if (!previous || previous.publishedAt < item.publishedAt) byUrl.set(url, item)
  }
  // Oldest first: each insert gets a later saved_at, so Later lists the most
  // recently saved Instapaper item first, as Instapaper did.
  const items = [...byUrl.values()].sort((a, b) => a.publishedAt.localeCompare(b.publishedAt))
  return { items, skipped, duplicates: body.length - skipped.length - items.length }
}

// ---- fetching and extraction ----------------------------------------------

async function loadExtractor() {
  let jsdom
  try {
    jsdom = await import('jsdom')
  } catch {
    throw new Error('jsdom is not installed. Run `npm install` in the repo first, or pass --links-only.')
  }
  const readability = readFileSync(new URL('../chrome-extension/vendor/Readability.js', import.meta.url), 'utf8')
  const extract = readFileSync(new URL('../chrome-extension/extract.js', import.meta.url), 'utf8')
  const virtualConsole = new jsdom.VirtualConsole() // drop CSS and markup warnings
  return (html, url) => {
    // runScripts "outside-only" evaluates only our two files; the page's own
    // scripts never run and no subresources are loaded.
    const dom = new jsdom.JSDOM(html, { url, runScripts: 'outside-only', virtualConsole })
    try {
      dom.window.eval(readability)
      return dom.window.eval(extract)
    } finally {
      dom.window.close()
    }
  }
}

function charsetOf(contentType) {
  const match = /charset=["']?([\w-]+)/i.exec(contentType || '')
  try {
    return new TextDecoder(match ? match[1] : 'utf-8')
  } catch {
    return new TextDecoder('utf-8')
  }
}

async function fetchHtml(url) {
  const controller = new AbortController()
  const timer = setTimeout(() => controller.abort(), FETCH_TIMEOUT_MS)
  try {
    const response = await fetch(url, {
      redirect: 'follow',
      signal: controller.signal,
      headers: { 'User-Agent': USER_AGENT, Accept: 'text/html,application/xhtml+xml;q=0.9,*/*;q=0.5', 'Accept-Language': 'en-US,en;q=0.9' },
    })
    if (!response.ok) return { error: `HTTP ${response.status}` }
    const type = response.headers.get('content-type') || ''
    if (!/html|xml/i.test(type)) return { error: type.split(';')[0] || 'not html' }
    const bytes = await response.arrayBuffer()
    if (bytes.byteLength > MAX_PAGE_BYTES) return { error: 'page too large' }
    return { html: charsetOf(type).decode(bytes), finalUrl: response.url || url }
  } catch (error) {
    return { error: error.name === 'AbortError' ? 'timed out' : error.cause?.code || error.message }
  } finally {
    clearTimeout(timer)
  }
}

async function enrich(item, extract) {
  // arXiv PDFs: read the abstract page instead of the PDF.
  const arxiv = arxivId(item.canonicalUrl)
  const target = arxiv ? `https://arxiv.org/abs/${arxiv}` : item.canonicalUrl
  const page = await fetchHtml(target)
  if (page.error) return page.error
  let article
  try {
    article = extract(page.html, page.finalUrl)
  } catch (error) {
    return `extract failed: ${error.message}`
  }
  if (article?.title && untitled.has(item)) item.title = clip(article.title, 500)
  if (article?.author && !item.author) item.author = clip(article.author, 200)
  if (!item.excerpt && article?.excerpt) item.excerpt = clip(article.excerpt, 600)
  if (article?.siteName) item.metadata.siteName = article.siteName
  if (!article?.html || (article.textLength || 0) < MIN_READER_CHARS) return 'no article text'
  item.contentHtml = article.html
  item.openMode = 'reader'
  return ''
}

async function enrichAll(items, concurrency) {
  const extract = await loadExtractor()
  const failures = new Map()
  let done = 0
  let next = 0
  const tick = () => process.stdout.write(`\rFetched ${done}/${items.length}`)
  async function worker() {
    while (next < items.length) {
      const item = items[next++]
      const problem = await enrich(item, extract)
      if (problem) {
        const reason = problem.replace(/^HTTP (\d)\d\d$/, 'HTTP $1xx')
        failures.set(reason, [...(failures.get(reason) || []), item.canonicalUrl])
      }
      done += 1
      tick()
    }
  }
  tick()
  await Promise.all(Array.from({ length: Math.min(concurrency, items.length) }, worker))
  process.stdout.write('\n')
  return failures
}

// ---- sending --------------------------------------------------------------

async function api(server, token, path, init = {}) {
  const headers = { Accept: 'application/json', 'Content-Type': 'application/json' }
  if (token) headers.Authorization = `Bearer ${token}`
  const response = await fetch(server + path, { ...init, headers })
  const text = await response.text()
  let data = {}
  try {
    data = text ? JSON.parse(text) : {}
  } catch {
    data = { error: text.slice(0, 200) }
  }
  if (!response.ok) throw new Error(`${init.method || 'GET'} ${path}: ${response.status} ${data.error || response.statusText}`)
  return data
}

function batches(items) {
  const out = []
  let current = []
  let size = 0
  for (const item of items) {
    const bytes = Buffer.byteLength(JSON.stringify(item))
    if (current.length && (size + bytes > MAX_BATCH_BYTES || current.length >= MAX_BATCH_ITEMS)) {
      out.push(current)
      current = []
      size = 0
    }
    current.push(item)
    size += bytes
  }
  if (current.length) out.push(current)
  return out
}

async function send(server, token, items) {
  const { sources } = await api(server, token, '/v1/sources')
  if (!sources.some((source) => source.id === SOURCE.id)) {
    await api(server, token, '/v1/sources', { method: 'POST', body: JSON.stringify(SOURCE) })
    console.log(`Created source "${SOURCE.name}" (${SOURCE.id}).`)
  }
  let sent = 0
  for (const chunk of batches(items)) {
    const result = await api(server, token, '/v1/ingest', { method: 'POST', body: JSON.stringify({ items: chunk }) })
    sent += result.items?.length ?? 0
    process.stdout.write(`\rSent ${sent}/${items.length}`)
  }
  process.stdout.write('\n')
  return sent
}

async function main() {
  const opts = parseArgs(process.argv.slice(2))
  if (opts.help || !opts.file) {
    console.log('usage: node scripts/import-instapaper.mjs <instapaper-export.csv> [--send] [--links-only] [--server URL] [--out payload.json]')
    process.exit(opts.help ? 0 : 1)
  }
  const { items, skipped, duplicates } = toItems(parseCSV(readFileSync(opts.file, 'utf8')))
  const later = items.filter((item) => item.initialState.inLater).length
  console.log(`${items.length} items: ${later} to Later, ${items.length - later} archived as read, ${items.filter((i) => i.excerpt).length} with a highlighted selection.`)
  if (duplicates) console.log(`${duplicates} duplicate URL${duplicates === 1 ? '' : 's'} merged.`)
  if (skipped.length) console.log(`Skipped ${skipped.length} row(s) without an http(s) URL: ${skipped.slice(0, 5).join(', ')}`)

  if (!opts.linksOnly) {
    const failures = await enrichAll(items, opts.concurrency)
    const readable = items.filter((item) => item.openMode === 'reader').length
    console.log(`${readable} articles extracted for the reader, ${items.length - readable} kept as links.`)
    for (const [reason, urls] of [...failures].sort((a, b) => b[1].length - a[1].length)) {
      console.log(`  ${reason}: ${urls.length}  e.g. ${urls.slice(0, 2).join('  ')}`)
    }
  }

  if (opts.out) {
    writeFileSync(opts.out, JSON.stringify({ items }, null, 2))
    console.log(`Wrote ${opts.out}.`)
  }
  if (!opts.send) {
    console.log(`Dry run. Add --send to import into ${opts.server}.`)
    return
  }
  const token = process.env.ELEPHANT_API_TOKEN || ''
  if (!token) console.warn('ELEPHANT_API_TOKEN is not set; sending without a token.')
  const sent = await send(opts.server, token, items)
  console.log(`Imported ${sent} items into ${opts.server}.`)
}

main().catch((error) => {
  console.error(error.message || error)
  process.exit(1)
})
