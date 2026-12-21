import { applyTheme, getSettings, hasOriginPermission, refreshTheme } from './lib/api.js'

const $ = (id) => document.getElementById(id)
const els = {
  title: $('title'),
  host: $('host'),
  actions: $('actions'),
  later: $('later'),
  read: $('read'),
  done: $('done'),
  doneText: $('done-text'),
  open: $('open'),
  undo: $('undo'),
  status: $('status'),
}

let tab = null
let savedId = ''

function setStatus(text, { error = false, settingsLink = false } = {}) {
  els.status.textContent = text
  els.status.classList.toggle('error', error)
  if (settingsLink) {
    const link = document.createElement('button')
    link.type = 'button'
    link.className = 'link'
    link.textContent = 'Open settings'
    link.addEventListener('click', openSettings)
    els.status.append(' ', link)
  }
}

function busy(on) {
  els.later.disabled = on
  els.read.disabled = on
}

function openSettings() {
  chrome.runtime.openOptionsPage()
  window.close()
}

async function save(mode) {
  if (!tab) return
  busy(true)
  setStatus(mode === 'read' ? 'Opening in elephant…' : 'Saving…')
  const slow = setTimeout(() => setStatus('Waking up elephant…'), 3500)
  let result
  try {
    result = await chrome.runtime.sendMessage({ type: 'save', tabId: tab.id, mode })
  } catch (error) {
    result = { ok: false, message: error?.message || 'Something went wrong.' }
  } finally {
    clearTimeout(slow)
  }
  if (!result?.ok) {
    busy(false)
    const setup = result?.code === 'permission' || result?.code === 'auth'
    setStatus(result?.message || 'Something went wrong.', { error: true, settingsLink: setup })
    return
  }
  if (mode === 'read') {
    window.close()
    return
  }
  savedId = result.id
  els.undo.hidden = !result.created
  els.actions.hidden = true
  els.done.hidden = false
  els.doneText.textContent = 'Saved to Later'
  els.open.href = result.url
  setStatus(result.reader ? '' : 'Saved as a link. The article text could not be read from this page.')
}

async function undo() {
  if (!savedId) return
  els.undo.disabled = true
  const result = await chrome.runtime.sendMessage({ type: 'undo-later', id: savedId }).catch((error) => ({ ok: false, message: error?.message }))
  els.undo.disabled = false
  if (!result?.ok) {
    setStatus(result?.message || 'Could not undo.', { error: true })
    return
  }
  savedId = ''
  els.done.hidden = true
  els.actions.hidden = false
  busy(false)
  setStatus('Removed from Later.')
}

async function shortcuts() {
  try {
    const commands = await chrome.commands.getAll()
    const key = (name) => commands.find((c) => c.name === name)?.shortcut || ''
    $('key-later').textContent = key('save-later')
    $('key-read').textContent = key('read-now')
    for (const kbd of document.querySelectorAll('.foot kbd')) {
      if (!kbd.textContent) kbd.parentElement.hidden = true
    }
  } catch {
    document.querySelector('.foot').hidden = true
  }
}

async function init() {
  const settings = await getSettings()
  applyTheme(settings.theme)
  shortcuts()

  els.later.addEventListener('click', () => save('later'))
  els.read.addEventListener('click', () => save('read'))
  els.undo.addEventListener('click', undo)
  $('settings').addEventListener('click', openSettings)

  ;[tab] = await chrome.tabs.query({ active: true, currentWindow: true })
  const url = tab?.url || ''
  els.title.textContent = tab?.title || url || 'This tab'
  if (!/^https?:\/\//i.test(url)) {
    els.host.textContent = ''
    busy(true)
    setStatus('Only web pages can be sent to elephant.')
    return
  }
  els.host.textContent = new URL(url).hostname.replace(/^www\./, '')

  if (!(await hasOriginPermission(settings.server))) {
    busy(true)
    setStatus('Connect elephant to start saving.', { settingsLink: true })
    return
  }
  refreshTheme(settings).then((theme) => theme && applyTheme(theme))
}

init()
