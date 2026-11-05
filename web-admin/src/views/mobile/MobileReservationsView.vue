<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { ElMessage, ElMessageBox } from 'element-plus'
import { cancelReservation, myReservations } from '@/api/student'
import type { MyReservation } from '@/types/api'
import { RESERVATION_STATUS, formatTimeRange } from '@/utils/display'
import { getErrorMessage } from '@/utils/http'
import { useIsWide } from '@/utils/viewport'

const route = useRoute()
const router = useRouter()
const wide = useIsWide()
const loading = ref(true)
const rows = ref<MyReservation[]>([])
const total = ref(0)
const size = 10

const filters: { label: string; value: number | null }[] = [
  { label: '全部', value: null },
  { label: '待签到', value: 0 },
  { label: '已签到', value: 1 },
  { label: '已取消', value: 2 },
  { label: '超时取消', value: 3 }
]

// 筛选与页码只认 URL：刷新、返回、把链接发给同学都保持得住（时段页丢日期就是这个坑）
const status = computed<number | null>(() => {
  const raw = Number(route.query.status)
  return Number.isInteger(raw) && raw >= 0 && raw <= 3 ? raw : null
})

const requestedPage = computed(() => {
  const raw = Number(route.query.page)
  return Number.isInteger(raw) && raw >= 1 ? raw : 1
})

const pages = computed(() => Math.max(1, Math.ceil(total.value / size)))

// 手输 ?page=9 时总数还不知道，第一趟按第 1 页取；拿到 total 后这里自动夹到最后一页，
// watch 再取一次，页面不会出现"这一类还没有记录"这种假空态
const page = computed(() => Math.min(requestedPage.value, pages.value))

function writeQuery(nextStatus: number | null, nextPage: number): void {
  const query: Record<string, string> = {}
  if (nextStatus !== null) {
    query.status = String(nextStatus)
  }
  if (nextPage > 1) {
    query.page = String(nextPage)
  }
  void router.replace({ query })
}

async function load(): Promise<void> {
  loading.value = true
  try {
    const params: { page: number; size: number; status?: number } = { page: page.value, size }
    if (status.value !== null) {
      params.status = status.value
    }
    const result = await myReservations(params)
    rows.value = result.records
    total.value = result.total
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  } finally {
    loading.value = false
  }
}

function pick(value: number | null): void {
  writeQuery(value, 1)
}

function go(to: number): void {
  if (to < 1 || to > pages.value || to === page.value) {
    return
  }
  writeQuery(status.value, to)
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

watch([status, page], () => void load(), { immediate: true })
</script>

<template>
  <div>
    <div class="m-seg m-filter">
      <button
        v-for="item in filters"
        :key="String(item.value)"
        :class="{ 'is-on': status === item.value }"
        type="button"
        @click="pick(item.value)"
      >
        {{ item.label }}
      </button>
    </div>

    <div v-if="loading" class="skel m-skel" />
    <template v-else>
      <div v-if="rows.length === 0" class="m-empty">这一类还没有预约记录。</div>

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

      <div v-if="total > size" class="m-pager">
        <button class="m-btn ghost" type="button" :disabled="page <= 1" @click="go(page - 1)">上一页</button>
        <span class="m-sub">共 {{ total }} 条 · 第 {{ page }} / {{ pages }} 页</span>
        <button class="m-btn ghost" type="button" :disabled="page >= pages" @click="go(page + 1)">下一页</button>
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

.m-filter {
  margin-bottom: 12px;
}

.m-pager {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 10px;
  margin-top: 14px;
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
