<script setup lang="ts">
import { computed, nextTick, onBeforeUnmount, onMounted, ref, watch, type Component } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { ElMessage, ElMessageBox } from 'element-plus'
import {
  ArrowDown,
  Calendar,
  DataBoard,
  Document,
  Expand,
  Fold,
  Lock,
  OfficeBuilding,
  Setting,
  SwitchButton,
  Tickets,
  User
} from '@element-plus/icons-vue'
import { useAuthStore } from '@/stores/auth'
import { startWallClock } from '@/utils/visibility'
import { revokeSession } from '@/api/auth'

interface MenuItem {
  path: string
  label: string
  icon: Component
}

const route = useRoute()
const router = useRouter()
const auth = useAuthStore()
const collapsed = ref(window.innerWidth < 960)

function handleResize(): void {
  if (window.innerWidth < 960) {
    collapsed.value = true
  }
}

onMounted(() => window.addEventListener('resize', handleResize))
onBeforeUnmount(() => window.removeEventListener('resize', handleResize))

// 选中项的高亮条是一块跟着走的实体，而不是每项各自变色——移动本身就在说"你在这里"。
const menuWrap = ref<HTMLElement>()
const indicator = ref({ top: 0, height: 0, visible: false })

async function moveIndicator(): Promise<void> {
  await nextTick()
  const wrap = menuWrap.value
  const active = wrap?.querySelector<HTMLElement>('.el-menu-item.is-active')
  if (!wrap || !active) {
    indicator.value.visible = false
    return
  }
  indicator.value = { top: active.offsetTop, height: active.offsetHeight, visible: true }
}

watch(() => route.path, moveIndicator)
watch(collapsed, () => {
  window.setTimeout(moveIndicator, 210)
})
onMounted(moveIndicator)

const now = ref(new Date())
let stopClockTick: (() => void) | null = null

const clockText = computed(() => {
  const pad = (n: number) => String(n).padStart(2, '0')
  return `${pad(now.value.getHours())}:${pad(now.value.getMinutes())}:${pad(now.value.getSeconds())}`
})

const dateText = computed(() => {
  const pad = (n: number) => String(n).padStart(2, '0')
  const week = ['日', '一', '二', '三', '四', '五', '六'][now.value.getDay()]
  return `${now.value.getFullYear()}-${pad(now.value.getMonth() + 1)}-${pad(now.value.getDate())} 周${week}`
})

onMounted(() => {
  // The header clock shows the real time and calls no endpoint, so it is the exception to the
  // hidden-tab rule: an admin leaving this layout open as a duty board would otherwise see the clock
  // freeze and have to click back into the tab to trust it. While hidden it advances once a minute
  // instead of once a second (see startWallClock), and it re-syncs the moment the tab is shown.
  stopClockTick = startWallClock(() => {
    now.value = new Date()
  }, 1000)
})

onBeforeUnmount(() => stopClockTick?.())

const menuGroups: { label: string; items: MenuItem[] }[] = [
  {
    label: '运营',
    items: [
      { path: '/dashboard', label: '统计看板', icon: DataBoard },
      { path: '/rooms', label: '自习室管理', icon: OfficeBuilding },
      { path: '/slots', label: '时段管理', icon: Calendar },
      { path: '/reservations', label: '预约管理', icon: Tickets }
    ]
  },
  {
    label: '系统',
    items: [
      { path: '/users', label: '用户管理', icon: User },
      { path: '/config', label: '规则配置', icon: Setting },
      { path: '/logs', label: '操作日志', icon: Document }
    ]
  }
]

const pageTitle = computed(() => String(route.meta.title || '管理端'))
const displayName = computed(() => auth.user?.nickname || auth.user?.studentNo || '管理员')

async function handleCommand(command: string): Promise<void> {
  if (command === 'password') {
    await router.push('/change-password')
    return
  }
  if (command !== 'logout') {
    return
  }
  const confirmed = await ElMessageBox.confirm('确定退出当前管理员账号吗？', '退出登录', {
    confirmButtonText: '退出',
    cancelButtonText: '取消',
    type: 'warning'
  })
    .then(() => true)
    .catch(() => false)
  if (!confirmed) {
    return
  }
  let revoked = true
  try {
    await revokeSession()
  } catch {
    revoked = false
  }
  auth.logout()
  if (revoked) {
    ElMessage.success('已退出登录')
  } else {
    ElMessage.warning('本机已退出，但服务端未能撤销令牌，该令牌会在到期前继续有效')
  }
  await router.replace('/login')
}
</script>

