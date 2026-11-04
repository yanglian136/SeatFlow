<script setup lang="ts">
import { computed, nextTick, onMounted, ref, watch } from 'vue'

const props = defineProps<{ used: number; total: number }>()

const grown = ref(false)
const pct = computed(() =>
  props.total > 0 ? Math.min(100, Math.round((props.used / props.total) * 100)) : 0
)
const tone = computed(() => (pct.value >= 100 ? 'is-full' : pct.value >= 90 ? 'is-high' : ''))

onMounted(() => {
  nextTick(() => {
    grown.value = true
  })
})

watch(pct, () => {
  grown.value = false
  nextTick(() => {
    grown.value = true
  })
})
</script>

<template>
  <div class="usage-track">
    <div class="usage-fill" :class="tone" :style="{ width: grown ? `${pct}%` : '0%' }"></div>
  </div>
</template>
