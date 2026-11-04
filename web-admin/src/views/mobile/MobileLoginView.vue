<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, reactive, ref } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { ElMessage } from 'element-plus'
import { useAuthStore } from '@/stores/auth'
import { studentLogin, studentRegister } from '@/api/student'
import { fetchPublicOverview } from '@/api/public'
import { getErrorMessage } from '@/utils/http'
import { SLOT_STATUS } from '@/utils/display'
import type { PublicOverview, PublicRoomOverview, Slot } from '@/types/api'
import NumberFlow from '@/components/NumberFlow.vue'
import '@/styles/mobile.css'

const route = useRoute()
const router = useRouter()
const auth = useAuthStore()

const mode = ref<'login' | 'register'>('login')
const busy = ref(false)
const form = reactive({ studentNo: '', password: '', nickname: '' })

const overview = ref<PublicOverview | null>(null)
const overviewFailed = ref(false)
const clock = ref('')
const nowPct = ref(0)
const updatedAt = ref('')

const WEEKDAYS = ['周日', '周一', '周二', '周三', '周四', '周五', '周六']

const dateText = computed(() => {
  if (!overview.value) {
    return ''
  }
  const [y, m, d] = overview.value.date.split('-').map(Number)
  return `${overview.value.date} ${WEEKDAYS[new Date(y, (m || 1) - 1, d || 1).getDay()]}`
})

const stats = computed(() => ({
  bookableSlots: overview.value?.bookableSlots ?? 0,
  totalSlots: overview.value?.totalSlots ?? 0,
  bookableSeats: overview.value?.bookableSeats ?? 0
}))

const rooms = computed<PublicRoomOverview[]>(() =>
  (overview.value?.rooms ?? []).filter((room) => room.slots.length > 0)
)

/** 单间房"现在能坐"的座位数，口径与顶部一致：只算可约时段 */
function roomSeats(room: PublicRoomOverview): number {
  return room.slots.reduce((sum, slot) => (slot.bookable ? sum + slot.remaining : sum), 0)
}

/** 现在能约的最早一场；同一时刻有多个房间可约就合并成一句 */
const nextSlot = computed(() => {
  const open = rooms.value.flatMap((room) => room.slots.filter((slot) => slot.bookable))
  if (open.length === 0) {
    return null
  }
  const earliest = open.reduce((a, b) => (a.startTime <= b.startTime ? a : b))
  const same = open.filter((slot) => slot.startTime === earliest.startTime)
  return {
    start: earliest.startTime,
    end: earliest.endTime,
    roomCount: same.length,
    seats: same.reduce((sum, slot) => sum + slot.remaining, 0)
  }
})

const pad = (n: number) => String(n).padStart(2, '0')

function tick(): void {
  const d = new Date()
  clock.value = `${pad(d.getHours())}:${pad(d.getMinutes())}:${pad(d.getSeconds())}`
  nowPct.value = ((d.getHours() * 3600 + d.getMinutes() * 60 + d.getSeconds()) / 86400) * 100
}

function minutesOf(value: string): number {
  const [h, m] = value.split(':')
  return (Number(h) || 0) * 60 + (Number(m) || 0)
}

function slotStyle(slot: Slot, index: number): Record<string, string> {
  const start = minutesOf(slot.startTime)
  const end = minutesOf(slot.endTime)
  const width = Math.max(((end - start) / 1440) * 100, 0.4)
  return {
    left: `${(start / 1440) * 100}%`,
    width: `calc(${width}% - 2px)`,
    animationDelay: `${Math.min(index, 12) * 24}ms`
  }
}

function tone(slot: Slot): string {
  if (slot.remaining <= 0 || slot.status === 'FULL') {
    return 'is-full'
  }
  return slot.bookable ? 'is-open' : 'is-off'
}

function slotTitle(slot: Slot): string {
  const label = SLOT_STATUS[slot.status]?.label ?? slot.status
  return `${slot.startTime}-${slot.endTime} ${label}，余 ${slot.remaining}/${slot.capacity}`
}