<template>
  <el-container class="shell">
    <el-aside :width="collapsed ? '64px' : '196px'" class="sidebar">
      <div class="brand" :class="{ compact: collapsed }">
        <span class="brand-mark">SF</span>
        <span v-if="!collapsed" class="brand-name">SeatFlow</span>
      </div>

      <div class="menu-wrap" ref="menuWrap">
        <span
          v-show="indicator.visible"
          class="menu-indicator"
          :style="{ transform: `translateY(${indicator.top}px)`, height: `${indicator.height}px` }"
        ></span>
        <el-menu
          :default-active="route.path"
          :collapse="collapsed"
          :collapse-transition="false"
          router
          class="side-menu"
          background-color="transparent"
          text-color="#5c6673"
          active-text-color="#2f6db3"
        >
          <el-menu-item-group v-for="group in menuGroups" :key="group.label">
            <template #title>
              <span class="group-label">{{ group.label }}</span>
            </template>
            <el-menu-item v-for="item in group.items" :key="item.path" :index="item.path">
              <el-icon><component :is="item.icon" /></el-icon>
              <template #title>{{ item.label }}</template>
            </el-menu-item>
          </el-menu-item-group>
        </el-menu>
      </div>
    </el-aside>

    <el-container class="content-shell">
      <el-header class="topbar" height="52px">
        <div class="topbar-left">
          <button
            class="collapse-button"
            type="button"
            :title="collapsed ? '展开菜单' : '收起菜单'"
            @click="collapsed = !collapsed"
          >
            <el-icon><component :is="collapsed ? Expand : Fold" /></el-icon>
          </button>
          <span class="page-title">{{ pageTitle }}</span>
        </div>

        <div class="topbar-right">
          <div class="systime">
            <span class="systime-clock">{{ clockText }}</span>
            <span class="systime-date">{{ dateText }}</span>
          </div>

          <el-dropdown trigger="click" @command="handleCommand">
            <span class="account-trigger">
              <span class="account-name">{{ displayName }}</span>
              <el-icon class="account-caret"><ArrowDown /></el-icon>
            </span>
            <template #dropdown>
              <el-dropdown-menu>
                <el-dropdown-item disabled>
                  {{ auth.user?.studentNo }}
                </el-dropdown-item>
                <el-dropdown-item divided command="password">
                  <el-icon><Lock /></el-icon>
                  修改密码
                </el-dropdown-item>
                <el-dropdown-item command="logout">
                  <el-icon><SwitchButton /></el-icon>
                  退出登录
                </el-dropdown-item>
              </el-dropdown-menu>
            </template>
          </el-dropdown>
        </div>
      </el-header>

      <el-main class="main-area">
        <router-view v-slot="{ Component }">
          <transition name="page-fade" mode="out-in">
            <component :is="Component" />
          </transition>
        </router-view>
      </el-main>
    </el-container>
  </el-container>
</template>

<style scoped>
.shell {
  min-height: 100vh;
}

.sidebar {
  display: flex;
  flex-direction: column;
  background: #fff;
  border-right: 1px solid var(--sf-border);
  transition: width 0.16s ease;
  overflow: hidden;
}

.brand {
  display: flex;
  align-items: center;
  gap: 9px;
  height: 52px;
  padding: 0 14px;
  border-bottom: 1px solid var(--sf-border-soft);
}

.brand.compact {
  justify-content: center;
  padding: 0;
}

.brand-mark {
  display: grid;
  place-items: center;
  width: 24px;
  height: 24px;
  border-radius: 4px;
  background: #26303b;
  color: #fff;
  font-size: 11px;
  font-weight: 700;
  flex: none;
}

.brand-name {
  color: var(--sf-text);
  font-size: 14px;
  font-weight: 600;
}

.menu-wrap {
  position: relative;
  flex: 1;
  overflow: hidden;
}

.menu-indicator {
  position: absolute;
  left: 0;
  width: 2px;
  border-radius: 0 2px 2px 0;
  background: var(--sf-accent);
  pointer-events: none;
  transition: transform 0.26s var(--sf-ease), height 0.26s var(--sf-ease), opacity 0.18s ease;
}

.side-menu {
  border-right: none;
  padding: 6px 0;
}

.side-menu :deep(.el-menu-item) {
  height: 38px;
  margin: 1px 8px;
  border-radius: 4px;
  font-size: 13px;
  transition: background-color 0.18s ease, color 0.18s ease;
}

.side-menu :deep(.el-menu-item:hover) {
  background: #f3f5f8;
}

.side-menu :deep(.el-menu-item.is-active) {
  background: #eff5fb;
  font-weight: 600;
}

.side-menu :deep(.el-menu-item-group__title) {
  padding: 12px 16px 4px;
}

.group-label {
  color: #a3adb9;
  font-size: 11px;
  font-weight: 600;
  letter-spacing: 0.6px;
}

.topbar-right {
  display: flex;
  align-items: center;
  gap: 16px;
}

.systime {
  display: flex;
  align-items: baseline;
  gap: 8px;
}

.systime-clock {
  color: var(--sf-text);
  font-size: 13px;
  font-variant-numeric: tabular-nums;
  letter-spacing: 0.4px;
}

.systime-date {
  color: var(--sf-faint);
  font-size: 12px;
}

.content-shell {
  min-width: 0;
  background: transparent;
}

.topbar {
  display: flex;
  align-items: center;
  justify-content: space-between;
  padding: 0 16px;
  background: #fff;
  border-bottom: 1px solid var(--sf-border);
}

.topbar-left {
  display: flex;
  align-items: center;
  gap: 10px;
}

.collapse-button {
  display: grid;
  place-items: center;
  width: 26px;
  height: 26px;
  padding: 0;
  border: 1px solid transparent;
  border-radius: 4px;
  background: transparent;
  color: var(--sf-muted);
  cursor: pointer;
}

.collapse-button:hover {
  border-color: var(--sf-border);
  background: #f3f5f8;
  color: var(--sf-text);
}

.page-title {
  font-size: 14px;
  font-weight: 600;
  color: var(--sf-text);
}

.account-trigger {
  display: flex;
  align-items: center;
  gap: 4px;
  color: var(--sf-muted);
  font-size: 13px;
  cursor: pointer;
  outline: none;
}

.account-trigger:hover {
  color: var(--sf-text);
}

.account-name {
  max-width: 140px;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.account-caret {
  font-size: 12px;
}

.main-area {
  padding: 16px;
  background: var(--sf-bg);
}

.page-fade-enter-active,
.page-fade-leave-active {
  transition: opacity 0.16s ease, transform 0.16s var(--sf-ease);
}

.page-fade-enter-from,
.page-fade-leave-to {
  opacity: 0;
  transform: translateY(2px);
}

@media (max-width: 720px) {
  .main-area {
    padding: 12px;
  }

  .account-name,
  .systime-date {
    display: none;
  }
}
</style>
