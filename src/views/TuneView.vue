<template>
  <main class="page tune-page">
    <header class="tune-head">
      <strong>Tune feed</strong>
      <span class="tune-meta">{{ count }}/{{ target }}<template v-if="pair"> · {{ dayLabel }}</template></span>
      <span class="tune-keys"><kbd>A</kbd> <kbd>=</kbd> <kbd>B</kbd></span>
      <button v-if="count >= 10" type="button" class="tune-link" :disabled="fitting" @click="fit">{{ fitting ? 'Fitting…' : 'Fit' }}</button>
    </header>

    <p v-if="error" class="status-line error">{{ error }}</p>

    <section v-if="result" class="tune-result">
      <table>
        <thead><tr><th></th><th>Default</th><th>Fitted</th></tr></thead>
        <tbody>
          <tr v-for="key in knobKeys" :key="key">
            <th>{{ knobLabels[key] }}</th>
            <td>{{ result.defaults[key].toFixed(2) }}</td>
            <td :class="{ moved: Math.abs(result.knobs[key] - result.defaults[key]) > 0.05 }">{{ result.knobs[key].toFixed(2) }}</td>
          </tr>
        </tbody>
      </table>
      <table v-if="result.learned?.length">
        <thead><tr><th>Learned</th><th></th></tr></thead>
        <tbody>
          <tr v-for="row in result.learned" :key="row.source">
            <th>{{ row.source }}<template v-if="row.preference"> {{ row.preference === 'more' ? '↑' : '↓' }}</template></th>
            <td class="moved">{{ row.weight > 0 ? '+' : '' }}{{ row.weight.toFixed(2) }}</td>
          </tr>
        </tbody>
      </table>
      <p class="tune-meta">
        {{ result.count }} answers<template v-if="result.agreement !== undefined"> · fit agrees with {{ Math.round(result.agreement * 100) }}%</template>
        · <button type="button" class="tune-link" @click="reset">Reset to defaults</button>
        · <button type="button" class="tune-link" @click="result = null">Keep going</button>
      </p>
    </section>

    <template v-else-if="pair">
      <div class="tune-slates">
        <ol v-for="side in sides" :key="side" class="tune-slate" :class="{ picked: picked === side }">
          <li class="tune-label"><button type="button" class="tune-pick" @click="choose(side)">{{ side.toUpperCase() }}</button></li>
          <li v-for="item in pair[side].items" :key="item.id" :class="`t-${typeClass(item.sourceType)}`">
            <span class="tune-src">{{ item.source }}</span>
            <span class="tune-title">{{ item.title }}</span>
            <span v-if="item.points !== undefined" class="tune-pts">{{ item.points }}</span>
          </li>
        </ol>
      </div>
      <div class="tune-actions">
        <button type="button" @click="choose('a')">A</button>
        <button type="button" @click="choose('same')">Same</button>
        <button type="button" @click="choose('b')">B</button>
      </div>
    </template>
    <p v-else-if="!error" class="status-line">Loading…</p>
  </main>
</template>

<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref } from 'vue'
import { tuneChoose, tuneFit, tunePair, tuneReset, tuneStatus, type TuneKnobs, type TunePair, type TuneStatus } from '../api.ts'

const sides = ['a', 'b'] as const
const knobKeys: Array<keyof TuneKnobs> = ['recency', 'quality', 'topic', 'source', 'pace', 'hnShare']
const knobLabels: Record<keyof TuneKnobs, string> = {
  recency: 'Newness',
  quality: 'HN points',
  topic: 'Topic spread',
  source: 'Source spread',
  pace: 'Pacing',
  hnShare: 'HN share',
}

const pair = ref<TunePair | null>(null)
let nextPair: Promise<TunePair> | null = null
const count = ref(0)
const target = ref(40)
const error = ref('')
const picked = ref<'a' | 'b' | null>(null)
const fitting = ref(false)
const result = ref<TuneStatus | null>(null)
let shownAt = performance.now()
let busy = false

const dayLabel = computed(() => {
  if (!pair.value) return ''
  return new Date(`${pair.value.day}T12:00:00`).toLocaleDateString(undefined, { month: 'short', day: 'numeric' })
})

function typeClass(type: string): string {
  return ['hn', 'papers', 'youtube', 'podcast', 'rss', 'newsletter'].includes(type) ? type : 'other'
}

async function show(next: Promise<TunePair>) {
  try {
    pair.value = await next
    // A prefetched pair carries the count from before the last answer.
    count.value = Math.max(count.value, pair.value.count)
    target.value = pair.value.target
    picked.value = null
    shownAt = performance.now()
    nextPair = tunePair()
    nextPair.catch(() => undefined)
  } catch (reason) {
    error.value = reason instanceof Error ? reason.message : 'Could not load a pair'
  }
}

async function choose(choice: 'a' | 'b' | 'same') {
  if (!pair.value || busy || result.value) return
  busy = true
  picked.value = choice === 'same' ? null : choice
  try {
    const saved = await tuneChoose(pair.value, choice, performance.now() - shownAt)
    count.value = saved.count
    await show(nextPair ?? tunePair())
  } catch (reason) {
    error.value = reason instanceof Error ? reason.message : 'Could not save'
  } finally {
    busy = false
  }
}

async function fit() {
  fitting.value = true
  error.value = ''
  try {
    result.value = await tuneFit()
  } catch (reason) {
    error.value = reason instanceof Error ? reason.message : 'Could not fit'
  } finally {
    fitting.value = false
  }
}

async function reset() {
  result.value = await tuneReset()
}

function onKey(event: KeyboardEvent) {
  if (event.metaKey || event.ctrlKey || event.altKey) return
  const key = event.key.toLowerCase()
  const choice = key === 'a' || key === 'arrowleft' ? 'a' : key === 'b' || key === 'arrowright' ? 'b' : key === '=' || key === 's' || key === ' ' ? 'same' : null
  if (!choice) return
  event.preventDefault()
  void choose(choice)
}

onMounted(async () => {
  window.addEventListener('keydown', onKey)
  try {
    const status = await tuneStatus()
    count.value = status.count
    target.value = status.target
  } catch {
    // The pair request reports the error.
  }
  void show(tunePair())
})
onBeforeUnmount(() => window.removeEventListener('keydown', onKey))
</script>
