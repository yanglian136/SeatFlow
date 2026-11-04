<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import { useRouter } from 'vue-router'
import { ElMessage } from 'element-plus'
import { studentRooms, studentSlots } from '@/api/student'
import type { Room, Slot } from '@/types/api'
import { addDays, todayString } from '@/utils/display'
import { getErrorMessage } from '@/utils/http'

const router = useRouter()

interface RoomDay {
  room: Room
  remaining: number
  capacity: number
  bookable: number
  slots: Slot[]
}

const loading = ref(true)
const date = ref(todayString())
const rows = ref<RoomDay[]>([])

const totals = computed(() => ({
  rooms: rows.value.length,
  bookable: rows.value.reduce((sum, row) => sum + row.bookable, 0),
  remaining: rows.value.reduce((sum, row) => sum + row.remaining, 0)
}))

// 后端没有"跨房间某日余量"的聚合接口，这里就是 1 + N 次查询；房间数量小，先接受。
const days = computed(() => Array.from({ length: 7 }, (_, i) => addDays(todayString(), i)))

async function load(): Promise<void> {
  loading.value = true
  try {
    const rooms = await studentRooms()
    const details = await Promise.all(rooms.map((room) => studentSlots(room.id, date.value)))
    rows.value = rooms.map((room, index) => {
      const slots = details[index]?.slots ?? []
      return {
        room,
        remaining: slots.reduce((sum, slot) => sum + (slot.bookable ? slot.remaining : 0), 0),
        capacity: slots.reduce((sum, slot) => sum + slot.capacity, 0),
        bookable: slots.filter((slot) => slot.bookable).length,
        slots
      }
    })
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  } finally {
    loading.value = false
  }
}

function minutesOf(value: string): number {
  const [h, m] = value.split(':')
  return (Number(h) || 0) * 60 + (Number(m) || 0)
}

function segStyle(slot: Slot): Record<string, string> {
  const start = minutesOf(slot.startTime)
  const end = minutesOf(slot.endTime)
  return {
    left: `${(start / 1440) * 100}%`,
    width: `calc(${Math.max(((end - start) / 1440) * 100, 0.4)}% - 2px)`
  }
}

function tone(slot: Slot): string {
  if (slot.remaining <= 0 || slot.status === 'FULL') {
    return 'is-full'
  }
  return slot.bookable ? 'is-open' : 'is-off'
}

/** 现在时刻在 24 小时轴上的位置；每次加载刷新一次就够 */
const nowPct = computed(() => {
  const d = new Date()
  return ((d.getHours() * 60 + d.getMinutes()) / 1440) * 100
})

onMounted(load)
</script>

<template>
  <div>
    <div class="m-seg">
      <button
        v-for="day in days"
        :key="day"
        :class="{ 'is-on': day === date }"
        type="button"
        @click="((date = day), load())"
      >
        {{ day === todayString() ? '今天' : day.slice(5) }}
      </button>
    </div>

    <div v-if="!loading && rows.length > 0" class="m-sum">
      {{ totals.rooms }} 个自习室 · 可约 {{ totals.bookable }} 个时段 · 余量 {{ totals.remaining }}
    </div>

    <div v-if="loading" class="skel m-skel" />
    <div v-if="loading" class="skel m-skel" />

    <template v-else>
      <div v-if="rows.length === 0" class="m-empty">还没有开放的自习室，请让管理员先新增并生成时段。</div>
      <div v-else class="m-grid">
        <button
          v-for="row in rows"
          :key="row.room.id"
          class="m-card m-room"
          type="button"
          @click="router.push(`/m/rooms/${row.room.id}?date=${date}`)"
        >
          <div class="m-card-title">
            <span>{{ row.room.name }}</span>
            <span class="m-sub">{{ row.room.openTime }} - {{ row.room.closeTime }}</span>
          </div>
          <div class="m-sub">{{ row.room.location || '未填写位置' }}</div>
          <div class="m-axis">
            <i
              v-for="slot in row.slots"
              :key="slot.slotId"
              :class="tone(slot)"
              :style="segStyle(slot)"
              :title="`${slot.startTime}-${slot.endTime} 余 ${slot.remaining}/${slot.capacity}`"
            />
            <span class="m-axis-now" :style="{ left: `${nowPct}%` }" />
          </div>
          <div class="m-scale"><span>00:00</span><span>12:00</span><span>24:00</span></div>
          <div class="m-row">
            <span class="m-sub">可预约时段 {{ row.bookable }} 个 · 余量 {{ row.remaining }}</span>
            <span class="m-cta">{{ row.remaining > 0 ? '去预约' : '已满/已结束' }}</span>
          </div>
        </button>
      </div>
    </template>
  </div>
</template>

<style scoped>
.m-room {
  display: block;
  width: 100%;
  text-align: left;
  cursor: pointer;
  transition: border-color 0.16s ease;
}

.m-room:active {
  border-color: var(--sf-accent);
}

@media (min-width: 1000px) {
  .m-room:hover {
    border-color: var(--sf-accent);
  }
}

.m-cta {
  color: var(--sf-accent);
  font-size: 13px;
  font-weight: 600;
}

.m-sum {
  margin: 0 2px 10px;
  color: var(--sf-muted);
  font-size: 12px;
}

/* 卡片里的 24 小时余量条：和登录页同一套读法，只是不画刻度文字 */
.m-axis {
  position: relative;
  height: 8px;
  margin: 12px 0 4px;
  border-radius: 2px;
  background-color: #eef1f4;
  background-image: linear-gradient(to right, #e2e7ec 1px, transparent 1px);
  background-size: 25% 100%;
}

.m-axis i {
  position: absolute;
  top: 1px;
  bottom: 1px;
  border-radius: 2px;
  background: #c8d2dd;
}

.m-axis i.is-open {
  background: var(--sf-accent);
}

.m-axis i.is-full {
  background: #c45050;
}

.m-axis-now {
  position: absolute;
  top: -3px;
  bottom: -3px;
  width: 1px;
  background: #26303b;
}

.m-scale {
  display: flex;
  justify-content: space-between;
  color: var(--sf-faint);
  font-size: 10px;
  font-variant-numeric: tabular-nums;
}
</style>
