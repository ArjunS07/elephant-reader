import { DEFAULT_SERVER, applyTheme, checkConnection, getSettings, normalizeServer, originPattern, refreshTheme } from './lib/api.js'

const $ = (id) => document.getElementById(id)
const status = $('status')

function setStatus(text, kind = '') {
  status.textContent = text
  status.className = `status ${kind}`.trim()
}

function localHost(server) {
  const host = new URL(server).hostname
  return host === 'localhost' || host === '127.0.0.1' || host === '[::1]' || host.endsWith('.localhost')
}

async function save(event) {
  event.preventDefault()
  let server
  try {
    server = normalizeServer($('server').value || DEFAULT_SERVER)
  } catch (error) {
    setStatus(error.message, 'error')
    return
  }
  const token = $('token').value.trim()

  // Request first, while the click still counts as a user gesture.
  let granted = false
  try {
    granted = await chrome.permissions.request({ origins: [originPattern(server)] })
  } catch (error) {
    setStatus(error.message, 'error')
    return
  }
  if (!granted) {
    setStatus(`Chrome needs access to ${new URL(server).host} to send pages there.`, 'error')
    return
  }
  if (token && new URL(server).protocol === 'http:' && !localHost(server)) {
    setStatus('Use https. The token would be sent unencrypted over http.', 'error')
    return
  }

  await chrome.storage.local.set({ server, token })
  $('server').value = server
  $('save').disabled = true
  setStatus('Connecting…')
  try {
    const settings = await getSettings()
    const session = await checkConnection(settings)
    if (session.authRequired && !session.authenticated) {
      setStatus(token ? 'elephant rejected this token.' : 'This server needs an API token.', 'error')
      return
    }
    const theme = await refreshTheme(settings)
    if (theme) applyTheme(theme)
    setStatus(`Connected to ${new URL(server).host}.`, 'ok')
  } catch (error) {
    setStatus(error.message || 'Could not connect.', 'error')
  } finally {
    $('save').disabled = false
  }
}

async function renderShortcuts() {
  const labels = { _execute_action: 'Open popup', 'save-later': 'Read later', 'read-now': 'Read now' }
  const list = $('shortcuts')
  list.textContent = ''
  for (const command of await chrome.commands.getAll()) {
    const label = labels[command.name]
    if (!label) continue
    const dt = document.createElement('dt')
    dt.textContent = label
    const dd = document.createElement('dd')
    const kbd = document.createElement('kbd')
    kbd.textContent = command.shortcut || 'Not set'
    dd.append(kbd)
    list.append(dt, dd)
  }
}

async function init() {
  const settings = await getSettings()
  applyTheme(settings.theme)
  $('server').value = settings.server
  $('token').value = settings.token
  $('form').addEventListener('submit', save)
  $('edit-shortcuts').addEventListener('click', () => chrome.tabs.create({ url: 'chrome://extensions/shortcuts' }))
  renderShortcuts()
}

init()
