<template>
  <span v-if="status === 'loading'" class="list-status waiting" role="status" aria-label="Loading"><span class="spinner" /></span>
  <button v-else-if="status === 'failed'" type="button" class="list-status retry" title="Retry" @click="$emit('retry')">
    <svg viewBox="0 0 20 20" aria-hidden="true"><path d="M15.5 10a5.5 5.5 0 1 1-1.7-4M15.5 3v3.5H12" /></svg>
    <span>{{ error }}</span>
  </button>
  <svg v-else-if="status === 'empty'" class="list-status list-symbol" viewBox="0 0 20 20" role="img" aria-label="Empty"><path :d="SYMBOLS[symbol]" /></svg>
</template>

<script setup lang="ts">
// What a list shows in place of rows, the same in every list: nothing and
// then a spinner while it loads, a retry when it failed, and its own symbol,
// faint, once the server has said there is nothing in it.
import type { ListStatus } from '../lib/loaded.ts'
import type { ListId } from '../lib/shelf.ts'

withDefaults(defineProps<{ status: ListStatus; error?: string; symbol?: ListId | 'sources' }>(), { error: '', symbol: 'feed' })
defineEmits<{ retry: [] }>()

const SYMBOLS: Record<ListId | 'sources', string> = {
  feed: 'M4 5h12v10H4zM7 8h6M7 11h6',
  later: 'M6 3.5h8v13l-4-3-4 3z',
  read: 'M10 3a7 7 0 1 1 0 14 7 7 0 0 1 0-14M7 10.2l2.1 2.1L13 8',
  favorites: 'M10 3.2l2.1 4.3 4.7.7-3.4 3.3.8 4.7-4.2-2.2-4.2 2.2.8-4.7L3.2 8.2l4.7-.7z',
  highlights: 'M4 16.5h12M7 13.5l-1.5-1.5L12 5l3 3-6.5 6.5H7z',
  trash: 'M4.5 6h11M8 6V4.5h4V6M6 6l.7 9.5h6.6L14 6',
  search: 'M8.5 3a5.5 5.5 0 1 1 0 11 5.5 5.5 0 0 1 0-11M12.5 12.5l4 4',
  sources: 'M4.5 15.5h.01M4.5 10.5a5 5 0 0 1 5 5M4.5 5.5a10 10 0 0 1 10 10',
}
</script>
