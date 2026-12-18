<template>
  <main class="page folder-page">
    <form v-if="isNew" class="folder-head" @submit.prevent="create">
      <input ref="nameInput" v-model="name" class="folder-name" maxlength="48" placeholder="Folder name" aria-label="Folder name" required />
      <button type="submit" class="chip-icon" title="Create" aria-label="Create" :disabled="!name.trim() || busy">
        <svg viewBox="0 0 20 20" aria-hidden="true"><path d="M4.5 10.5l3.5 3.5 7.5-8" /></svg>
      </button>
      <RouterLink :to="feedLink" class="chip-icon" title="Cancel" aria-label="Cancel">
        <svg viewBox="0 0 20 20" aria-hidden="true"><path d="M5.5 5.5l9 9M14.5 5.5l-9 9" /></svg>
      </RouterLink>
    </form>

    <template v-else-if="folder">
      <div class="folder-head">
        <RouterLink :to="feedLink" class="chip-icon" title="Back to folder" aria-label="Back to folder">
          <svg viewBox="0 0 20 20" aria-hidden="true"><path d="M11.5 5l-5 5 5 5" /></svg>
        </RouterLink>
        <input v-model="name" class="folder-name" maxlength="48" aria-label="Folder name" @keydown.enter.prevent="($event.target as HTMLInputElement).blur()" @blur="rename" />
        <template v-if="!folder.isInbox">
          <button type="button" class="chip-icon" title="Move left" aria-label="Move left" :disabled="index <= 1" @click="move(-1)">
            <svg viewBox="0 0 20 20" aria-hidden="true"><path d="M12 5l-5 5 5 5" /></svg>
          </button>
          <button type="button" class="chip-icon" title="Move right" aria-label="Move right" :disabled="index >= folders.length - 1" @click="move(1)">
            <svg viewBox="0 0 20 20" aria-hidden="true"><path d="M8 5l5 5-5 5" /></svg>
          </button>
          <button v-if="!confirmDelete" type="button" class="chip-icon danger" title="Delete folder" aria-label="Delete folder" @click="confirmDelete = true">
            <svg viewBox="0 0 20 20" aria-hidden="true"><path d="M4.5 6h11M8 6V4.5h4V6M6 6l.7 9.5h6.6L14 6" /></svg>
          </button>
          <template v-else>
            <button type="button" class="danger-link confirm" @click="remove">Delete</button>
            <button type="button" class="chip-icon" title="Keep" aria-label="Keep" @click="confirmDelete = false">
              <svg viewBox="0 0 20 20" aria-hidden="true"><path d="M5.5 5.5l9 9M14.5 5.5l-9 9" /></svg>
            </button>
          </template>
        </template>
        <span class="folder-spacer" />
        <span v-if="preview" class="folder-preview" :title="`Last 14 days, as these rules would have filled it: ${preview.min} to ${preview.max} a day`">
          <svg class="spark" :viewBox="`0 0 ${sparkDays.length * 4} 16`" preserveAspectRatio="none" aria-hidden="true">
            <rect v-for="(n, i) in sparkDays" :key="i" :x="i * 4" :y="16 - barHeight(n)" width="3" :height="barHeight(n)" />
          </svg>
          ≈{{ Math.round(preview.perDay) }}/d
        </span>
        <button type="button" class="button primary compact" :disabled="!dirty || busy" @click="save">Save</button>
      </div>

      <table class="rule-table">
        <tbody>
          <template v-for="group in groups" :key="group.type">
            <tr class="rule-type">
              <td>
                <button type="button" class="disclose" :aria-expanded="open.has(group.type)" :aria-label="`Sources in ${group.label}`" @click="toggle(group.type)">
                  <svg viewBox="0 0 20 20" aria-hidden="true"><path d="M8 5.5l4.5 4.5L8 14.5" /></svg>
                </button>
                {{ group.label }}
              </td>
              <td class="rule-count">{{ group.sources.length }}</td>
              <td class="rule-overrides">{{ overrideCount(group) || '' }}</td>
              <td><CapPicker :value="ruleFor('type', group.type)" @change="setRule('type', group.type, $event)" /></td>
            </tr>
            <template v-if="open.has(group.type)">
              <tr v-for="source in group.sources" :key="source.id" class="rule-source" :class="{ paused: !source.enabled }">
                <td colspan="3">{{ source.name }}</td>
                <td><CapPicker :value="ruleFor('source', source.id)" inherit @change="setRule('source', source.id, $event)" /></td>
              </tr>
            </template>
          </template>
        </tbody>
      </table>

      <details v-if="preview?.sample.length" class="folder-sample">
        <summary>{{ preview.sampleDay }} · {{ preview.sample.length }}</summary>
        <ol>
          <li v-for="entry in preview.sample" :key="entry.id"><span>{{ entry.sourceName }}</span>{{ entry.title }}</li>
        </ol>
      </details>
    </template>

    <p v-if="error" class="status-line error">{{ error }}</p>
  </main>
</template>

<script setup lang="ts">
import { computed, nextTick, ref, watch } from 'vue'
import { RouterLink, useRoute, useRouter } from 'vue-router'
import * as api from '../api.ts'
import CapPicker, { type CapValue } from '../components/CapPicker.vue'
import { useLibrary } from '../lib/store.ts'
import type { FolderPreview, FolderRule, Source, SourceType } from '../types.ts'

const TYPE_LABELS: Record<SourceType, string> = {
  rss: 'RSS', newsletter: 'Newsletters', youtube: 'Video', hn: 'HN', papers: 'Papers', podcast: 'Podcasts', snapshot: 'Briefings', manual: 'Saved',
}

