<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import { ElMessage } from 'element-plus'
import { Refresh } from '@element-plus/icons-vue'
import NumberFlow from '@/components/NumberFlow.vue'
import TrendBars, { type TrendPoint } from '@/components/TrendBars.vue'
import UsageBar from '@/components/UsageBar.vue'
import { getStats } from '@/api/stats'
import { listRooms } from '@/api/rooms'
import type { Room, Stats } from '@/types/api'
import { addDays, todayString } from '@/utils/display'
import { getErrorMessage } from '@/utils/http'

const loading = ref(false)
const chartLoading = ref(false)
const date = ref(todayString())
const roomId = ref<number | undefined>()
const rooms = ref<Room[]>([])
const stats = ref<Stats | null>(null)
const trend = ref<TrendPoint[]>([])
const roomUsage = ref<{ roomId: number; name: string; used: number; total: number }[]>([])

const metrics = computed(() => [
  { label: '预约总量', value: stats.value?.reservationCount ?? 0 },
  { label: '待签到', value: stats.value?.pendingCount ?? 0 },
  { label: '已签到', value: stats.value?.checkedInCount ?? 0 },
  { label: '已取消', value: stats.value?.cancelledCount ?? 0 },
  { label: '超时取消', value: stats.value?.timeoutCount ?? 0 },
  { label: '违约记录', value: stats.value?.violationCount ?? 0 },
  { label: '时段总容量', value: stats.value?.capacity ?? 0 },
  { label: '签到率', value: stats.value?.checkinRate ?? 0, percent: true },
  { label: '取消率', value: stats.value?.cancelRate ?? 0, percent: true }
])

const composition = computed(() => {
  const total = stats.value?.reservationCount ?? 0
  const parts = [
    { key: 'c-checked', label: '已签到', value: stats.value?.checkedInCount ?? 0 },
    { key: 'c-pending', label: '待签到', value: stats.value?.pendingCount ?? 0 },
    { key: 'c-cancelled', label: '已取消', value: stats.value?.cancelledCount ?? 0 },
    { key: 'c-timeout', label: '超时取消', value: stats.value?.timeoutCount ?? 0 }
  ]
  return {
    total,
    parts: parts.map((part) => ({
      ...part,
      share: total === 0 ? 0 : (part.value / total) * 100
    }))
  }
})

const selectedRoomName = computed(
  () => rooms.value.find((room) => room.id === roomId.value)?.name ?? '全部自习室'
)

const loadedAt = ref('')
const metaLine = computed(() => (loadedAt.value ? `更新于 ${loadedAt.value}` : '加载中'))

const trendHasData = computed(() => trend.value.some((point) => point.value > 0))

async function loadRooms(): Promise<void> {
  try {
    rooms.value = await listRooms()
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  }
}

async function loadStats(): Promise<void> {
  loading.value = true
  try {
    stats.value = await getStats({
      date: date.value || undefined,
      roomId: roomId.value
    })
    loadedAt.value = new Date().toTimeString().slice(0, 8)
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  } finally {
    loading.value = false
  }
}

// 趋势与占用率都来自 /api/admin/stats，只是换了 date / roomId 参数：图上没有一个数字是编的。
async function loadCharts(): Promise<void> {
  chartLoading.value = true
  try {
    const days = Array.from({ length: 7 }, (_, offset) => addDays(date.value, offset - 6))
    const [trendRows, roomRows] = await Promise.all([
      Promise.all(days.map((day) => getStats({ date: day, roomId: roomId.value }))),
      Promise.all(rooms.value.map((room) => getStats({ date: date.value, roomId: room.id })))
    ])
    trend.value = trendRows.map((row, index) => ({
      label: days[index].slice(5),
      value: row.reservationCount,
      active: days[index] === date.value
    }))
    roomUsage.value = roomRows.map((row, index) => ({
      roomId: rooms.value[index].id,
      name: rooms.value[index].name,
      used: row.reservationCount,
      total: row.capacity
    }))
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  } finally {
    chartLoading.value = false
  }
}

