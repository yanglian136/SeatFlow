<script setup lang="ts">
import { onMounted, ref } from 'vue'
import { ElMessage, ElMessageBox } from 'element-plus'
import { confirmWaitlist, leaveWaitlist, myWaitlist } from '@/api/student'
import type { WaitlistItem } from '@/types/api'
import { formatTimeRange } from '@/utils/display'
import { getErrorMessage } from '@/utils/http'

const loading = ref(true)
const rows = ref<WaitlistItem[]>([])

const tone: Record<number, string> = { 0: 'is-warn', 1: 'is-live', 2: 'is-ok', 3: 'is-off' }

async function load(): Promise<void> {
  loading.value = true
  try {
    rows.value = await myWaitlist()
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  } finally {
    loading.value = false
  }
}

async function confirm(row: WaitlistItem): Promise<void> {
  try {
    const result = await confirmWaitlist(row.id)
    ElMessage.success(`已转正：${result.roomName} ${formatTimeRange(result.startTime, result.endTime)}`)
    await load()
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  }
}

async function leave(row: WaitlistItem): Promise<void> {
  const ok = await ElMessageBox.confirm(`退出 ${row.roomName} ${formatTimeRange(row.startTime, row.endTime)} 的候补队列？`, '退出候补', {
    confirmButtonText: '退出',
    cancelButtonText: '取消',
    type: 'warning'
  })
    .then(() => true)
    .catch(() => false)
  if (!ok) {
    return
  }
  try {
    await leaveWaitlist(row.id)
    ElMessage.success('已退出候补')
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
      <div v-if="rows.length === 0" class="m-empty">没有排队中的候补。</div>
      <div v-for="row in rows" :key="row.id" class="m-card">
        <div class="m-card-title">
          <span>{{ row.roomName }}</span>
          <span class="status" :class="tone[row.status] ?? 'is-off'"><i></i>{{ row.statusText }}</span>
        </div>
        <div class="m-sub">{{ row.slotDate }} {{ formatTimeRange(row.startTime, row.endTime) }}</div>
        <div class="m-row">
          <span class="m-sub">
            <template v-if="row.status === 1">请在 {{ row.notifyExpireAt }} 前确认</template>
            <template v-else-if="row.position !== null">前面还有 {{ row.position - 1 }} 人</template>
            <template v-else>加入于 {{ row.joinedAt }}</template>
          </span>
          <div class="m-acts">
            <button v-if="row.status === 1" class="m-btn" type="button" @click="confirm(row)">确认转正</button>
            <button v-if="row.status === 0 || row.status === 1" class="m-btn ghost" type="button" @click="leave(row)">
              退出
            </button>
          </div>
        </div>
      </div>
      <p class="m-sub m-note">位次按加入顺序算，与后端取队首的规则一致；已确认或过期的记录不再显示位次。</p>
    </template>
  </div>
</template>

<style scoped>
.m-acts {
  display: flex;
  gap: 8px;
}

.m-note {
  margin-top: 12px;
  text-align: center;
}
</style>