const route = useRoute()
const router = useRouter()
const { sources, folders, reloadFolders, feedCache } = useLibrary()
const id = computed(() => String(route.params.id ?? ''))
const isNew = computed(() => id.value === 'new')
const folder = computed(() => folders.value.find((entry) => entry.id === id.value))
const index = computed(() => folders.value.findIndex((entry) => entry.id === id.value))
const feedLink = computed(() => ({ name: 'feed', query: folder.value && !folder.value.isInbox ? { folder: folder.value.id } : {} }))
const name = ref('')
const rules = ref<FolderRule[]>([])
const saved = ref('')
const preview = ref<FolderPreview | null>(null)
const open = ref(new Set<string>())
const busy = ref(false)
const error = ref('')
const confirmDelete = ref(false)
const nameInput = ref<HTMLInputElement | null>(null)

const groups = computed(() => {
  const byType = new Map<string, Source[]>()
  for (const source of sources.value) {
    const list = byType.get(source.sourceType) ?? []
    list.push(source)
    byType.set(source.sourceType, list)
  }
  return [...byType.entries()]
    .map(([type, list]) => ({ type, label: TYPE_LABELS[type as SourceType] ?? type, sources: list.sort((a, b) => a.name.localeCompare(b.name)) }))
    .sort((a, b) => b.sources.length - a.sources.length)
})
const dirty = computed(() => JSON.stringify(sortRules(rules.value)) !== saved.value)
const sparkDays = computed(() => preview.value ? Object.keys(preview.value.days).sort().map((day) => preview.value!.days[day]) : [])

function sortRules(list: FolderRule[]) {
  return [...list].sort((a, b) => (a.match + a.value).localeCompare(b.match + b.value))
}

function barHeight(n: number) {
  const top = Math.max(1, preview.value?.max ?? 1)
  return n ? Math.max(1.5, (n / top) * 16) : 0.5
}

function ruleFor(match: 'source' | 'type', value: string): CapValue {
  const rule = rules.value.find((entry) => entry.match === match && entry.value === value)
  if (!rule) return null
  return { capCount: rule.capCount, capPeriod: rule.capPeriod ?? 'day' }
}

function setRule(match: 'source' | 'type', value: string, next: CapValue) {
  const rest = rules.value.filter((entry) => !(entry.match === match && entry.value === value))
  rules.value = next ? [...rest, { match, value, capCount: next.capCount, capPeriod: next.capPeriod }] : rest
}

function overrideCount(group: { sources: Source[] }) {
  return group.sources.filter((source) => rules.value.some((rule) => rule.match === 'source' && rule.value === source.id)).length
}

function toggle(type: string) {
  const next = new Set(open.value)
  if (next.has(type)) next.delete(type)
  else next.add(type)
  open.value = next
}

async function load() {
  error.value = ''
  confirmDelete.value = false
  preview.value = null
  if (isNew.value) {
    name.value = ''
    await nextTick()
    nameInput.value?.focus()
    return
  }
  try {
    if (!folders.value.length) await reloadFolders()
    name.value = folder.value?.name ?? ''
    const loaded = await api.folderRules(id.value)
    rules.value = loaded
    saved.value = JSON.stringify(sortRules(loaded))
  } catch (reason) {
    error.value = reason instanceof Error ? reason.message : 'Could not load the folder'
  }
}

// The preview follows every change, a moment after the last one.
let previewTimer = 0
let previewId = 0
watch(rules, () => {
  if (isNew.value || !folder.value) return
  window.clearTimeout(previewTimer)
  previewTimer = window.setTimeout(async () => {
    const current = ++previewId
    try {
      const next = await api.previewFolder(id.value, rules.value)
      if (current === previewId) preview.value = next
    } catch {
      // The preview is a hint; saving still reports errors.
    }
  }, 250)
}, { deep: true })

async function create() {
  busy.value = true
  error.value = ''
  try {
    const created = await api.createFolder(name.value)
    await reloadFolders()
    void router.replace({ name: 'folder', params: { id: created.id } })
  } catch (reason) {
    error.value = reason instanceof Error ? reason.message : 'Could not create the folder'
  } finally {
    busy.value = false
  }
}

async function rename() {
  if (!folder.value || name.value.trim() === folder.value.name) return
  try {
    await api.patchFolder(id.value, { name: name.value })
    await reloadFolders()
  } catch (reason) {
    error.value = reason instanceof Error ? reason.message : 'Could not rename the folder'
    name.value = folder.value.name
  }
}

// Positions count folders after Inbox, from 0.
async function move(delta: number) {
  try {
    await api.patchFolder(id.value, { position: index.value - 1 + delta })
    await reloadFolders()
  } catch (reason) {
    error.value = reason instanceof Error ? reason.message : 'Could not move the folder'
  }
}

async function save() {
  busy.value = true
  error.value = ''
  try {
    const stored = await api.putFolderRules(id.value, rules.value)
    rules.value = stored
    saved.value = JSON.stringify(sortRules(stored))
    feedCache.clear()
  } catch (reason) {
    error.value = reason instanceof Error ? reason.message : 'Could not save the rules'
  } finally {
    busy.value = false
  }
}

async function remove() {
  try {
    await api.deleteFolder(id.value)
    await reloadFolders()
    feedCache.clear()
    void router.replace({ name: 'feed' })
  } catch (reason) {
    error.value = reason instanceof Error ? reason.message : 'Could not delete the folder'
  }
}

watch(id, load, { immediate: true })
</script>
