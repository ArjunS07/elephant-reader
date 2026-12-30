<template>
  <main class="page tune-page">
    <header class="tune-head">
      <strong>Tune feed</strong>
      <span class="tune-meta">{{ picks }}/{{ pickTarget }} picks · {{ count }}/{{ target }} mix</span>
      <span class="tune-keys"><kbd>A</kbd> <kbd>B</kbd></span>
      <button type="button" class="tune-link" @click="choose('same')">Skip</button>
      <button type="button" class="tune-link" @click="showResults">Learned</button>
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
        {{ result.picks }} picks · {{ result.count }} mix<template v-if="result.agreement !== undefined"> · fit agrees with {{ Math.round(result.agreement * 100) }}%</template>
        · <button type="button" class="tune-link" @click="reset">Reset to defaults</button>
        · <button type="button" class="tune-link" @click="result = null">Keep going</button>
      </p>
    </section>

    <template v-else-if="mode === 'pick' && itemPair">
      <div class="tune-cards">
        <button v-for="side in sides" :key="itemPair[side].id" type="button" class="tune-card" :class="[`t-${typeClass(itemPair[side].sourceType)}`, { picked: picked === side }]" @click="choose(side)">
          <span class="tune-src">{{ itemPair[side].source }}<template v-if="itemPair[side].points !== undefined"> · {{ itemPair[side].points }}</template></span>
          <strong>{{ itemPair[side].title }}</strong>
          <span v-if="itemPair[side].excerpt" class="tune-excerpt">{{ itemPair[side].excerpt }}</span>
        </button>
      </div>
    </template>
    <template v-else-if="mode === 'mix' && pair">
      <div class="tune-slates">
        <ol v-for="side in sides" :key="side" class="tune-slate" :class="{ picked: picked === side }" @click="choose(side)">
          <li v-for="item in pair[side].items" :key="item.id" :class="`t-${typeClass(item.sourceType)}`">
            <span class="tune-src">{{ item.source }}</span>
            <span class="tune-title">{{ item.title }}</span>
            <span v-if="item.points !== undefined" class="tune-pts">{{ item.points }}</span>
          </li>
        </ol>
      </div>
    </template>
    <p v-else-if="!error" class="status-line">Loading…</p>
  </main>
</template>

<script setup lang="ts">
import { onBeforeUnmount, onMounted, ref } from 'vue'
import { tuneChoose, tuneFit, tuneItemPair, tunePair, tunePick, tuneReset, tuneStatus, type ItemPair, type TuneKnobs, type TunePair, type TuneStatus } from '../api.ts'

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
// Every mixEvery-th round compares the top 6 of two orderings, for spacing
// and mix; the rest are one-on-one picks between two items.
const mixEvery = 5

const mode = ref<'pick' | 'mix'>('pick')
const itemPair = ref<ItemPair | null>(null)
const pair = ref<TunePair | null>(null)
let nextItemPair: Promise<ItemPair> | null = null
let nextPair: Promise<TunePair> | null = null
let round = 0
const picks = ref(0)
const pickTarget = ref(40)
const count = ref(0)
const target = ref(20)
const error = ref('')
const picked = ref<'a' | 'b' | null>(null)
const fitting = ref(false)
const result = ref<TuneStatus | null>(null)
let shownAt = performance.now()
let busy = false

function typeClass(type: string): string {
  return ['hn', 'papers', 'youtube', 'podcast', 'rss', 'newsletter'].includes(type) ? type : 'other'
}

function prefetch() {
  nextItemPair = tuneItemPair()
  nextItemPair.catch(() => undefined)
  if ((round + 1) % mixEvery === mixEvery - 1) {
    nextPair = tunePair()
    nextPair.catch(() => undefined)
  }
}

async function advance() {
  error.value = ''
  try {
    if (round % mixEvery === mixEvery - 1) {
      pair.value = await (nextPair ?? tunePair())
      nextPair = null
      count.value = Math.max(count.value, pair.value.count)
      target.value = pair.value.target
      mode.value = 'mix'
    } else {
      itemPair.value = await (nextItemPair ?? tuneItemPair())
      pickTarget.value = itemPair.value.target
      mode.value = 'pick'
    }
    picked.value = null
    shownAt = performance.now()
    prefetch()
  } catch (reason) {
    error.value = reason instanceof Error ? reason.message : 'Could not load a pair'
  }
}

async function choose(choice: 'a' | 'b' | 'same') {
  if (busy || result.value) return
  busy = true
  picked.value = choice === 'same' ? null : choice
  const ms = performance.now() - shownAt
  try {
    if (mode.value === 'mix' && pair.value) {
      count.value = (await tuneChoose(pair.value, choice, ms)).count
    } else if (itemPair.value && choice !== 'same') {
      const other = choice === 'a' ? 'b' : 'a'
      picks.value = (await tunePick(itemPair.value[choice].id, itemPair.value[other].id, ms)).count
    } else if (choice === 'same') {
      // A skipped pick asks nothing; draw a fresh pair.
      nextItemPair = null
    }
    round++
    await advance()
  } catch (reason) {
    error.value = reason instanceof Error ? reason.message : 'Could not save'
  } finally {
    busy = false
  }
}

async function showResults() {
  result.value = await tuneStatus()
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
    picks.value = status.picks
    count.value = status.count
    target.value = status.target
  } catch {
    // The pair request reports the error.
  }
  void advance()
})
onBeforeUnmount(() => window.removeEventListener('keydown', onKey))
</script>