async function loadOverview(): Promise<void> {
  try {
    overview.value = await fetchPublicOverview()
    overviewFailed.value = false
    const d = new Date()
    updatedAt.value = `${pad(d.getHours())}:${pad(d.getMinutes())}`
  } catch {
    overviewFailed.value = overview.value === null
  }
}

function target(): string {
  return typeof route.query.redirect === 'string' && route.query.redirect.startsWith('/m')
    ? route.query.redirect
    : '/m'
}

async function submit(): Promise<void> {
  const studentNo = form.studentNo.trim()
  if (!studentNo || !form.password) {
    ElMessage.error('学号和密码都要填')
    return
  }
  busy.value = true
  try {
    if (mode.value === 'register') {
      await studentRegister({
        studentNo,
        password: form.password,
        nickname: form.nickname.trim() || studentNo
      })
      ElMessage.success('注册成功，正在登录')
    }
    const result = await studentLogin({ studentNo, password: form.password })
    auth.setLogin(result)
    if (result.user.passwordChangeRequired) {
      await router.replace('/m/password')
      return
    }
    await router.replace(target())
  } catch (error) {
    ElMessage.error(getErrorMessage(error))
  } finally {
    busy.value = false
  }
}

let clockTimer = 0
let refreshTimer = 0

onMounted(() => {
  tick()
  void loadOverview()
  clockTimer = window.setInterval(tick, 1000)
  refreshTimer = window.setInterval(loadOverview, 30000)
})

onBeforeUnmount(() => {
  window.clearInterval(clockTimer)
  window.clearInterval(refreshTimer)
})
</script>

<template>
  <div class="gate">
    <div class="gate-sheet">
      <section class="gate-live">
        <header class="gate-live-head">
          <span class="gate-live-title">今日余量</span>
          <span class="gate-live-updated">{{ updatedAt ? `更新于 ${updatedAt}` : '读取中' }}</span>
        </header>

        <div class="gate-clock">
          <span class="gate-clock-time">{{ clock }}</span>
          <span class="gate-clock-date">{{ dateText || '—' }}</span>
        </div>

        <div class="gate-stats">
          <div class="gate-stat">
            <span class="gate-stat-label">可约</span>
            <span class="gate-stat-num">
              <NumberFlow :value="stats.bookableSlots" /><em>/ {{ stats.totalSlots }}</em>
            </span>
            <span class="gate-stat-label">个时段</span>
          </div>
          <div class="gate-stat">
            <span class="gate-stat-label">可约</span>
            <span class="gate-stat-num"><NumberFlow :value="stats.bookableSeats" /></span>
            <span class="gate-stat-label">个座位</span>
          </div>
        </div>

        <div class="gate-board">
          <div v-if="nextSlot" class="gate-next">
            下一场 <b>{{ nextSlot.start }}–{{ nextSlot.end }}</b> · {{ nextSlot.roomCount }} 个房间可约
          </div>
          <div v-else class="gate-next is-none">今天已无可约时段</div>

          <div v-for="room in rooms" :key="room.roomId" class="gate-room">
            <div class="gate-room-head">
              <span class="gate-room-name">{{ room.name }}<em>余 {{ roomSeats(room) }} 座</em></span>
              <span class="gate-room-hours">{{ room.openTime.slice(0, 5) }}–{{ room.closeTime.slice(0, 5) }}</span>
            </div>
            <div class="gate-axis">
              <i
                v-for="(slot, index) in room.slots"
                :key="slot.slotId"
                class="gate-slot"
                :class="tone(slot)"
                :style="slotStyle(slot, index)"
                :title="slotTitle(slot)"
              />
              <span class="gate-now" :style="{ left: `${nowPct}%` }" />
            </div>
          </div>
          <div v-if="rooms.length === 0" class="gate-empty">
            {{ overviewFailed ? '暂时读不到今日余量' : '今日暂无时段' }}
          </div>
          <div class="gate-scale">
            <span>00:00</span><span>06:00</span><span>12:00</span><span>18:00</span><span>24:00</span>
          </div>
        </div>

        <footer class="gate-live-foot">余量每 30 秒刷新</footer>
      </section>

      <section class="gate-form">
        <div class="m-brand gate-brand">
          <span class="brand-mark">SF</span>
          <div>
            <h1>SeatFlow</h1>
            <p>自习室预约 · 学生端</p>
          </div>
        </div>

        <div class="m-seg gate-mode">
          <button :class="{ 'is-on': mode === 'login' }" type="button" @click="mode = 'login'">登录</button>
          <button :class="{ 'is-on': mode === 'register' }" type="button" @click="mode = 'register'">注册</button>
        </div>

        <div class="m-field">
          <label for="m-no">学号</label>
          <input
            id="m-no"
            v-model="form.studentNo"
            class="m-input"
            autocomplete="username"
            placeholder="请输入学号"
            @keyup.enter="submit"
          />
        </div>
        <div class="m-field">
          <label for="m-pw">密码</label>
          <input
            id="m-pw"
            v-model="form.password"
            class="m-input"
            type="password"
            autocomplete="current-password"
            placeholder="8-64 位"
            @keyup.enter="submit"
          />
        </div>
        <div v-if="mode === 'register'" class="m-field">
          <label for="m-nick">昵称（选填）</label>
          <input id="m-nick" v-model="form.nickname" class="m-input" placeholder="不填则用学号" @keyup.enter="submit" />
        </div>

        <button class="m-btn gate-submit" type="button" :disabled="busy" @click="submit">
          {{ busy ? '处理中' : mode === 'login' ? '登录' : '注册并登录' }}
        </button>
        <p v-if="mode === 'register'" class="m-sub gate-tip">注册按 IP 限流 3 次/小时。</p>

        <a class="gate-admin" href="/login">管理员入口</a>
      </section>
    </div>
  </div>
