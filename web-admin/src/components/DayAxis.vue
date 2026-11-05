<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref } from 'vue'
import type { Slot } from '@/types/api'

const props = withDefaults(
  defineProps<{
    slots: Slot[]
    /** 轨道高度：登录页看板 10px，卡片里 8px */
    height?: number
    /** 画"现在"竖线，并每秒跟着走 */
    now?: boolean
    scale?: 'none' | 'half' | 'full'
    /** 图例：管理端第一次看到这条轴需要知道颜色是什么意思 */
    legend?: boolean
  }>(),
  { height: 8, now: true, scale: 'none', legend: false }
)

const DAY_MINUTES = 1440

/** 段数一多，2px 间隙会把色带啃成一条虚线，超过 12 段就收到 1px */
const gap = computed(() => (props.slots.length > 12 ? 1 : 2))

function minutesOf(value: string): number {
  const [h, m] = value.split(':')
  return (Number(h) || 0) * 60 + (Number(m) || 0)
}

function styleOf(slot: Slot): Record<string, string> {
  const start = minutesOf(slot.startTime)
  const end = minutesOf(slot.endTime)
  return {
    left: `${(start / DAY_MINUTES) * 100}%`,
    width: `calc(${Math.max(((end - start) / DAY_MINUTES) * 100, 0.4)}% - ${gap.value}px)`
  }
}

function tone(slot: Slot): string {
  if (slot.remaining <= 0 || slot.status === 'FULL') {
    return 'is-full'
  }
  return slot.bookable ? 'is-open' : 'is-off'
}

function titleOf(slot: Slot): string {
  return `${slot.startTime}-${slot.endTime} 余 ${slot.remaining}/${slot.capacity}`
}

const nowPct = ref(0)
let timer = 0

function tick(): void {
  const d = new Date()
  nowPct.value = ((d.getHours() * 60 + d.getMinutes() + d.getSeconds() / 60) / DAY_MINUTES) * 100
}

onMounted(() => {
  if (!props.now) {
    return
  }
  tick()
  timer = window.setInterval(tick, 1000)
})

onBeforeUnmount(() => window.clearInterval(timer))
</script>

<template>
  <div class="day-axis" :style="{ height: `${height}px` }">
    <i
      v-for="slot in slots"
      :key="slot.slotId"
      :class="tone(slot)"
      :style="styleOf(slot)"
      :title="titleOf(slot)"
    />
    <span v-if="now" class="day-now" :style="{ left: `${nowPct}%` }" />
  </div>
  <div v-if="scale !== 'none'" class="day-scale">
    <template v-if="scale === 'full'">
      <span>00:00</span><span>06:00</span><span>12:00</span><span>18:00</span><span>24:00</span>
    </template>
    <template v-else>
      <span>00:00</span><span>12:00</span><span>24:00</span>
    </template>
  </div>
  <div v-if="legend" class="day-legend">
    <span><i class="lg is-open"></i>可约</span>
    <span><i class="lg is-full"></i>已满</span>
    <span><i class="lg is-off"></i>已结束 / 进行中</span>
  </div>
</template>

<style scoped>
.day-axis {
  position: relative;
  border-radius: 2px;
  background-color: #eef1f4;
  background-image: linear-gradient(to right, #e2e7ec 1px, transparent 1px);
  background-size: 25% 100%;
}

.day-axis i {
  position: absolute;
  top: 1px;
  bottom: 1px;
  border-radius: 2px;
  background: #c8d2dd;
}

.day-axis i.is-open {
  background: var(--sf-accent);
}

.day-axis i.is-full {
  background: #c45050;
}

.day-now {
  position: absolute;
  top: -4px;
  bottom: -4px;
  width: 1px;
  background: #26303b;
  transition: left 0.9s linear;
}

.day-now::after {
  position: absolute;
  top: -2px;
  left: -2px;
  width: 5px;
  height: 5px;
  border-radius: 50%;
  background: #26303b;
  content: '';
}

.day-scale {
  display: flex;
  justify-content: space-between;
  margin-top: 4px;
  color: var(--sf-faint);
  font-size: 10px;
  font-variant-numeric: tabular-nums;
}

.day-legend {
  display: flex;
  gap: 14px;
  margin-top: 6px;
  color: var(--sf-muted);
  font-size: 11px;
}

.day-legend .lg {
  display: inline-block;
  width: 10px;
  height: 6px;
  margin-right: 5px;
  border-radius: 2px;
  vertical-align: middle;
}

.day-legend .lg.is-open {
  background: var(--sf-accent);
}

.day-legend .lg.is-full {
  background: #c45050;
}

.day-legend .lg.is-off {
  background: #c8d2dd;
}

@media (prefers-reduced-motion: reduce) {
  .day-now {
    transition: none;
  }
}
</style>
