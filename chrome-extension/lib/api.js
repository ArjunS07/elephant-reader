// Shared by the service worker, the popup, and the options page.
// The extension talks to the same /v1 API as the web app, authenticated with
// the server's ELEPHANT_API_TOKEN as a bearer token. The token stays in
// chrome.storage.local (never sync) on this machine.

export const DEFAULT_SERVER = 'https://elephant-reader-arjun.fly.dev'
const TIMEOUT_MS = 30_000 // a stopped Fly Machine can take a few seconds to boot

export class ApiError extends Error {
  constructor(status, message, code = '') {
    super(message)
    this.status = status
    this.code = code
  }
}

export function normalizeServer(raw) {
  const url = new URL(String(raw || '').trim())
  if (url.protocol !== 'https:' && url.protocol !== 'http:') throw new Error('Server must be an http or https URL')
  return url.origin
}

export function originPattern(server) {
  const url = new URL(server)
  return `${url.protocol}//${url.hostname}/*`
}

export async function getSettings() {
  const stored = await chrome.storage.local.get(['server', 'token', 'theme'])
  let server = DEFAULT_SERVER
  try {
    if (stored.server) server = normalizeServer(stored.server)
  } catch {
    // fall back to the default server
  }
  return { server, token: stored.token || '', theme: stored.theme || 'warm' }
}

export function hasOriginPermission(server) {
  return chrome.permissions.contains({ origins: [originPattern(server)] })
}

export async function request(path, { method = 'GET', body, settings } = {}) {
  const config = settings || (await getSettings())
  if (!(await hasOriginPermission(config.server))) {
    throw new ApiError(0, `Allow access to ${new URL(config.server).host} in Settings.`, 'permission')
  }
  const headers = { Accept: 'application/json' }
  if (config.token) headers.Authorization = `Bearer ${config.token}`
  if (body !== undefined) headers['Content-Type'] = 'application/json'
  const controller = new AbortController()
  const timer = setTimeout(() => controller.abort(), TIMEOUT_MS)
  let response
  try {
    response = await fetch(config.server + path, {
      method,
      headers,
      body: body === undefined ? undefined : JSON.stringify(body),
      credentials: 'omit',
      cache: 'no-store',
      signal: controller.signal,
    })
  } catch {
    throw new ApiError(0, `Couldn't reach ${new URL(config.server).host}.`, 'network')
  } finally {
    clearTimeout(timer)
  }
  if (response.status === 204) return undefined
  const text = await response.text()
  let data = {}
  try {
    data = text ? JSON.parse(text) : {}
  } catch {
    data = {}
  }
  if (response.status === 401) throw new ApiError(401, 'elephant rejected the API token. Check it in Settings.', 'auth')
  if (!response.ok) throw new ApiError(response.status, data.error || response.statusText || 'Request failed')
  return data
}

// Test the configured server and token. Returns { authRequired, authenticated }.
export async function checkConnection(settings) {
  await request('/v1/health', { settings })
  return request('/v1/session', { settings })
}

// Cache the reader theme so the popup opens in the same palette as the app.
export async function refreshTheme(settings) {
  try {
    const prefs = await request('/v1/preferences', { settings })
    if (prefs && ['light', 'warm', 'dark', 'auto'].includes(prefs.theme)) {
      await chrome.storage.local.set({ theme: prefs.theme })
      return prefs.theme
    }
  } catch {
    // Theme is cosmetic. Ignore failures.
  }
  return null
}

export function itemUrl(server, id) {
  return `${server}/item/${encodeURIComponent(id)}`
}

// "auto" follows the browser: Warm by day, Dark at night, like the app.
export function applyTheme(theme) {
  const resolved = theme === 'auto'
    ? (matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'warm')
    : theme
  document.documentElement.dataset.theme = ['light', 'warm', 'dark'].includes(resolved) ? resolved : 'warm'
}
