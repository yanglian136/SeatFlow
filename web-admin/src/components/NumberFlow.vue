<script setup lang="ts">
import { onBeforeUnmount, ref, watch } from 'vue'

const props = withDefaults(
  defineProps<{
    value: number
    format?: (n: number) => string
    duration?: number
  }>(),
  { duration: 420 }
)

const render = (n: number) => (props.format ? props.format(n) : String(Math.round(n)))
const shown = ref(render(props.value))
let frame = 0

watch(
  () => props.value,
  (to, from) => {
    cancelAnimationFrame(frame)
    if (window.matchMedia('(prefers-reduced-motion: reduce)').matches || from === to) {
      shown.value = render(to)
      return
    }
    const start = performance.now()
    const step = (now: number) => {
      const p = Math.min(1, (now - start) / props.duration)
      shown.value = render(from + (to - from) * (1 - Math.pow(1 - p, 3)))
      if (p < 1) {
        frame = requestAnimationFrame(step)
      }
    }
    frame = requestAnimationFrame(step)
  }
)

onBeforeUnmount(() => cancelAnimationFrame(frame))
</script>

<template>
  <span>{{ shown }}</span>
</template>
