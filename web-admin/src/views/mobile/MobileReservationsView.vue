<script setup lang="ts">
import { onMounted, ref } from 'vue'
import { useRouter } from 'vue-router'
import { ElMessage, ElMessageBox } from 'element-plus'
import { cancelReservation, myReservations } from '@/api/student'
import type { MyReservation } from '@/types/api'
import { RESERVATION_STATUS, formatTimeRange } from '@/utils/display'
import { getErrorMessage } from '@/utils/http'
import { useIsWide } from '@/utils/viewport'

const router = useRouter()
const wide = useIsWide()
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

      <!-- 桌面：一条记录一行，几十条也能扫读 -->
      <div v-else-if="wide" class="m-table-card">
        <table class="m-table">
          <thead>
            <tr>
              <th>房间</th>
              <th>时段</th>
              <th>状态</th>
              <th>签到码</th>
              <th>操作</th>
            </tr>
          </thead>
          <tbody>
            <tr v-for="row in rows" :key="row.reservationId">
              <td>{{ row.roomName }}</td>
              <td class="m-td-time">{{ row.slotDate }} {{ formatTimeRange(row.startTime, row.endTime) }}</td>
              <td>
                <span class="status" :class="RESERVATION_STATUS[row.status]?.tone ?? 'is-off'">
                  <i></i>{{ row.statusText }}
                </span>
              </td>
              <td>
                <template v-if="row.status === 0">
                  <span class="m-td-code">{{ row.checkinCode }}</span>
                  <span class="m-td-sub">截止 {{ row.expireAt }}</span>
                </template>
                <span v-else class="m-td-sub">—</span>
              </td>
              <td>
                <div v-if="row.status === 0" class="m-acts">
                  <button class="m-btn" type="button" @click="router.push(`/m/checkin?id=${row.reservationId}`)">
                    去签到
                  </button>
                  <button class="m-btn ghost" type="button" @click="cancel(row)">取消</button>
                </div>
                <span v-else class="m-td-sub">—</span>
              </td>
            </tr>
          </tbody>
        </table>
      </div>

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

.m-table-card {
  border: 1px solid var(--sf-border);
  border-radius: 8px;
  background: #fff;
  overflow: hidden;
}

.m-table {
  width: 100%;
  border-collapse: collapse;
  font-size: 13px;
}

.m-table th {
  padding: 10px 16px;
  color: var(--sf-muted);
  font-size: 11px;
  font-weight: 500;
  text-align: left;
  background: #fbfcfd;
  border-bottom: 1px solid var(--sf-border);
}

.m-table td {
  padding: 12px 16px;
  border-bottom: 1px solid var(--sf-border-soft);
}

.m-table tbody tr:last-child td {
  border-bottom: none;
}

.m-table tbody tr:hover {
  background: #fafcfe;
}

.m-td-time {
  color: var(--sf-muted);
  font-variant-numeric: tabular-nums;
  white-space: nowrap;
}

.m-td-code {
  display: block;
  color: var(--sf-text);
  font-family: ui-monospace, 'Cascadia Mono', Consolas, monospace;
  font-size: 13px;
  letter-spacing: 1px;
}

.m-td-sub {
  display: block;
  color: var(--sf-faint);
  font-size: 11px;
}
</style>
