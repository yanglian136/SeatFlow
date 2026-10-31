<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import { ElMessage } from 'element-plus'
import { Refresh } from '@element-plus/icons-vue'
import { getStats } from '@/api/stats'
import { listRooms } from '@/api/rooms'
import type { Room, Stats } from '@/types/api'
import { formatPercent, todayString } from '@/utils/display'
import { getErrorMessage } from '@/utils/http'

const loading = ref(false)
const date = ref(todayString())
const roomId = ref<number | undefined>()
const rooms = ref<Room[]>([])
const stats = ref<Stats | null>(null)

const metrics = computed(() => [
  { label: '预约总量', value: stats.value?.reservationCount ?? 0, tone: 'blue' },
  { label: '待签到', value: stats.value?.pendingCount ?? 0, tone: 'amber' },
  { label: '已签到', value: stats.value?.checkedInCount ?? 0, tone: 'green' },
  { label: '已取消', value: stats.value?.cancelledCount ?? 0, tone: 'gray' },
  { label: '超时取消', value: stats.value?.timeoutCount ?? 0, tone: 'red' },
  { label: '违约记录', value: stats.value?.violationCount ?? 0, tone: 'purple' },
  { label: '时段总容量', value: stats.value?.capacity ?? 0, tone: 'cyan' }
])

const rateCards = computed(() => [
  { label: '签到率', value: formatPercent(stats.value?.checkinRate), hint: '已签到 /（已签到 + 超时取消）' },
  { label: '取消率', value: formatPercent(stats.value?.cancelRate), hint: '主动取消 / 预约总量' }
])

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
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  } finally {
    loading.value = false
  }
}

async function refresh(): Promise<void> {
  await loadStats()
}

onMounted(async () => {
  await loadRooms()
  await loadStats()
})
</script>

<template>
  <div v-loading="loading" class="page">
    <el-card class="page-card" shadow="never">
      <div class="page-toolbar">
        <div>
          <div class="panel-title">运营概览</div>
          <div class="panel-subtitle">统计截至查询时刻的实时数据，支持按日期和自习室筛选</div>
        </div>
        <div class="toolbar-spacer"></div>
        <el-date-picker
          v-model="date"
          type="date"
          value-format="YYYY-MM-DD"
          placeholder="选择日期"
          :clearable="false"
          style="width: 160px"
          @change="loadStats"
        />
        <el-select
          v-model="roomId"
          placeholder="全部自习室"
          clearable
          style="width: 190px"
          @change="loadStats"
        >
          <el-option v-for="room in rooms" :key="room.id" :label="room.name" :value="room.id" />
        </el-select>
        <el-button :icon="Refresh" @click="refresh">刷新</el-button>
      </div>
    </el-card>

    <el-row :gutter="16">
      <el-col v-for="metric in metrics" :key="metric.label" :xs="24" :sm="12" :lg="6" :xl="3">
        <el-card class="page-card metric-card" shadow="never">
          <div class="metric-label">{{ metric.label }}</div>
          <div class="metric-value" :class="`tone-${metric.tone}`">{{ metric.value }}</div>
        </el-card>
      </el-col>
    </el-row>

    <el-row :gutter="16">
      <el-col v-for="card in rateCards" :key="card.label" :xs="24" :md="12">
        <el-card class="page-card rate-card" shadow="never">
          <div>
            <div class="metric-label">{{ card.label }}</div>
            <div class="rate-value">{{ card.value }}</div>
          </div>
          <div class="metric-hint">{{ card.hint }}</div>
        </el-card>
      </el-col>
    </el-row>

    <el-alert
      title="统计口径"
      type="info"
      :closable="false"
      show-icon
    >
      签到率只统计已完成口径（已签到 + 超时取消），不含取消和仍待签到的预约；取消率为主动取消数 / 预约总量。
    </el-alert>
  </div>
</template>

<style scoped>
.metric-card {
  margin-bottom: 16px;
  padding: 4px;
}

.metric-label {
  color: #8a94a6;
  font-size: 13px;
}

.metric-value {
  margin-top: 12px;
  font-size: 32px;
  font-weight: 700;
  line-height: 1;
}

.tone-blue { color: #409eff; }
.tone-amber { color: #e6a23c; }
.tone-green { color: #38a169; }
.tone-gray { color: #8a94a6; }
.tone-red { color: #e05252; }
.tone-purple { color: #7c5cff; }
.tone-cyan { color: #17a2b8; }

.rate-card {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 18px;
  margin-bottom: 16px;
}

.rate-value {
  margin-top: 10px;
  color: #1f2d3d;
  font-size: 34px;
  font-weight: 700;
}

.metric-hint {
  max-width: 280px;
  color: #9aa5b5;
  font-size: 12px;
  line-height: 1.7;
  text-align: right;
}

@media (max-width: 720px) {
  .rate-card {
    align-items: flex-start;
    flex-direction: column;
  }

  .metric-hint {
    max-width: none;
    text-align: left;
  }
}
</style>
