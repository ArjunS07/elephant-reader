<template>
  <header class="topbar">
    <div class="topbar-inner">
      <RouterLink to="/feed" class="brand" aria-label="Elephant feed">
        <svg viewBox="0 0 28 28" aria-hidden="true">
          <path d="M5 19V13.5C5 9.5 8 7 12.5 7H16.5C19.8 7 22 9.2 22 12.2V16.5C22 18.2 23 19 24.3 19C25 19 25.5 18.5 25.5 17.8M5 19H9V15.5H13.5V19H17.5V14.5M13 10.5C11.2 10.5 10.5 12 10.8 13.8C11.1 15 12.3 15.3 13.5 14.5" />
          <circle cx="18.2" cy="11.2" r="0.85" fill="currentColor" stroke="none" />
        </svg>
        <span>elephant</span>
      </RouterLink>
      <nav class="primary-nav" aria-label="Reading">
        <RouterLink v-for="link in links" :key="link.to" :to="link.to" :class="{ active: section === link.to }">
          {{ link.label }}
        </RouterLink>
      </nav>
      <div class="header-tools" aria-label="Management">
        <RouterLink to="/sources" class="utility-button" :class="{ active: section === '/sources' }" aria-label="Sources" title="Sources">
          <svg viewBox="0 0 20 20" aria-hidden="true">
            <path d="M4 5.25h12M4 10h12M4 14.75h12M2.25 5.25h.01M2.25 10h.01M2.25 14.75h.01" />
          </svg>
        </RouterLink>
        <div ref="settingsRoot" class="settings-wrap">
          <button class="icon-text" type="button" aria-label="Appearance" :aria-expanded="settingsOpen" @click="settingsOpen = !settingsOpen">Aa</button>
          <div v-if="settingsOpen" class="settings-popover" role="dialog" aria-label="Appearance">
            <SettingChoice label="Theme" :options="themes" :value="prefs.theme" @change="setPrefs({ theme: $event as ThemeName })" />
            <template v-if="isReader">
              <SettingChoice label="Font" :options="fonts" :value="prefs.fontFamily" @change="setPrefs({ fontFamily: $event as FontFamily })" />
              <label class="setting-row slider-row">
                <span>Size</span>
                <input type="range" :min="FONT_SIZE_MIN" :max="FONT_SIZE_MAX" step="1" :value="prefs.fontSize" @input="setPrefs({ fontSize: Number(($event.target as HTMLInputElement).value) })" />
                <output>{{ prefs.fontSize }}</output>
              </label>
              <label class="setting-row slider-row">
                <span>Leading</span>
                <input type="range" min="1.5" max="1.85" step="0.05" :value="prefs.lineHeight" @input="setPrefs({ lineHeight: Number(($event.target as HTMLInputElement).value) })" />
                <output>{{ prefs.lineHeight.toFixed(2) }}</output>
              </label>
              <label class="setting-row slider-row">
                <span>Spacing</span>
                <input type="range" min="-0.02" max="0.08" step="0.01" :value="prefs.letterSpacing" @input="setPrefs({ letterSpacing: Number(($event.target as HTMLInputElement).value) })" />
                <output>{{ prefs.letterSpacing.toFixed(2) }}</output>
              </label>
              <SettingChoice label="Width" :options="widths" :value="prefs.columnWidth" @change="setPrefs({ columnWidth: $event as ColumnWidth })" />
            </template>
            <SettingChoice label="Align" :options="aligns" :value="prefs.align" @change="setPrefs({ align: $event as ColumnAlign })" />
            <div v-if="session?.authRequired.value" class="setting-row session-row">
              <span>Account</span>
              <button type="button" @click="session.signOut()">Sign out</button>
            </div>
          </div>
        </div>
      </div>
    </div>
  </header>
</template>

<script setup lang="ts">
import { computed, inject, onBeforeUnmount, onMounted, ref, watch, type Ref } from 'vue'
import { useRoute } from 'vue-router'
import { FONT_SIZE_MAX, FONT_SIZE_MIN } from '../lib/preferences.ts'
import { useLibrary } from '../lib/store.ts'
import type { ColumnAlign, ColumnWidth, FontFamily, ThemeName } from '../types.ts'
import SettingChoice from './SettingChoice.vue'

const session = inject<{ authRequired: Ref<boolean>; signOut: () => Promise<void> }>('session')

const route = useRoute()
const { prefs, setPrefs } = useLibrary()
const settingsOpen = ref(false)
const settingsRoot = ref<HTMLElement | null>(null)
const links = [
  { to: '/feed', label: 'Feed' },
  { to: '/later', label: 'Later' },
  { to: '/read', label: 'Read' },
]
const isReader = computed(() => route.name === 'item')
const section = computed(() => {
  if (route.name === 'item') return typeof route.query.from === 'string' ? `/${route.query.from}` : '/feed'
  return `/${route.path.split('/')[1] ?? ''}`
})
const themes = [{ value: 'light', label: 'Light' }, { value: 'warm', label: 'Warm' }, { value: 'dark', label: 'Dark' }, { value: 'auto', label: 'Auto' }]
const fonts = [
  { value: 'inter', label: 'Inter', font: 'Inter, system-ui, sans-serif' },
  { value: 'lora', label: 'Lora', font: 'Lora, Georgia, serif' },
  { value: 'newsreader', label: 'Newsreader', font: 'Newsreader, Georgia, serif' },
  { value: 'bitter', label: 'Bitter', font: 'Bitter, Georgia, serif' },
  { value: 'charter', label: 'Charter', font: 'Charter, "Bitstream Charter", "Sitka Text", Cambria, Georgia, serif' },
  { value: 'atkinson', label: 'Atkinson', font: '"Atkinson Hyperlegible Next", "Atkinson Hyperlegible", Inter, sans-serif' },
]
const widths = [{ value: 'cozy', label: 'Cozy' }, { value: 'standard', label: 'Standard' }, { value: 'wide', label: 'Wide' }]
const aligns = [{ value: 'left', label: 'Left' }, { value: 'center', label: 'Center' }]

function onPointer(event: MouseEvent) {
  if (settingsOpen.value && !settingsRoot.value?.contains(event.target as Node)) settingsOpen.value = false
}
function onKey(event: KeyboardEvent) {
  if (event.key === 'Escape') settingsOpen.value = false
}
onMounted(() => {
  document.addEventListener('mousedown', onPointer)
  window.addEventListener('keydown', onKey)
})
onBeforeUnmount(() => {
  document.removeEventListener('mousedown', onPointer)
  window.removeEventListener('keydown', onKey)
})
watch(() => route.fullPath, () => { settingsOpen.value = false })
</script>
