<script setup lang="ts">
import { onMounted, ref } from 'vue'
import { useRoute } from 'vue-router'
import { ElMessage, ElMessageBox } from 'element-plus'
import { createReservation, joinWaitlist, studentSlots } from '@/api/student'
import type { RoomSlots } from '@/types/api'
import { SLOT_STATUS, formatTimeRange, todayString } from '@/utils/display'
import { getErrorMessage } from '@/utils/http'

const route = useRoute()
const loading = ref(true)
const busyId = ref<number | null>(null)
const data = ref<RoomSlots | null>(null)

const roomId = Number(route.params.roomId)
// 直接输入地址或刷新时 query 会丢，缺日期就兜底到今天，不能给一张空页
const date = String(route.query.date || todayString())

async function load(): Promise<void> {
  loading.value = true
  try {
    data.value = await studentSlots(roomId, date)
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  } finally {
    loading.value = false
  }
}

function tone(status: string): string {
  return SLOT_STATUS[status]?.tone ?? 'is-off'
}

function label(status: string): string {
  return SLOT_STATUS[status]?.label ?? status
}

async function book(slotId: number): Promise<void> {
  busyId.value = slotId
  try {
    const result = await createReservation(slotId)
    ElMessage.success(`已预约 ${result.roomName} ${result.startTime}-${result.endTime}，签到码 ${result.checkinCode}`)
    await load()
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  } finally {
    busyId.value = null
  }
}

async function queue(slotId: number): Promise<void> {
  const ok = await ElMessageBox.confirm('该时段已满，加入候补队列？有空位时会站内信通知你。', '候补', {
    confirmButtonText: '加入候补',
    cancelButtonText: '取消',
    type: 'info'
  })
    .then(() => true)
    .catch(() => false)
  if (!ok) {
    return
  }
  busyId.value = slotId
  try {
    await joinWaitlist(slotId)
    ElMessage.success('已进入候补队列')
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  } finally {
    busyId.value = null
  }
}

onMounted(load)
</script>

<template>
  <div>
    <div v-if="loading" class="skel m-skel" />
    <template v-else-if="data">
      <div class="m-sub m-context">{{ data.roomName }} · {{ date }}</div>
      <div v-if="data.slots.length === 0" class="m-empty">这一天还没有时段。</div>
      <div v-else class="m-grid">
        <div v-for="(slot, index) in data.slots" :key="slot.slotId" class="m-card m-slot" :style="{ '--row-i': index }">
          <div class="m-card-title">
            <span>{{ formatTimeRange(slot.startTime, slot.endTime) }}</span>
            <span class="status" :class="tone(slot.status)"><i></i>{{ label(slot.status) }}</span>
          </div>
          <div class="m-meter">
            <i
              :class="{ 'is-high': slot.capacity > 0 && slot.remaining / slot.capacity <= 0.1, 'is-full': slot.remaining === 0 }"
              :style="{ width: slot.capacity > 0 ? `${Math.round(((slot.capacity - slot.remaining) / slot.capacity) * 100)}%` : '0%' }"
            />
          </div>
          <div class="m-row">
            <span class="m-sub">余量 {{ slot.remaining }} / {{ slot.capacity }}</span>
            <button
              v-if="slot.bookable && slot.remaining > 0"
              class="m-btn"
              type="button"
              :disabled="busyId === slot.slotId"
              @click="book(slot.slotId)"
            >
              {{ busyId === slot.slotId ? '提交中' : '预约' }}
            </button>
            <button
              v-else-if="slot.status === 'FULL'"
              class="m-btn ghost"
              type="button"
              :disabled="busyId === slot.slotId"
              @click="queue(slot.slotId)"
            >
              候补
            </button>
            <span v-else class="m-sub">不可预约</span>
          </div>
        </div>
      </div>
    </template>
  </div>
</template>

<style scoped>
.m-context {
  margin: 0 2px 10px;
}

.m-slot {
  animation: sf-row-in 0.26s var(--sf-ease) backwards;
  animation-delay: calc(var(--row-i, 0) * 30ms);
}

.m-meter {
  margin-bottom: 4px;
}
</style>
