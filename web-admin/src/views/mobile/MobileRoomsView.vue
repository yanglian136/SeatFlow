<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { ElMessage } from 'element-plus'
import { studentRooms, studentSlots } from '@/api/student'
import type { Room, Slot } from '@/types/api'
import { addDays, dateFromQuery, todayString } from '@/utils/display'
import { getErrorMessage } from '@/utils/http'
import DayAxis from '@/components/DayAxis.vue'

const route = useRoute()
const router = useRouter()

interface RoomDay {
  room: Room
  remaining: number
  capacity: number
  bookable: number
  slots: Slot[]
}

const loading = ref(true)
const rows = ref<RoomDay[]>([])

// 选中的日期写进 URL，刷新和返回都不会掉回今天；今天不带参数，链接保持干净
const date = computed(() => dateFromQuery(route.query.date))

function pickDate(day: string): void {
  const query: Record<string, string> = {}
  if (day !== todayString()) {
    query.date = day
  }
  void router.replace({ query })
}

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

watch(date, () => void load(), { immediate: true })
</script>

<template>
  <div>
    <div class="m-seg">
      <button
        v-for="day in days"
        :key="day"
        :class="{ 'is-on': day === date }"
        type="button"
        @click="pickDate(day)"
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
          <DayAxis :slots="row.slots" :height="8" scale="half" />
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
</style>