</template>

<style scoped>
.gate {
  display: flex;
  align-items: center;
  justify-content: center;
  min-height: 100vh;
  padding: 40px 24px;
  background: #e9edf1;
}

.gate-sheet {
  display: grid;
  grid-template-columns: minmax(0, 1fr) 392px;
  width: min(1060px, 100%);
  min-height: 500px;
  background: #fff;
  border: 1px solid var(--sf-border);
  border-radius: 8px;
  overflow: hidden;
}

.gate-live {
  display: flex;
  flex-direction: column;
  gap: 20px;
  padding: 30px 34px;
  background: #fafbfc;
  border-right: 1px solid var(--sf-border);
}

.gate-live-head {
  display: flex;
  align-items: baseline;
  justify-content: space-between;
}

.gate-live-title {
  font-size: 13px;
  font-weight: 600;
}

.gate-live-updated {
  color: var(--sf-faint);
  font-size: 11px;
  font-variant-numeric: tabular-nums;
}

.gate-clock {
  display: flex;
  align-items: baseline;
  gap: 12px;
}

.gate-clock-time {
  font-size: 40px;
  font-weight: 600;
  letter-spacing: -1px;
  font-variant-numeric: tabular-nums;
  line-height: 1.1;
}

.gate-clock-date {
  color: var(--sf-muted);
  font-size: 13px;
}

.gate-stats {
  display: flex;
  gap: 36px;
  padding: 12px 0;
  border-top: 1px solid var(--sf-border-soft);
  border-bottom: 1px solid var(--sf-border-soft);
}

.gate-stat {
  display: flex;
  align-items: baseline;
  gap: 6px;
}

.gate-stat-num {
  font-size: 20px;
  font-weight: 600;
  font-variant-numeric: tabular-nums;
}

.gate-stat-num em {
  margin-left: 3px;
  color: var(--sf-faint);
  font-size: 12px;
  font-style: normal;
  font-weight: 400;
}

.gate-stat-label {
  color: var(--sf-muted);
  font-size: 12px;
}

