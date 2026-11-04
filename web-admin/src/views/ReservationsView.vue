<script setup lang="ts">
import { onMounted, reactive, ref } from 'vue'
import { ElMessage, ElMessageBox } from 'element-plus'
import { Refresh, Search } from '@element-plus/icons-vue'
import TimeAxisBar from '@/components/TimeAxisBar.vue'
import { listRooms } from '@/api/rooms'
import { listReservations, manualCheckIn } from '@/api/reservations'
import type { Reservation, Room } from '@/types/api'
import { RESERVATION_STATUS, formatTimeRange, rowStagger, splitDateTime, todayString } from '@/utils/display'
import { getErrorMessage } from '@/utils/http'

const rooms = ref<Room[]>([])
const reservations = ref<Reservation[]>([])
const total = ref(0)
const page = ref(1)
const size = ref(10)
const loading = ref(false)

const filters = reactive({
  roomId: undefined as number | undefined,
  date: todayString(),
  status: undefined as number | undefined,
  studentNo: ''
})

function statusMeta(status: number) {
  return RESERVATION_STATUS[status] || { label: `状态 ${status}`, tone: 'is-off' as const }
}

async function loadRooms(): Promise<void> {
  try {
    rooms.value = await listRooms()
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  }
}

async function load(): Promise<void> {
  loading.value = true
  try {
    const result = await listReservations({
      roomId: filters.roomId,
      date: filters.date || undefined,
      status: filters.status,
      studentNo: filters.studentNo.trim() || undefined,
      page: page.value,
      size: size.value
    })
    reservations.value = result.records
    total.value = result.total
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  } finally {
    loading.value = false
  }
}

function search(): void {
  page.value = 1
  load()
}

function reset(): void {
  filters.roomId = undefined
  filters.date = ''
  filters.status = undefined
  filters.studentNo = ''
  page.value = 1
  load()
}

function handleSizeChange(): void {
  page.value = 1
  load()
}

async function checkIn(row: Reservation): Promise<void> {
  const confirmed = await ElMessageBox.confirm(
    `确认核销 ${row.studentNo} 在「${row.roomName}」${row.slotDate} ${row.startTime}-${row.endTime} 的预约吗？`,
    '手动核销',
    { confirmButtonText: '确认核销', cancelButtonText: '取消', type: 'warning' }
  )
    .then(() => true)
    .catch(() => false)
  if (!confirmed) {
    return
  }
  try {
    await manualCheckIn(row.reservationId)
    ElMessage.success('预约已核销')
    await load()
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  }
}

onMounted(async () => {
  await loadRooms()
  await load()
})
</script>

<template>
  <div class="page">
    <el-card class="page-card" shadow="never">
      <div class="panel-head">
        <span class="panel-title">预约管理</span>
        <span class="panel-meta">共 {{ total }} 条</span>
        <span class="head-spacer"></span>
      </div>

      <div class="filter-bar">
        <el-select v-model="filters.roomId" placeholder="全部自习室" clearable style="width: 180px">
          <el-option v-for="room in rooms" :key="room.id" :label="room.name" :value="room.id" />
        </el-select>
        <el-date-picker
          v-model="filters.date"
          type="date"
          value-format="YYYY-MM-DD"
          placeholder="全部日期"
          clearable
          style="width: 150px"
        />
        <el-select v-model="filters.status" placeholder="全部状态" clearable style="width: 130px">
          <el-option label="待签到" :value="0" />
          <el-option label="已签到" :value="1" />
          <el-option label="已取消" :value="2" />
          <el-option label="超时取消" :value="3" />
        </el-select>
        <el-input
          v-model="filters.studentNo"
          placeholder="学号"
          clearable
          style="width: 160px"
          @keyup.enter="search"
        />
        <el-button type="primary" :icon="Search" @click="search">查询</el-button>
        <el-button :icon="Refresh" @click="reset">重置</el-button>
      </div>

      <el-table
        v-loading="loading"
        :data="reservations"
        row-key="reservationId"
        empty-text="暂无预约记录"
        :row-style="rowStagger"
      >
        <el-table-column prop="reservationId" label="预约 ID" width="90" align="right" class-name="num" />
        <el-table-column label="学生" min-width="150">
          <template #default="{ row }">
            <div class="primary-text">{{ row.studentNo }}</div>
            <div class="secondary-text">{{ row.nickname || '-' }}</div>
          </template>
        </el-table-column>
        <el-table-column prop="roomName" label="自习室" min-width="160" />
        <el-table-column label="时段" min-width="150">
          <template #default="{ row }">
            <div class="time-cell">
              <span class="t-time">{{ formatTimeRange(row.startTime, row.endTime) }}</span>
              <span class="t-date">{{ row.slotDate }}</span>
            </div>
          </template>
        </el-table-column>
        <el-table-column label="状态" width="110">
          <template #default="{ row }">
            <span class="status" :class="statusMeta(row.status).tone">
              <i></i>{{ statusMeta(row.status).label }}
            </span>
          </template>
        </el-table-column>
        <el-table-column label="签到截止" width="110">
          <template #default="{ row }">
            <div class="time-cell">
              <span class="t-time">{{ splitDateTime(row.expireAt).time }}</span>
              <span class="t-date">{{ splitDateTime(row.expireAt).date }}</span>
            </div>
          </template>
        </el-table-column>
        <el-table-column label="创建时间" width="110">
          <template #default="{ row }">
            <div class="time-cell">
              <span class="t-time">{{ splitDateTime(row.createdAt).time }}</span>
              <span class="t-date">{{ splitDateTime(row.createdAt).date }}</span>
            </div>
          </template>
        </el-table-column>
        <el-table-column label="操作" width="110" fixed="right">
          <template #default="{ row }">
            <el-button v-if="row.status === 0" link type="primary" @click="checkIn(row)">手动核销</el-button>
            <span v-else class="secondary-text">-</span>
          </template>
        </el-table-column>
      </el-table>
      <div class="table-footer">
        <el-pagination
          v-model:current-page="page"
          v-model:page-size="size"
          :total="total"
          :page-sizes="[10, 20, 50]"
          layout="total, sizes, prev, pager, next"
          @current-change="load"
          @size-change="handleSizeChange"
        />
      </div>
    </el-card>

    <el-card v-if="reservations.length" class="page-card" shadow="never">
      <div class="panel-head">
        <span class="panel-title">本页预约时间轴</span>
        <span class="panel-meta">
          本页 {{ reservations.length }} 条 / 共 {{ total }} 条 · 颜色为状态
        </span>
      </div>
      <div class="panel-body">
        <TimeAxisBar
          v-for="row in reservations"
          :key="row.reservationId"
          :label="`#${row.reservationId} ${row.studentNo} · ${row.roomName}`"
          :start="row.startTime"
          :end="row.endTime"
          :tone="statusMeta(row.status).tone"
        />
        <div class="axis-scale">
          <span v-for="mark in ['0', '6', '12', '18', '24']" :key="mark">{{ mark }}:00</span>
        </div>
      </div>
    </el-card>
  </div>
</template>

<style scoped>
.primary-text {
  color: var(--sf-text);
}

.secondary-text {
  color: var(--sf-faint);
  font-size: 12px;
}
</style>
