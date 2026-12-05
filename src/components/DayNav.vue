<template>
  <div ref="root" class="day-nav">
    <button type="button" :disabled="!previous" aria-label="Previous day with items" @click="previous && $emit('day', previous)">←</button>
    <strong>{{ formatDayHeading(day) }}</strong>
    <button type="button" :disabled="!next" aria-label="Next day with items" @click="next && $emit('day', next)">→</button>
    <div class="date-picker">
      <button type="button" aria-label="Choose date" :aria-expanded="pickerOpen" @click="pickerOpen = !pickerOpen">
        <svg viewBox="0 0 20 20"><path d="M4.5 6.5h11M6.5 3.5v3M13.5 3.5v3M4.5 4.5h11v12h-11zM7 9h2M11 9h2M7 12h2M11 12h2" /></svg>
      </button>
      <div v-if="pickerOpen" class="calendar-popover" role="dialog" aria-label="Choose date">
        <div class="calendar-head">
          <strong>{{ monthHeading }}</strong>
          <div>
            <button type="button" aria-label="Previous month" :disabled="!canPreviousMonth" @click="moveMonth(-1)">←</button>
            <button type="button" aria-label="Next month" :disabled="!canNextMonth" @click="moveMonth(1)">→</button>
          </div>
        </div>
        <div class="calendar-weekdays" aria-hidden="true">
          <span v-for="weekday in weekdays" :key="weekday">{{ weekday }}</span>
        </div>
        <div class="calendar-grid">
          <button
            v-for="entry in calendarDays"
            :key="entry.key"
            type="button"
            :class="[
              `density-${entry.density}`,
              { outside: !entry.inMonth, selected: entry.key === day, empty: !entry.count },
            ]"
            :disabled="entry.disabled"
            :aria-label="entry.label"
            :aria-current="entry.key === day ? 'date' : undefined"
            @click="chooseDay(entry.key)"
          >
            {{ entry.number }}
          </button>
        </div>
      </div>
    </div>
    <span class="day-count">{{ unread ? `${unread} unread · ` : '' }}{{ count }} {{ count === 1 ? 'item' : 'items' }}</span>
  </div>
</template>

<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { dayKey, formatDayHeading } from '../lib/format.ts'

const props = defineProps<{
  day: string
  earliest: string
  latest: string
  counts: Record<string, number>
  // The nearest days that have items; the arrows skip empty days.
  previous: string | null
  next: string | null
  unread: number
}>()
const emit = defineEmits<{ day: [day: string] }>()
const count = computed(() => props.counts[props.day] ?? 0)
const root = ref<HTMLElement | null>(null)
const pickerOpen = ref(false)
const shownMonth = ref(props.day.slice(0, 7))
const weekdays = ['S', 'M', 'T', 'W', 'T', 'F', 'S']
const monthHeading = computed(() => {
  const [year, month] = shownMonth.value.split('-').map(Number)
  return new Intl.DateTimeFormat(undefined, { month: 'long', year: 'numeric', timeZone: 'UTC' }).format(new Date(Date.UTC(year, month - 1, 1)))
})
const canPreviousMonth = computed(() => shownMonth.value > props.earliest.slice(0, 7))
const canNextMonth = computed(() => shownMonth.value < props.latest.slice(0, 7))
const densityByCount = computed(() => {
  const values = [...new Set(Object.values(props.counts).filter((value) => value > 0))].sort((a, b) => a - b)
  return new Map(values.map((value, index) => [value, Math.ceil(((index + 1) / values.length) * 4)]))
})
const calendarDays = computed(() => {
  const [year, month] = shownMonth.value.split('-').map(Number)
  const first = new Date(Date.UTC(year, month - 1, 1))
  const start = 1 - first.getUTCDay()
  return Array.from({ length: 42 }, (_, index) => {
    const date = new Date(Date.UTC(year, month - 1, start + index))
    const key = dayKey(date.toISOString())
    const itemCount = props.counts[key] ?? 0
    const dateLabel = new Intl.DateTimeFormat(undefined, { dateStyle: 'full', timeZone: 'UTC' }).format(date)
    return {
      key,
      number: date.getUTCDate(),
      inMonth: date.getUTCMonth() === month - 1,
      disabled: key < props.earliest || key > props.latest,
      count: itemCount,
      density: densityByCount.value.get(itemCount) ?? 0,
      label: `${dateLabel}, ${itemCount} ${itemCount === 1 ? 'item' : 'items'}`,
    }
  })
})

function moveMonth(delta: number) {
  const [year, month] = shownMonth.value.split('-').map(Number)
  const nextMonth = new Date(Date.UTC(year, month - 1 + delta, 1))
  shownMonth.value = `${nextMonth.getUTCFullYear()}-${String(nextMonth.getUTCMonth() + 1).padStart(2, '0')}`
}
function chooseDay(value: string) {
  emit('day', value)
  pickerOpen.value = false
}
function onPointer(event: MouseEvent) {
  if (!root.value?.contains(event.target as Node)) pickerOpen.value = false
}
function onKey(event: KeyboardEvent) {
  if (event.key === 'Escape') pickerOpen.value = false
}
watch(() => props.day, (value) => { shownMonth.value = value.slice(0, 7) })
onMounted(() => {
  document.addEventListener('mousedown', onPointer)
  window.addEventListener('keydown', onKey)
})
onBeforeUnmount(() => {
  document.removeEventListener('mousedown', onPointer)
  window.removeEventListener('keydown', onKey)
})
</script>
