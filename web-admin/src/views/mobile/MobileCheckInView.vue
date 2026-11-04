<script setup lang="ts">
import { computed, onMounted, reactive, ref } from 'vue'
import { useRoute } from 'vue-router'
import { ElMessage } from 'element-plus'
import { checkIn, myReservations } from '@/api/student'
import type { MyReservation } from '@/types/api'
import { formatTimeRange } from '@/utils/display'
import { getErrorMessage } from '@/utils/http'

const route = useRoute()
const loading = ref(true)
const busy = ref(false)
const pending = ref<MyReservation[]>([])
const done = ref<{ room: string; time: string } | null>(null)
const form = reactive({
  reservationId: Number(route.query.id) || 0,
  checkinCode: ''
})

const selected = computed(() => pending.value.find((row) => row.reservationId === form.reservationId) ?? null)

function normalize(value: string | null | undefined): string {
  return value ? String(value).replace('T', ' ') : ''
}

function localNow(): string {
  const d = new Date()
  const pad = (n: number) => String(n).padStart(2, '0')
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}:${pad(d.getSeconds())}`
}

/** 窗口文案：同一天只显示一次日期，并给出"现在能不能签"的判断。 */
const windowText = computed(() => {
  const row = selected.value
  if (!row) {
    return { range: '', state: '', tone: '' }
  }
  const start = normalize(row.checkinWindow?.start)
  const end = normalize(row.checkinWindow?.end || row.expireAt)
  if (!start || !end) {
    return { range: '', state: '', tone: '' }
  }
  const sameDay = start.slice(0, 10) === end.slice(0, 10)
  const range = `${start.slice(5, 16)} 至 ${sameDay ? '' : end.slice(5, 10)}${end.slice(11, 16)}`
  const now = localNow()
  if (now < start) {
    return { range, state: '还没开放', tone: 'early' }
  }
  if (now > end) {
    return { range, state: '已过签到时间', tone: 'late' }
  }
  return { range, state: '现在可签到', tone: 'open' }
})

async function load(): Promise<void> {
  loading.value = true
  try {
    const page = await myReservations({ status: 0, page: 1, size: 20 })
    pending.value = page.records
    if (!form.reservationId && page.records.length > 0) {
      form.reservationId = page.records[0].reservationId
    }
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  } finally {
    loading.value = false
  }
}

async function submit(): Promise<void> {
  if (!form.reservationId || !form.checkinCode.trim()) {
    ElMessage.error('先选一条待签到的预约，再输入签到码')
    return
  }
  busy.value = true
  try {
    const result = await checkIn(form.reservationId, form.checkinCode.trim().toUpperCase())
    const room = selected.value?.roomName || ''
    const range = selected.value ? formatTimeRange(selected.value.startTime, selected.value.endTime) : ''
    done.value = { room, time: result.checkinTime }
    ElMessage.success(`签到成功：${room} ${range}`)
    form.checkinCode = ''
    await load()
  } catch (error) {
    // 窗口未到 / 已过期 / 码不对 / 状态不对，后端给的就是可行动的那句话，原样显示
    ElMessage.error(getErrorMessage(error))
  } finally {
    busy.value = false
  }
}

onMounted(load)
</script>

<template>
  <div class="m-narrow m-form">
    <div v-if="done" class="m-card m-done">
      <div class="m-card-title"><span>已签到</span></div>
      <div class="m-sub">{{ done.room || '本时段' }} · 签到时间 {{ done.time }}</div>
    </div>

    <div v-if="loading" class="skel m-skel" />

    <template v-else>
      <div v-if="pending.length === 0" class="m-empty">现在没有待签到的预约。</div>
      <div v-else class="m-card">
        <div class="m-field">
          <label for="c-res">选择预约</label>
          <select id="c-res" v-model.number="form.reservationId" class="m-input">
            <option v-for="row in pending" :key="row.reservationId" :value="row.reservationId">
              #{{ row.reservationId }} · {{ row.roomName }} {{ formatTimeRange(row.startTime, row.endTime) }}
            </option>
          </select>
        </div>
        <div v-if="windowText.range" class="m-sub m-window">
          签到窗口 {{ windowText.range }}
          <span class="m-state" :class="windowText.tone ? `is-${windowText.tone}` : ''">{{ windowText.state }}</span>
        </div>
        <div class="m-field" style="margin-top: 12px">
          <label for="c-code">签到码</label>
          <input
            id="c-code"
            v-model="form.checkinCode"
            class="m-input"
            maxlength="32"
            placeholder="预约成功后发给你的 16 位码"
            autocapitalize="characters"
            autocomplete="off"
            @keyup.enter="submit"
          />
        </div>
        <button class="m-btn m-wide" type="button" :disabled="busy" @click="submit">
          {{ busy ? '提交中' : '签到' }}
        </button>
      </div>

      <div v-if="pending.length > 0" class="m-card">
        <div class="m-card-title"><span>我的签到码</span></div>
        <div v-for="row in pending" :key="row.reservationId" class="m-row">
          <div>
            <div class="m-sub">#{{ row.reservationId }} {{ row.roomName }}</div>
            <div class="m-code">{{ row.checkinCode }}</div>
          </div>
          <button class="m-btn ghost" type="button" @click="form.checkinCode = row.checkinCode">填入</button>
        </div>
      </div>
    </template>
  </div>
</template>

<style scoped>
.m-wide {
  width: 100%;
  height: 42px;
}

.m-window {
  margin: -6px 0 10px;
}

.m-state {
  margin-left: 6px;
}

.m-state.is-open {
  color: #2f8f57;
}

.m-state.is-early {
  color: #b5811f;
}

.m-state.is-late {
  color: #c45050;
}

.m-code {
  color: var(--sf-text);
  font-family: ui-monospace, 'Cascadia Mono', Consolas, monospace;
  font-size: 15px;
  font-weight: 600;
  letter-spacing: 1px;
}

.m-done {
  border-left: 3px solid #2f8f57;
}
</style>
