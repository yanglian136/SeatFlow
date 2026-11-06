<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { ElMessage } from 'element-plus'
import { useAuthStore } from '@/stores/auth'
import { revokeSession } from '@/api/auth'
import { fetchPublicOverview } from '@/api/public'
import { myProfile, unreadNotificationCount } from '@/api/student'
import type { PublicOverview } from '@/types/api'
import { useIsWide } from '@/utils/viewport'
import { startVisibleInterval } from '@/utils/visibility'
import '@/styles/mobile.css'

const route = useRoute()
const router = useRouter()
const auth = useAuthStore()

const tabs = [
  { path: '/m', label: '自习室', glyph: '▦' },
  { path: '/m/reservations', label: '我的预约', glyph: '▤' },
  { path: '/m/waitlist', label: '候补', glyph: '⧗' },
  { path: '/m/me', label: '我的', glyph: '☺' }
]

const unread = ref(0)
const wide = useIsWide()
const overview = ref<PublicOverview | null>(null)
const title = computed(() => String(route.meta.title || '自习室预约'))
let stopPolling: (() => void) | null = null

/** 侧栏那块"今日余量"只在桌面显示，手机上不发这个请求 */
async function refreshOverview(): Promise<void> {
  if (!wide.value) {
    return
  }
  try {
    overview.value = await fetchPublicOverview()
  } catch {
    overview.value = null
  }
}

/** /m/rooms/103 这类子路由也让"自习室"保持选中 */
function isActive(path: string): boolean {
  if (route.path === path) {
    return true
  }
  return path === '/m' && route.path.startsWith('/m/rooms')
}

async function refreshUnread(): Promise<void> {
  if (!auth.isStudent) {
    unread.value = 0
    return
  }
  try {
    unread.value = await unreadNotificationCount()
  } catch {
    // 未读数只是角标，拿不到就安静地不显示，别打断主流程
    unread.value = 0
  }
}

async function syncProfile(): Promise<void> {
  if (!auth.isStudent || auth.mustChangePassword) {
    return
  }
  try {
    auth.setUser(await myProfile())
  } catch {
    /* 会话仍在，资料交给页面自己处理 */
  }
}

async function signOut(): Promise<void> {
  let revoked = true
  try {
    await revokeSession()
  } catch {
    revoked = false
  }
  auth.logout()
  if (!revoked) {
    ElMessage.warning('本机已退出，但服务端未能撤销令牌，该令牌会在到期前继续有效')
  }
  await router.replace('/m/login')
}

// Read together with BOARD_POLL_MS in views/mobile/MobileLoginView.vue (30 s), and checked against
// the server's snapshot window by scripts/check-board-cadence.sh. This one is the slower reader: a
// 35 s window folds nothing for a 60 s period, so an inner page pays one sweep per minute - the
// login page, where every visitor sits, is the one the shared snapshot is sized for.
const BOARD_POLL_MS = 60_000

onMounted(() => {
  void refreshUnread()
  void syncProfile()
  void refreshOverview()
  // Unread count and the board sweep every room's today slots; a hidden tab should not pay for it.
  stopPolling = startVisibleInterval(() => {
    void refreshUnread()
    void refreshOverview()
  }, BOARD_POLL_MS)
})

onBeforeUnmount(() => stopPolling?.())

watch(
  () => route.fullPath,
  () => {
    void refreshUnread()
    void syncProfile()
  }
)

watch(wide, (value) => {
  if (value && !overview.value) {
    void refreshOverview()
  }
})
</script>

<template>
  <div class="m-canvas">
    <div class="m-shell">
      <aside class="m-side">
        <div class="m-side-brand">
          <span class="brand-mark">SF</span>
          <div>
            <b>SeatFlow</b>
            <span>自习室预约</span>
          </div>
        </div>

        <nav class="m-side-nav">
          <button
            v-for="tab in tabs"
            :key="tab.path"
            class="m-side-link"
            :class="{ 'is-active': isActive(tab.path) }"
            type="button"
            @click="router.push(tab.path)"
          >
            <span>{{ tab.glyph }}</span>{{ tab.label }}
          </button>
          <button
            class="m-side-link"
            :class="{ 'is-active': route.path === '/m/notifications' }"
            type="button"
            @click="router.push('/m/notifications')"
          >
            <span>◔</span>通知
            <i v-if="unread > 0" class="m-side-badge">{{ unread }}</i>
          </button>
        </nav>

        <button v-if="overview" class="m-side-stat" type="button" @click="router.push('/m')">
          <span>今日余量</span>
          <b>可约 {{ overview.bookableSlots }} / {{ overview.totalSlots }} 个时段</b>
          <span>{{ overview.bookableSeats }} 个座位 · {{ overview.date }}</span>
        </button>

      </aside>

      <div class="m-col">
        <header class="m-header">
          <button v-if="!route.meta.tabRoot" class="m-back" type="button" @click="router.back()">返回</button>
          <span class="m-title">{{ title }}</span>
          <button class="m-badge" type="button" @click="router.push('/m/notifications')">
            通知<i v-if="unread > 0">{{ unread }}</i>
          </button>
          <button class="m-badge" type="button" @click="signOut">退出</button>
          <!-- 桌面端与管理端同一个位置：右上角账号 + 退出登录 -->
          <span v-if="auth.user" class="m-head-user">{{ auth.user.nickname || auth.user.studentNo }}</span>
          <button class="m-head-out" type="button" @click="signOut">退出登录</button>
        </header>

        <main class="m-main">
          <router-view />
        </main>

        <nav class="m-tabs">
          <button
            v-for="tab in tabs"
            :key="tab.path"
            class="m-tab"
            :class="{ 'is-active': isActive(tab.path) }"
            type="button"
            @click="router.push(tab.path)"
          >
            <span>{{ tab.glyph }}</span>
            {{ tab.label }}
          </button>
        </nav>
      </div>
    </div>
  </div>
</template>
