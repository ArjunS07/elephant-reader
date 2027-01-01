<template>
  <div class="item-actions">
    <button v-if="can(state, 'restore')" type="button" class="strong" @click="emit('act', 'restore')">Restore</button>
    <button
      v-for="entry in toggles"
      :key="entry.facet"
      type="button"
      class="icon-action"
      :data-action="entry.facet"
      :data-mark="!list || showsMark(list, entry.facet)"
      :aria-pressed="entry.on"
      :aria-label="entry.label"
      :title="`${entry.title} (${entry.key})`"
      @click="emit('act', entry.action)"
    >
      <svg viewBox="0 0 16 16" aria-hidden="true"><path v-for="d in entry.paths" :key="d" :d="d" /></svg>
    </button>
    <a v-if="discussion" :href="discussion" class="icon-action" data-action="comments" title="Comments" aria-label="Comments" target="_blank" rel="noopener noreferrer">
      <svg viewBox="0 0 16 16" aria-hidden="true"><path d="M3.25 3.75h9.5v6.25H6.4L3.25 12.4V3.75z" /></svg>
    </a>
    <!-- In a list, rows without comments keep the gap, so the icons line up. -->
    <span v-else-if="list && !can(state, 'restore')" class="icon-action" />
    <a v-if="original" :href="original" class="icon-action" data-action="original" title="Open original (o)" aria-label="Open original" v-bind="externalAttrs(original)">
      <svg viewBox="0 0 16 16" aria-hidden="true"><path d="M5.6 4H3.5v8.5H12v-2.1M8 3.5h4.5V8M12.5 3.5 6.8 9.2" /></svg>
    </a>
    <button v-if="list && can(state, 'trash')" type="button" class="icon-action" data-action="trash" title="Move to Trash (#)" aria-label="Move to Trash" @click="emit('act', 'trash')">
      <svg viewBox="0 0 16 16" aria-hidden="true"><path d="M3 4.5h10M6.5 4.5V3h3v1.5M4.5 4.5l.6 8.5h5.8l.6-8.5M7 7v4M9 7v4" /></svg>
    </button>
  </div>
</template>

<script setup lang="ts">
import { computed } from 'vue'
import { externalAttrs, safeUrl } from '../lib/format.ts'
import { can, facets, showsMark, toggle, type Action, type ListId } from '../lib/shelf.ts'
import type { UserItemState } from '../types.ts'

// An item's buttons, in the one order every screen and app uses: Later,
// Favorite, Read, then Comments, Original, then Trash. See "Order" in
// docs/library-model.md.
const props = defineProps<{
  state: UserItemState
  discussionUrl?: string | null
  // The article's own page, where the reader offers it.
  original?: string | null
  // The list the row is in; none in the reader.
  list?: ListId
}>()
const emit = defineEmits<{ act: [action: Action] }>()

const discussion = computed(() => safeUrl(props.discussionUrl))

const TOGGLES = [
  { facet: 'later', on: 'later', off: 'unlater', label: 'Read later', undo: 'Remove from Later', key: 's', paths: ['M4.5 2.75h7v10.5L8 10.4l-3.5 2.85z'] },
  { facet: 'favorite', on: 'favorite', off: 'unfavorite', label: 'Favorite', undo: 'Unfavorite', key: 'f', paths: ['m8 2.6 1.6 3.4 3.7.4-2.8 2.5.8 3.7L8 10.7l-3.3 1.9.8-3.7-2.8-2.5 3.7-.4z'] },
  { facet: 'read', on: 'read', off: 'unread', label: 'Mark read', undo: 'Mark unread', key: 'r', paths: ['M8 2.5a5.5 5.5 0 1 1 0 11 5.5 5.5 0 0 1 0-11z', 'm5.6 8.2 1.7 1.7 3.2-3.6'] },
] as const

const toggles = computed(() => {
  const on = facets(props.state)
  return TOGGLES.flatMap((entry) => {
    // The feed is for choosing what to read, so its rows leave Read out.
    if (props.list === 'feed' && entry.facet === 'read') return []
    const action = toggle(props.state, entry.on, entry.off)
    return action ? [{ ...entry, on: on[entry.facet], action, title: on[entry.facet] ? entry.undo : entry.label }] : []
  })
})
</script>