.gate-board {
  display: flex;
  flex: 1;
  flex-direction: column;
  gap: 14px;
}

.gate-next {
  color: var(--sf-muted);
  font-size: 12px;
}

.gate-next b {
  color: var(--sf-text);
  font-weight: 600;
  font-variant-numeric: tabular-nums;
}

.gate-next.is-none {
  color: var(--sf-faint);
}

.gate-room {
  display: flex;
  flex-direction: column;
  gap: 6px;
}

.gate-room-head {
  display: flex;
  align-items: baseline;
  justify-content: space-between;
  gap: 10px;
}

.gate-room-name {
  overflow: hidden;
  font-size: 13px;
  font-weight: 600;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.gate-room-name em {
  margin-left: 8px;
  color: var(--sf-muted);
  font-size: 11px;
  font-style: normal;
  font-weight: 400;
  font-variant-numeric: tabular-nums;
}

.gate-room-hours {
  color: var(--sf-faint);
  font-size: 11px;
  font-variant-numeric: tabular-nums;
  white-space: nowrap;
}

/* 24 小时轴：每 6 小时一条竖线，时段按真实起止时间定位 */
.gate-axis {
  position: relative;
  height: 10px;
  border-radius: 2px;
  background-color: #eef1f4;
  background-image: linear-gradient(to right, #e2e7ec 1px, transparent 1px);
  background-size: 25% 100%;
}

.gate-slot {
  position: absolute;
  top: 1px;
  bottom: 1px;
  border-radius: 2px;
  background: #c8d2dd;
  transform-origin: left center;
  animation: gate-bar-grow 0.5s var(--sf-ease) backwards;
}

.gate-slot.is-open {
  background: var(--sf-accent);
}

.gate-slot.is-full {
  background: #c45050;
}

.gate-slot.is-off {
  background: #c8d2dd;
}

.gate-now {
  position: absolute;
  top: -4px;
  bottom: -4px;
  width: 1px;
  background: #26303b;
  transition: left 0.9s linear;
}

.gate-now::after {
  position: absolute;
  top: -2px;
  left: -2px;
  width: 5px;
  height: 5px;
  border-radius: 50%;
  background: #26303b;
  content: '';
}

.gate-scale {
  display: flex;
  justify-content: space-between;
  color: var(--sf-faint);
  font-size: 10px;
  font-variant-numeric: tabular-nums;
}

.gate-empty {
  padding: 26px 0;
  color: var(--sf-faint);
  font-size: 12px;
  text-align: center;
}

.gate-live-foot {
  color: var(--sf-faint);
  font-size: 11px;
}

.gate-form {
  display: flex;
  flex-direction: column;
  justify-content: center;
  gap: 16px;
  padding: 40px;
}

.gate-brand {
  margin-bottom: 6px;
}

.gate-brand h1 {
  font-size: 18px;
}

.gate-mode {
  margin-bottom: 2px;
}

.gate-submit {
  width: 100%;
  height: 44px;
  margin-top: 4px;
  font-size: 14px;
}

.gate-tip {
  margin: -4px 0 0;
}

.gate-admin {
  margin-top: 6px;
  color: var(--sf-muted);
  font-size: 12px;
  text-align: center;
  text-decoration: none;
}

@keyframes gate-bar-grow {
  from {
    transform: scaleX(0);
  }
  to {
    transform: scaleX(1);
  }
}

@media (max-width: 1000px) {
  .gate {
    align-items: flex-start;
    padding: 28px 16px;
  }

  .gate-sheet {
    grid-template-columns: minmax(0, 1fr);
    width: min(430px, 100%);
    min-height: 0;
  }

  .gate-live {
    display: none;
  }

  .gate-form {
    padding: 28px 22px 32px;
  }
}

@media (max-height: 700px) {
  .gate {
    align-items: flex-start;
  }
}

@media (prefers-reduced-motion: reduce) {
  .gate-slot {
    animation: none;
  }

  .gate-now {
    transition: none;
  }
}
</style>
