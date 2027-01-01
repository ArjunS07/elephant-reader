<template>
  <main v-if="gate !== 'open'" class="gate">
    <div class="gate-card">
      <div class="gate-mark">
        <svg viewBox="0 0 28 28" aria-hidden="true">
          <path d="M5 19V13.5C5 9.5 8 7 12.5 7H16.5C19.8 7 22 9.2 22 12.2V16.5C22 18.2 23 19 24.3 19C25 19 25.5 18.5 25.5 17.8M5 19H9V15.5H13.5V19H17.5V14.5M13 10.5C11.2 10.5 10.5 12 10.8 13.8C11.1 15 12.3 15.3 13.5 14.5" />
          <circle cx="18.2" cy="11.2" r="0.85" fill="currentColor" stroke="none" />
        </svg>
        <span>elephant</span>
      </div>
      <form v-if="gate === 'locked'" @submit.prevent="unlock">
        <label>
          <span>Passphrase or API token</span>
          <input
            v-model="passphrase"
            type="password"
            name="passphrase"
            autocomplete="current-password"
            autocapitalize="off"
            autocorrect="off"
            spellcheck="false"
            autofocus
          />
        </label>
        <button type="submit" :disabled="pending" :aria-busy="pending">Unlock</button>
        <p class="gate-error" role="status">{{ error }}</p>
      </form>
    </div>
  </main>
  <div v-else class="app-shell">
    <AppHeader />
    <RouterView v-slot="{ Component }">
      <component :is="Component" />
    </RouterView>
    <div v-if="lastTrashed" class="undo-bar" role="status">
      <span class="undo-text">Moved to Trash<template v-if="lastTrashed.title">: {{ lastTrashed.title }}</template></span>
      <button type="button" @click="restoreItem(lastTrashed.id)">Undo</button>
      <button type="button" class="undo-close" aria-label="Dismiss" @click="dismissTrashed">×</button>
    </div>
  </div>
</template>

<script setup lang="ts">
import { onBeforeUnmount, onMounted, provide, ref, watch } from 'vue'
import { ApiError, createSession, deleteSession, getSession, onUnauthorized } from './api.ts'
import AppHeader from './components/AppHeader.vue'
import { clearOffline } from './lib/offline.ts'
import { clearChanges, sendChanges, useTrashNotice } from './lib/store.ts'

type Gate = 'checking' | 'locked' | 'open'

const { lastTrashed, restoreItem, dismissTrashed } = useTrashNotice()

// Signed in here before: open at once on the saved lists while the server
// (which may be asleep) is asked. If the session has ended, it locks.
const SIGNED_IN = 'elephant.signedIn'
const gate = ref<Gate>(localStorage.getItem(SIGNED_IN) ? 'open' : 'checking')
const openedEarly = gate.value === 'open'
watch(gate, (next) => {
  if (next === 'open') localStorage.setItem(SIGNED_IN, '1')
  else if (next === 'locked') localStorage.removeItem(SIGNED_IN)
})
const passphrase = ref('')
const error = ref('')
const pending = ref(false)
const authRequired = ref(false)
let stopUnauthorized = () => undefined

async function signOut() {
  await sendChanges()
  await deleteSession().catch(() => undefined)
  await clearOffline()
  clearChanges()
  gate.value = 'locked'
}
provide('session', { authRequired, signOut })

async function unlock() {
  if (pending.value) return
  if (!passphrase.value) {
    error.value = 'Enter your passphrase or API token.'
    return
  }
  pending.value = true
  error.value = ''
  try {
    const status = await createSession(passphrase.value)
    if (status.authRequired && !status.authenticated) {
      error.value = 'That key did not match.'
      return
    }
    passphrase.value = ''
    gate.value = 'open'
    // The library asked before this session existed, and got nothing. Starting
    // over sends what waited, too.
    if (openedEarly) window.setTimeout(() => window.location.reload())
    else void sendChanges()
  } catch (reason) {
    if (reason instanceof ApiError && reason.status === 401) error.value = 'That key did not match.'
    else if (reason instanceof ApiError && reason.status === 429) error.value = 'Too many attempts. Try again in a few minutes.'
    else error.value = 'The library could not be reached.'
  } finally {
    pending.value = false
  }
}

onMounted(async () => {
  stopUnauthorized = onUnauthorized(() => { gate.value = 'locked' })
  try {
    const status = await getSession()
    authRequired.value = status.authRequired
    gate.value = status.authRequired && !status.authenticated ? 'locked' : 'open'
  } catch (reason) {
    authRequired.value = reason instanceof ApiError && reason.status === 401
    gate.value = authRequired.value ? 'locked' : 'open'
  }
})

onBeforeUnmount(() => stopUnauthorized())
</script>
