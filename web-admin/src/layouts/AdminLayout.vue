<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref, type Component } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { ElMessage, ElMessageBox } from 'element-plus'
import {
  ArrowDown,
  ArrowRight,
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

const menuItems: MenuItem[] = [
  { path: '/dashboard', label: '统计看板', icon: DataBoard },
  { path: '/rooms', label: '自习室管理', icon: OfficeBuilding },
  { path: '/slots', label: '时段管理', icon: Calendar },
  { path: '/reservations', label: '预约管理', icon: Tickets },
  { path: '/users', label: '用户管理', icon: User },
  { path: '/config', label: '规则配置', icon: Setting },
  { path: '/logs', label: '操作日志', icon: Document }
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
    <el-aside :width="collapsed ? '76px' : '220px'" class="sidebar">
      <div class="brand" :class="{ compact: collapsed }">
        <div class="brand-mark">SF</div>
        <div v-if="!collapsed" class="brand-text">
          <div class="brand-name">SeatFlow</div>
          <div class="brand-sub">自习室管理端</div>
        </div>
      </div>

      <el-menu
        :default-active="route.path"
        :collapse="collapsed"
        :collapse-transition="false"
        router
        class="side-menu"
        background-color="transparent"
        text-color="#b8c4d4"
        active-text-color="#ffffff"
      >
        <el-menu-item v-for="item in menuItems" :key="item.path" :index="item.path">
          <el-icon><component :is="item.icon" /></el-icon>
          <template #title>{{ item.label }}</template>
        </el-menu-item>
      </el-menu>

      <div class="sidebar-footer">
        <button class="collapse-button" type="button" @click="collapsed = !collapsed">
          <el-icon><component :is="collapsed ? Expand : Fold" /></el-icon>
          <span v-if="!collapsed">收起菜单</span>
        </button>
        <div v-if="!collapsed" class="version">Vue 3 · Element Plus</div>
      </div>
    </el-aside>

    <el-container class="content-shell">
      <el-header class="topbar">
        <div class="breadcrumb">
          <span class="breadcrumb-root">SeatFlow</span>
          <el-icon class="breadcrumb-separator"><ArrowRight /></el-icon>
          <span>{{ pageTitle }}</span>
        </div>

        <div class="account">
          <el-tag effect="plain" type="info" round>管理员</el-tag>
          <el-dropdown trigger="click" @command="handleCommand">
            <span class="account-trigger">
              <span class="avatar">{{ displayName.slice(0, 1).toUpperCase() }}</span>
              <span class="account-name">{{ displayName }}</span>
              <el-icon><ArrowDown /></el-icon>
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
  background: linear-gradient(180deg, #1f2d3d 0%, #172331 100%);
  color: #fff;
  transition: width 0.2s ease;
  overflow: hidden;
}

.brand {
  display: flex;
  align-items: center;
  gap: 12px;
  height: 72px;
  padding: 0 20px;
  border-bottom: 1px solid rgba(255, 255, 255, 0.06);
}

.brand.compact {
  justify-content: center;
  padding: 0;
}

.brand-mark {
  display: grid;
  place-items: center;
  width: 38px;
  height: 38px;
  border-radius: 12px;
  background: linear-gradient(135deg, #409eff, #7c5cff);
  color: #fff;
  font-size: 15px;
  font-weight: 700;
  letter-spacing: 0.5px;
  box-shadow: 0 8px 18px rgba(64, 158, 255, 0.32);
  flex: none;
}

.brand-name {
  font-size: 18px;
  font-weight: 700;
  letter-spacing: 0.4px;
}

.brand-sub {
  margin-top: 2px;
  color: #8fa0b5;
  font-size: 12px;
}

.side-menu {
  flex: 1;
  border-right: none;
  padding: 12px 8px;
}

.side-menu :deep(.el-menu-item) {
  height: 46px;
  margin: 4px 0;
  border-radius: 10px;
}

.side-menu :deep(.el-menu-item:hover) {
  background: rgba(255, 255, 255, 0.08);
}

.side-menu :deep(.el-menu-item.is-active) {
  background: linear-gradient(90deg, rgba(64, 158, 255, 0.9), rgba(64, 158, 255, 0.62));
  box-shadow: 0 6px 16px rgba(64, 158, 255, 0.22);
}

.sidebar-footer {
  padding: 12px 16px 18px;
}

.collapse-button {
  display: flex;
  align-items: center;
  justify-content: center;
  gap: 8px;
  width: 100%;
  padding: 9px 10px;
  border: 1px solid rgba(255, 255, 255, 0.1);
  border-radius: 9px;
  background: rgba(255, 255, 255, 0.04);
  color: #b8c4d4;
  font-size: 12px;
  cursor: pointer;
}

.collapse-button:hover {
  color: #fff;
  background: rgba(255, 255, 255, 0.09);
}

.version {
  margin-top: 12px;
  color: #61748c;
  font-size: 11px;
  text-align: center;
}

.content-shell {
  min-width: 0;
  background: transparent;
}

.topbar {
  display: flex;
  align-items: center;
  justify-content: space-between;
  height: 64px;
  padding: 0 28px;
  background: rgba(255, 255, 255, 0.88);
  border-bottom: 1px solid #e8edf3;
  backdrop-filter: blur(14px);
}

.breadcrumb {
  display: flex;
  align-items: center;
  gap: 8px;
  color: #1f2d3d;
  font-size: 14px;
  font-weight: 600;
}

.breadcrumb-root {
  color: #8a94a6;
  font-weight: 500;
}

.breadcrumb-separator {
  color: #c0c8d4;
  font-size: 12px;
}

.account {
  display: flex;
  align-items: center;
  gap: 14px;
}

.account-trigger {
  display: flex;
  align-items: center;
  gap: 8px;
  color: #1f2d3d;
  font-size: 13px;
  cursor: pointer;
  outline: none;
}

.avatar {
  display: grid;
  place-items: center;
  width: 30px;
  height: 30px;
  border-radius: 50%;
  background: #eaf3ff;
  color: #409eff;
  font-size: 13px;
  font-weight: 700;
}

.account-name {
  max-width: 140px;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.main-area {
  padding: 24px 28px 32px;
}

.page-fade-enter-active,
.page-fade-leave-active {
  transition: opacity 0.16s ease, transform 0.16s ease;
}

.page-fade-enter-from,
.page-fade-leave-to {
  opacity: 0;
  transform: translateY(4px);
}

@media (max-width: 720px) {
  .topbar {
    padding: 0 16px;
  }

  .main-area {
    padding: 16px;
  }

  .account-name,
  .breadcrumb-root,
  .breadcrumb-separator {
    display: none;
  }
}
</style>
