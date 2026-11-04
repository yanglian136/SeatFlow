<script setup lang="ts">
import { onMounted, ref } from 'vue'
import { useRouter } from 'vue-router'
import { ElMessage, ElMessageBox } from 'element-plus'
import { cancelReservation, myReservations } from '@/api/student'
import type { MyReservation } from '@/types/api'
import { RESERVATION_STATUS, formatTimeRange } from '@/utils/display'
import { getErrorMessage } from '@/utils/http'

const router = useRouter()
const loading = ref(true)
const rows = ref<MyReservation[]>([])

async function load(): Promise<void> {
  loading.value = true
  try {
    const page = await myReservations({ page: 1, size: 20 })
    rows.value = page.records
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  } finally {
    loading.value = false
  }
}

async function cancel(row: MyReservation): Promise<void> {
  const ok = await ElMessageBox.confirm(
    `取消 ${row.roomName} ${formatTimeRange(row.startTime, row.endTime)} 的预约？临近时段取消会记一次违约。`,
    '取消预约',
    { confirmButtonText: '确认取消', cancelButtonText: '再想想', type: 'warning' }
  )
    .then(() => true)
    .catch(() => false)
  if (!ok) {
    return
  }
  try {
    const result = await cancelReservation(row.reservationId)
    ElMessage.success(result.violationRecorded ? '已取消，并记了一次违约' : '已取消')
    await load()
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  }
}

onMounted(load)
</script>

<template>
  <div>
    <div v-if="loading" class="skel m-skel" />
    <template v-else>
      <div v-if="rows.length === 0" class="m-empty">还没有预约记录。</div>
      <div v-else class="m-grid">
        <div v-for="row in rows" :key="row.reservationId" class="m-card">
          <div class="m-card-title">
            <span>{{ row.roomName }}</span>
            <span class="status" :class="RESERVATION_STATUS[row.status]?.tone ?? 'is-off'">
              <i></i>{{ row.statusText }}
            </span>
          </div>
          <div class="m-sub">
            {{ row.slotDate }} {{ formatTimeRange(row.startTime, row.endTime) }}
          </div>
          <div v-if="row.status === 0" class="m-row">
            <div>
              <div class="m-sub">签到码</div>
              <div class="m-code">{{ row.checkinCode }}</div>
              <div class="m-sub">截止 {{ row.expireAt }}</div>
            </div>
            <div class="m-acts">
              <button class="m-btn" type="button" @click="router.push(`/m/checkin?id=${row.reservationId}`)">去签到</button>
              <button class="m-btn ghost" type="button" @click="cancel(row)">取消</button>
            </div>
          </div>
        </div>
      </div>
    </template>
  </div>
</template>

<style scoped>
.m-acts {
  display: flex;
  gap: 8px;
  align-items: center;
}

.m-code {
  margin: 2px 0;
  color: var(--sf-text);
  font-family: ui-monospace, 'Cascadia Mono', Consolas, monospace;
  font-size: 16px;
  font-weight: 600;
  letter-spacing: 1px;
}
</style>
