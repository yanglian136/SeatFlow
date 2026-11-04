<script setup lang="ts">
import { computed, nextTick, onMounted, ref, watch } from 'vue'

export interface TrendPoint {
  label: string
  value: number
  active?: boolean
}

const props = defineProps<{ points: TrendPoint[] }>()

const grown = ref(false)
const max = computed(() => Math.max(1, ...props.points.map((p) => p.value)))

function heightOf(value: number): string {
  return grown.value ? `${Math.round((value / max.value) * 100)}%` : '0%'
}

onMounted(() => {
  nextTick(() => {
    grown.value = true
  })
})

watch(
  () => props.points,
  () => {
    grown.value = false
    nextTick(() => {
      grown.value = true
    })
  }
)
</script>

<template>
  <div class="bars">
    <div
      v-for="(point, index) in points"
      :key="point.label"
      class="bar-col"
      :class="{ 'is-active': point.active, 'is-max': point.value > 0 && point.value === max }"
      :title="`${point.label}：${point.value} 笔预约`"
    >
      <div class="bar-track">
        <span class="bar-value">{{ point.value }}</span>
        <div
          class="bar-fill"
          :class="{ 'is-zero': point.value === 0 }"
          :style="{ height: heightOf(point.value), transitionDelay: `${index * 45}ms` }"
        ></div>
      </div>
      <span class="bar-label">{{ point.label }}</span>
    </div>
  </div>
</template>
