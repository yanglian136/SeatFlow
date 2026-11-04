<script setup lang="ts">
import { computed, nextTick, onMounted, ref, watch } from 'vue'

const props = defineProps<{
  label: string
  start: string
  end: string
  tone?: string
}>()

const grown = ref(false)

function minutes(value: string): number {
  const [h, m] = String(value).split(':')
  return Number(h || 0) * 60 + Number(m || 0)
}

const leftPct = computed(() => Math.min(1440, Math.max(0, minutes(props.start))) / 14.4)
const widthPct = computed(() => {
  const span = Math.max(0, minutes(props.end) - minutes(props.start))
  return Math.min(100 - leftPct.value, span / 14.4)
})

onMounted(() => {
  nextTick(() => {
    grown.value = true
  })
})

watch([leftPct, widthPct], () => {
  grown.value = false
  nextTick(() => {
    grown.value = true
  })
})
</script>

<template>
  <div class="axis-row">
    <span class="axis-name" :title="label">{{ label }}</span>
    <div class="axis-track">
      <div
        class="axis-fill"
        :class="tone"
        :style="{
          left: `${leftPct}%`,
          width: grown ? `${widthPct}%` : '0%'
        }"
      ></div>
    </div>
    <span class="axis-num">{{ start }} - {{ end }}</span>
  </div>
</template>
