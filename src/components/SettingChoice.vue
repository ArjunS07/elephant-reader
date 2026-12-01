<template>
  <div class="setting-row">
    <span>{{ label }}</span>
    <div class="choice-row">
      <button v-for="option in options" :key="option.value" type="button" :aria-pressed="value === option.value" :style="option.font ? { fontFamily: option.font } : undefined" @click="$emit('change', option.value)">
        {{ option.label }}
      </button>
    </div>
  </div>
</template>

<script setup lang="ts">
defineProps<{ label: string; options: Array<{ value: string; label: string; font?: string }>; value: string }>()
defineEmits<{ change: [value: string] }>()
</script>
