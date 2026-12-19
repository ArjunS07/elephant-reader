<template>
  <span class="cap-picker" :class="{ inherited: mode === 'inherit' }">
    <select :value="mode" :aria-label="inherit ? 'Override for this source' : 'Rule for this type'" @change="onMode(($event.target as HTMLSelectElement).value)">
      <option v-if="inherit" value="inherit">{{ inheritedLabel }}</option>
      <option value="off">{{ inherit ? 'off' : '—' }}</option>
      <option value="all">all</option>
      <option value="day">/day</option>
      <option value="week">/week</option>
    </select>
    <input
      v-if="mode === 'day' || mode === 'week'"
      type="number"
      min="1"
      max="999"
      :value="value?.capCount ?? ''"
      aria-label="Cap"
      @change="onCount(($event.target as HTMLInputElement).value)"
    />
  </span>
</template>

<script lang="ts">
// null means no rule: the type isn't in the folder, or the source follows its type.
export type CapValue = { capCount: number | null; capPeriod: 'day' | 'week' } | null
</script>

<script setup lang="ts">
import { computed } from 'vue'

// inherited is the type's rule, shown (muted) while a source follows it.
const props = defineProps<{ value: CapValue; inherit?: boolean; inherited?: CapValue }>()
const emit = defineEmits<{ change: [value: CapValue] }>()

// A type with no rule is simply not in the folder ("—"). A source with no
// rule follows its type and shows the type's rule, muted; "off" is a cap of
// 0, which excludes it.
const mode = computed(() => {
  const value = props.value
  if (!value) return props.inherit ? 'inherit' : 'off'
  if (value.capCount === null) return 'all'
  if (value.capCount === 0) return 'off'
  return value.capPeriod
})

const inheritedLabel = computed(() => {
  const value = props.inherited
  if (!value || value.capCount === 0) return '—'
  if (value.capCount === null) return 'all'
  return `${value.capCount}/${value.capPeriod}`
})

function onMode(next: string) {
  if (next === 'inherit' || (next === 'off' && !props.inherit)) emit('change', null)
  else if (next === 'off') emit('change', { capCount: 0, capPeriod: 'day' })
  else if (next === 'all') emit('change', { capCount: null, capPeriod: 'day' })
  else {
    const count = props.value?.capCount && props.value.capCount > 0 ? props.value.capCount : next === 'day' ? 10 : 5
    emit('change', { capCount: count, capPeriod: next as 'day' | 'week' })
  }
}

function onCount(raw: string) {
  const count = Math.round(Number(raw))
  if (!Number.isFinite(count) || count < 1) return
  emit('change', { capCount: Math.min(count, 999), capPeriod: props.value?.capPeriod ?? 'day' })
}
</script>
