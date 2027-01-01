<template>
  <main class="page tune-page">
    <header class="tune-head">
      <strong>Tune feed</strong>
      <span class="tune-meta">{{ picks }}/{{ target }}</span>
      <span class="tune-keys"><kbd>A</kbd> <kbd>B</kbd></span>
      <button type="button" class="tune-link" @click="skip">Skip</button>
      <button type="button" class="tune-link" @click="toggleLearned">{{ learned ? 'Back' : 'Learned' }}</button>
    </header>

    <p v-if="error && pair" class="status-line error">{{ error }}</p>

    <section v-if="learned" class="tune-result">
      <table v-if="learned.length">
        <tbody>
          <tr v-for="row in learned" :key="row.source">
            <th>{{ row.source }}<template v-if="row.preference"> {{ row.preference === 'more' ? '↑' : '↓' }}</template></th>
            <td :class="row.weight > 0 ? 'up' : 'down'">{{ row.weight > 0 ? '+' : '' }}{{ row.weight.toFixed(2) }}</td>
          </tr>
        </tbody>
      </table>
    </section>

    <div v-else-if="pair" class="tune-cards">
      <button v-for="side in sides" :key="pair[side].id" type="button" class="tune-card" :class="[`t-${typeClass(pair[side].sourceType)}`, { picked: picked === side }]" @click="choose(side)">
        <span class="tune-src">{{ pair[side].source }}<template v-if="pair[side].points !== undefined"> · {{ pair[side].points }}</template></span>
        <strong>{{ pair[side].title }}</strong>
        <span v-if="pair[side].excerpt" class="tune-excerpt">{{ pair[side].excerpt }}</span>
      </button>
    </div>
    <ListStatus v-else :status="error ? 'failed' : 'loading'" :error="error" @retry="advance(null)" />
  </main>
</template>

<script setup lang="ts">
import { onBeforeUnmount, onMounted, ref } from 'vue'
import ListStatus from '../components/ListStatus.vue'
import { tuneItemPair, tunePick, tuneStatus, type ItemPair, type TuneStatus } from '../api.ts'

const sides = ['a', 'b'] as const

const pair = ref<ItemPair | null>(null)
let nextPair: Promise<ItemPair> | null = null
const picks = ref(0)
const target = ref(40)
const error = ref('')
const picked = ref<'a' | 'b' | null>(null)
const learned = ref<TuneStatus['learned'] | null>(null)
let shownAt = performance.now()
let busy = false

function typeClass(type: string): string {
  return ['hn', 'papers', 'youtube', 'podcast', 'rss', 'newsletter'].includes(type) ? type : 'other'
}

async function advance(next: Promise<ItemPair> | null) {
  error.value = ''
  try {
    pair.value = await (next ?? tuneItemPair())
    target.value = pair.value.target
    picked.value = null
    shownAt = performance.now()
    nextPair = tuneItemPair()
    nextPair.catch(() => undefined)
  } catch (reason) {
    error.value = reason instanceof Error ? reason.message : 'Could not load a pair'
  }
}

async function choose(side: 'a' | 'b') {
  if (!pair.value || busy || learned.value) return
  busy = true
  picked.value = side
  try {
    const other = side === 'a' ? 'b' : 'a'
    picks.value = (await tunePick(pair.value[side].id, pair.value[other].id, performance.now() - shownAt)).count
    await advance(nextPair)
  } catch (reason) {
    error.value = reason instanceof Error ? reason.message : 'Could not save'
  } finally {
    busy = false
  }
}

// A skipped pair asks nothing; the prefetched one may share an item with
// it, so draw fresh.
function skip() {
  if (busy || learned.value) return
  void advance(null)
}

async function toggleLearned() {
  if (learned.value) {
    learned.value = null
    return
  }
  const status = await tuneStatus()
  learned.value = status.learned ?? []
}

function onKey(event: KeyboardEvent) {
  if (event.metaKey || event.ctrlKey || event.altKey) return
  const key = event.key.toLowerCase()
  if (key === 'a' || key === 'arrowleft') void choose('a')
  else if (key === 'b' || key === 'arrowright') void choose('b')
  else if (key === '=' || key === 's' || key === ' ') skip()
  else return
  event.preventDefault()
}

onMounted(async () => {
  window.addEventListener('keydown', onKey)
  try {
    const status = await tuneStatus()
    picks.value = status.picks
    target.value = status.target
  } catch {
    // The pair request reports the error.
  }
  void advance(null)
})
onBeforeUnmount(() => window.removeEventListener('keydown', onKey))
</script>
