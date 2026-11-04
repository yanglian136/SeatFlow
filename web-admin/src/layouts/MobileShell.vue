<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { ElMessage } from 'element-plus'
import { useAuthStore } from '@/stores/auth'
import { revokeSession } from '@/api/auth'
import { myProfile, unreadNotificationCount } from '@/api/student'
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
const title = computed(() => String(route.meta.title || '自习室预约'))
let timer = 0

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

onMounted(() => {
  void refreshUnread()
  void syncProfile()
  timer = window.setInterval(refreshUnread, 60000)
})

onBeforeUnmount(() => window.clearInterval(timer))

watch(
  () => route.fullPath,
  () => {
    void refreshUnread()
    void syncProfile()
  }
)
</script>

<template>
  <div class="m-canvas">
    <div class="m-shell">
      <header class="m-header">
        <button v-if="!route.meta.tabRoot" class="m-back" type="button" @click="router.back()">返回</button>
        <span class="m-title">{{ title }}</span>
        <button class="m-badge" type="button" @click="router.push('/m/notifications')">
          通知<i v-if="unread > 0">{{ unread }}</i>
        </button>
        <button class="m-badge" type="button" @click="signOut">退出</button>
      </header>

      <main class="m-main">
        <router-view />
      </main>

      <nav class="m-tabs">
        <button
          v-for="tab in tabs"
          :key="tab.path"
          class="m-tab"
          :class="{ 'is-active': route.path === tab.path }"
          type="button"
          @click="router.push(tab.path)"
        >
          <span>{{ tab.glyph }}</span>
          {{ tab.label }}
        </button>
      </nav>
    </div>
  </div>
</template>