async function refresh(): Promise<void> {
  await Promise.all([loadStats(), loadCharts()])
}

async function onFilterChange(): Promise<void> {
  await refresh()
}

onMounted(async () => {
  await loadRooms()
  await refresh()
})
</script>

<template>
  <div class="page">
    <el-card class="page-card" shadow="never">
      <div class="panel-head">
        <span class="panel-title">运营概览</span>
        <span class="panel-meta">{{ metaLine }}</span>
        <span class="head-spacer"></span>
        <el-date-picker
          v-model="date"
          type="date"
          value-format="YYYY-MM-DD"
          placeholder="选择日期"
          :clearable="false"
          style="width: 150px"
          @change="onFilterChange"
        />
        <el-select v-model="roomId" placeholder="全部自习室" clearable style="width: 180px" @change="onFilterChange">
          <el-option v-for="room in rooms" :key="room.id" :label="room.name" :value="room.id" />
        </el-select>
        <el-button :icon="Refresh" @click="refresh">刷新</el-button>
      </div>

      <div class="stat-strip">
        <div v-for="metric in metrics" :key="metric.label" class="stat-cell">
          <div class="stat-label">{{ metric.label }}</div>
          <div class="stat-value">
            <span v-if="loading" class="skel stat-skel"></span>
            <NumberFlow
              v-else
              :value="metric.value"
              :format="metric.percent ? (n) => `${n.toFixed(1)}%` : undefined"
            />
          </div>
        </div>
      </div>

      <div class="chart-panel">
        <div class="chart-title">
          当日预约状态构成
          <span class="chart-caption">{{ date }} · {{ selectedRoomName }}</span>
        </div>
        <div class="compose">
          <span
            v-for="part in composition.parts"
            :key="part.key"
            :class="part.key"
            :style="{ width: loading ? '0%' : `${part.share}%` }"
            :title="`${part.label} ${part.value} 笔`"
          ></span>
        </div>
        <div class="legend">
          <span v-for="part in composition.parts" :key="part.key" class="legend-item">
            <i :class="part.key"></i>{{ part.label }} {{ part.value }}
          </span>
          <span class="legend-item">合计 {{ composition.total }} 笔</span>
        </div>
      </div>

      <div class="chart-grid">
        <div class="chart-panel">
          <div class="chart-title">
            近 7 日预约量
            <span class="chart-caption">{{ selectedRoomName }}</span>
          </div>
          <div v-if="chartLoading" class="skel chart-skel"></div>
          <TrendBars v-else-if="trendHasData" :points="trend" />
          <div v-else class="note chart-empty">近 7 日没有预约记录。</div>
        </div>

        <div class="chart-panel">
          <div class="chart-title">
            各自习室当日占用
            <span class="chart-caption">预约笔数 / 时段总容量</span>
          </div>
          <div v-if="chartLoading" class="skel chart-skel"></div>
          <div v-else-if="roomUsage.length === 0" class="note chart-empty">还没有自习室。</div>
          <template v-else>
            <div v-for="room in roomUsage" :key="room.roomId" class="usage-row">
              <span class="usage-name" :class="{ 'is-selected': room.roomId === roomId }">{{ room.name }}</span>
              <UsageBar :used="room.used" :total="room.total" />
              <span class="usage-num">{{ room.used }} / {{ room.total }}</span>
            </div>
          </template>
        </div>
      </div>

      <div class="panel-foot note">
        签到率 = 已签到 /（已签到 + 超时取消），不含已取消与仍待签到的预约；取消率 = 主动取消 / 预约总量。
      </div>
    </el-card>
  </div>
</template>

<style scoped>
.stat-skel {
  display: inline-block;
  width: 46px;
  height: 18px;
  vertical-align: middle;
}

.chart-panel {
  padding: 16px;
}

.chart-skel {
  height: 128px;
}

.chart-empty {
  display: grid;
  place-items: center;
  height: 128px;
}

.is-selected {
  color: var(--sf-accent);
  font-weight: 600;
}
</style>
