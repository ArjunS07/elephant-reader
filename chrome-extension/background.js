import { ApiError, getSettings, itemUrl, request } from './lib/api.js'

// Pages with less article text than this are saved as links.
const MIN_READER_CHARS = 280

// ---- capture ------------------------------------------------------------

function savable(url) {
  return /^https?:\/\//i.test(url || '')
}

async function capturePage(tab) {
  const fallback = { ok: false, url: tab.url, title: tab.title || tab.url, html: '' }
  try {
    const [injection] = await chrome.scripting.executeScript({
      target: { tabId: tab.id },
      files: ['vendor/Readability.js', 'extract.js'],
    })
    const result = injection?.result
    if (result && result.ok && savable(result.url)) return result
  } catch {
    // PDF viewer, Chrome Web Store, and other pages that refuse scripts.
  }
  return fallback
}

async function captureLink(tab, linkUrl) {
  let title = ''
  try {
    const [injection] = await chrome.scripting.executeScript({
      target: { tabId: tab.id },
      args: [linkUrl],
      func: (href) => {
        for (const a of document.querySelectorAll('a[href]')) {
          if (a.href !== href) continue
          const text = (a.innerText || a.getAttribute('title') || a.getAttribute('aria-label') || '').replace(/\s+/g, ' ').trim()
          if (text) return text
        }
        return ''
      },
    })
    title = injection?.result || ''
  } catch {
    // Fall back to the URL below.
  }
  if (!title || /^https?:\/\//.test(title)) {
    const url = new URL(linkUrl)
    title = (url.hostname.replace(/^www\./, '') + url.pathname).replace(/\/$/, '')
  }
  return { ok: false, url: linkUrl, title: title.slice(0, 500), html: '' }
}

// ---- send ---------------------------------------------------------------

function ingestBody(page, mode) {
  const reader = Boolean(page.html) && (page.textLength || 0) >= MIN_READER_CHARS
  const metadata = { kind: 'generic', savedWith: 'chrome-extension' }
  if (page.siteName) metadata.siteName = page.siteName
  if (page.publishedTime) metadata.originalPublishedAt = page.publishedTime
  if (page.lang) metadata.lang = page.lang
  const body = {
    canonicalUrl: page.url,
    title: page.title,
    openMode: reader ? 'reader' : 'external',
    metadata,
  }
  if (page.author) body.author = page.author
  if (page.excerpt) body.excerpt = page.excerpt.slice(0, 600)
  if (reader) body.contentHtml = page.html
  // The server keeps Read and Later apart: saving to Later clears read.
  // Read now on an article goes to Later too and opens the reader, which
  // marks it read once you reach the end, so a page you stop halfway through
  // is still waiting for you. A page saved as a link opens on its site,
  // where elephant can't tell, so it counts as read straight away.
  body.initialState = mode === 'later' || reader ? { inLater: true } : { readAt: new Date().toISOString() }
  return body
}

// mode is "later" or "read". Returns a plain object the popup can render.
async function send(page, mode, tab) {
  const settings = await getSettings()
  const response = await request('/v1/ingest', { method: 'POST', body: ingestBody(page, mode), settings })
  const item = response.items?.[0]
  if (!item) throw new ApiError(500, 'elephant did not return the saved item.')
  if (mode === 'read') {
    await chrome.tabs.create({
      url: itemUrl(settings.server, item.id),
      index: tab ? tab.index + 1 : undefined,
      openerTabId: tab?.id,
    })
  }
  return {
    ok: true,
    mode,
    id: item.id,
    // Undo takes a page out of Later. That's only right when this save
    // added it: a page you had already saved keeps its place.
    created: response.created?.[0] === true,
    title: item.title,
    url: itemUrl(settings.server, item.id),
    reader: item.openMode === 'reader',
  }
}

async function savePage(tab, mode) {
  if (!tab || !savable(tab.url)) throw new ApiError(0, 'Only web pages can be sent to elephant.', 'unsupported')
  return send(await capturePage(tab), mode, tab)
}

async function saveLink(tab, linkUrl, mode) {
  if (!savable(linkUrl)) throw new ApiError(0, 'Only web links can be sent to elephant.', 'unsupported')
  return send(await captureLink(tab, linkUrl), mode, tab)
}

function failure(error) {
  return { ok: false, code: error?.code || '', message: error?.message || 'Something went wrong.' }
}

// ---- badge feedback for shortcuts and menus ------------------------------

async function flash(tabId, ok) {
  if (tabId == null) return
  try {
    await chrome.action.setBadgeBackgroundColor({ tabId, color: ok ? '#8a4b2b' : '#bf3f44' })
    await chrome.action.setBadgeText({ tabId, text: ok ? '✓' : '!' })
    setTimeout(() => chrome.action.setBadgeText({ tabId, text: '' }).catch(() => {}), ok ? 2500 : 5000)
  } catch {
    // The tab may have closed.
  }
}

async function run(tab, task) {
  try {
    await task()
    await flash(tab?.id, true)
  } catch (error) {
    await flash(tab?.id, false)
    if (error?.code === 'permission' || error?.code === 'auth') chrome.runtime.openOptionsPage()
    console.warn('elephant:', error?.message || error)
  }
}

// ---- wiring -------------------------------------------------------------

chrome.runtime.onInstalled.addListener(async (details) => {
  chrome.contextMenus.removeAll(() => {
    chrome.contextMenus.create({ id: 'page-later', title: 'Read later', contexts: ['page'] })
    chrome.contextMenus.create({ id: 'page-read', title: 'Read now in elephant', contexts: ['page'] })
    chrome.contextMenus.create({ id: 'link-later', title: 'Read link later', contexts: ['link'] })
  })
  if (details.reason === 'install') {
    const { token } = await chrome.storage.local.get('token')
    if (!token) chrome.runtime.openOptionsPage()
  }
})

chrome.contextMenus.onClicked.addListener((info, tab) => {
  if (info.menuItemId === 'page-later') run(tab, () => savePage(tab, 'later'))
  else if (info.menuItemId === 'page-read') run(tab, () => savePage(tab, 'read'))
  else if (info.menuItemId === 'link-later') run(tab, () => saveLink(tab, info.linkUrl, 'later'))
})

chrome.commands.onCommand.addListener((command, tab) => {
  if (command === 'save-later') run(tab, () => savePage(tab, 'later'))
  else if (command === 'read-now') run(tab, () => savePage(tab, 'read'))
})

// The popup hands work to the service worker so a request keeps running
// after the popup closes (Read now closes it by opening a tab).
chrome.runtime.onMessage.addListener((message, sender, reply) => {
  if (sender.id !== chrome.runtime.id) return false
  if (message?.type === 'save') {
    chrome.tabs
      .get(message.tabId)
      .then((tab) => savePage(tab, message.mode === 'read' ? 'read' : 'later'))
      .then(reply, (error) => reply(failure(error)))
    return true
  }
  if (message?.type === 'undo-later') {
    request(`/v1/items/${encodeURIComponent(message.id)}/state`, { method: 'PATCH', body: { inLater: false } })
      .then(() => reply({ ok: true }), (error) => reply(failure(error)))
    return true
  }
  return false
})
