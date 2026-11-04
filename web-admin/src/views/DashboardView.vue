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
  { label: '预约总量', value: stats.value?.reservationCount ?? 0 },
  { label: '待签到', value: stats.value?.pendingCount ?? 0 },
  { label: '已签到', value: stats.value?.checkedInCount ?? 0 },
  { label: '已取消', value: stats.value?.cancelledCount ?? 0 },
  { label: '超时取消', value: stats.value?.timeoutCount ?? 0 },
  { label: '违约记录', value: stats.value?.violationCount ?? 0 },
  { label: '时段总容量', value: stats.value?.capacity ?? 0 },
  { label: '签到率', value: formatPercent(stats.value?.checkinRate) },
  { label: '取消率', value: formatPercent(stats.value?.cancelRate) }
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
      <div class="panel-head">
        <span class="panel-title">运营概览</span>
        <span class="head-spacer"></span>
        <el-date-picker
          v-model="date"
          type="date"
          value-format="YYYY-MM-DD"
          placeholder="选择日期"
          :clearable="false"
          style="width: 150px"
          @change="loadStats"
        />
        <el-select
          v-model="roomId"
          placeholder="全部自习室"
          clearable
          style="width: 180px"
          @change="loadStats"
        >
          <el-option v-for="room in rooms" :key="room.id" :label="room.name" :value="room.id" />
        </el-select>
        <el-button :icon="Refresh" @click="refresh">刷新</el-button>
      </div>

      <div class="stat-strip">
        <div v-for="metric in metrics" :key="metric.label" class="stat-cell">
          <div class="stat-label">{{ metric.label }}</div>
          <div class="stat-value">{{ metric.value }}</div>
        </div>
      </div>

      <div class="panel-foot note">
        签到率 = 已签到 /（已签到 + 超时取消），不含已取消与仍待签到的预约；取消率 = 主动取消 / 预约总量。
      </div>
    </el-card>
  </div>
</template>
