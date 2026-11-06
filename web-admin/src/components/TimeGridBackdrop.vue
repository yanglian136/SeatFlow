<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref } from 'vue'
import { startVisibleInterval } from '@/utils/visibility'

// 背景不是装饰性光斑：它是一张 08:00-22:00 的时段矩阵，亮起来的那一列就是"现在"。
// 因此它会随真实时间逐格前移，而不是循环播放一段动画。
const OPEN_HOUR = 8
const CLOSE_HOUR = 22
const COLUMNS = CLOSE_HOUR - OPEN_HOUR + 1
const ROW_HEIGHT = 21

const rows = ref(10)
const nowColumn = ref(-1)
let stopClock: (() => void) | null = null

function currentNowColumn(): number {
  const hour = new Date().getHours()
  return hour < OPEN_HOUR || hour > CLOSE_HOUR ? -1 : hour - OPEN_HOUR
}

function measure(): void {
  rows.value = Math.max(6, Math.ceil(window.innerHeight / ROW_HEIGHT) + 1)
  nowColumn.value = currentNowColumn()
}

// 用坐标算出来的稳定值，不用随机数：刷新或重排后同一格不会变色。
function shadeOf(col: number, row: number): number {
  return (col * 31 + row * 17 + ((col * row) % 7)) % 23
}

const cells = computed(() => {
  const list: { key: string; col: number; row: number; taken: boolean; pulse: boolean; delay: number }[] = []
  for (let row = 0; row < rows.value; row++) {
    for (let col = 0; col < COLUMNS; col++) {
      const shade = shadeOf(col, row)
      list.push({
        key: `${col}-${row}`,
        col,
        row,
        taken: shade < 5,
        pulse: shade === 11,
        delay: (shade % 9) * 0.9
      })
    }
  }
  return list
})

onMounted(() => {
  measure()
  window.addEventListener('resize', measure)
  // Local recomputation only, but a hidden tab has nobody to draw for; coming back refreshes at once.
  stopClock = startVisibleInterval(() => {
    nowColumn.value = currentNowColumn()
  }, 30000)
})

onBeforeUnmount(() => {
  window.removeEventListener('resize', measure)
  stopClock?.()
})
</script>

<template>
  <div class="tg" aria-hidden="true">
    <div class="tg-grid">
      <i
        v-for="cell in cells"
        :key="cell.key"
        class="tg-cell"
        :class="{ 'is-taken': cell.taken, 'is-now': cell.col === nowColumn, 'is-pulse': cell.pulse }"
        :style="{ '--delay': `${cell.delay}s` }"
      ></i>
    </div>
    <div class="tg-fade"></div>
  </div>
</template>

<style scoped>
.tg {
  position: fixed;
  inset: 0;
  z-index: 0;
  overflow: hidden;
  pointer-events: none;
}

.tg-grid {
  display: grid;
  grid-template-columns: repeat(15, minmax(0, 44px));
  justify-content: center;
  gap: 12px 14px;
  padding: 18px 0;
}

.tg-cell {
  height: 9px;
  border-radius: 2px;
  background: rgba(38, 48, 59, 0.05);
}

.tg-cell.is-taken {
  background: rgba(38, 48, 59, 0.1);
}

.tg-cell.is-now {
  background: rgba(47, 109, 179, 0.22);
  transition: background-color 0.6s var(--sf-ease);
}

.tg-cell.is-pulse {
  animation: tg-breathe 7s ease-in-out infinite;
  animation-delay: var(--delay, 0s);
}

@keyframes tg-breathe {
  0%,
  100% {
    opacity: 1;
  }
  50% {
    opacity: 0.35;
  }
}

/* 中间留出干净的阅读区，格子只在四周呼吸 */
.tg-fade {
  position: absolute;
  inset: 0;
  background: radial-gradient(ellipse 62% 46% at 50% 50%, var(--sf-bg) 55%, transparent 100%);
}
</style>
