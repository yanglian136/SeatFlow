import { createRouter, createWebHistory, type RouteRecordRaw } from 'vue-router'
import AdminLayout from '@/layouts/AdminLayout.vue'
import MobileShell from '@/layouts/MobileShell.vue'
import { useAuthStore } from '@/stores/auth'

type Audience = 'admin' | 'student'

const routes: RouteRecordRaw[] = [
  {
    path: '/login',
    name: 'login',
    component: () => import('@/views/LoginView.vue'),
    meta: { title: '登录', public: true, audience: 'admin' as Audience }
  },
  {
    path: '/m/login',
    name: 'm-login',
    component: () => import('@/views/mobile/MobileLoginView.vue'),
    meta: { title: '登录', public: true, audience: 'student' as Audience }
  },
  {
    path: '/',
    component: AdminLayout,
    meta: { audience: 'admin' as Audience },
    children: [
      {
        path: 'dashboard',
        name: 'dashboard',
        component: () => import('@/views/DashboardView.vue'),
        meta: { title: '统计看板', audience: 'admin' as Audience }
      },
      {
        path: 'rooms',
        name: 'rooms',
        component: () => import('@/views/RoomsView.vue'),
        meta: { title: '自习室管理', audience: 'admin' as Audience }
      },
      {
        path: 'slots',
        name: 'slots',
        component: () => import('@/views/SlotsView.vue'),
        meta: { title: '时段管理', audience: 'admin' as Audience }
      },
      {
        path: 'reservations',
        name: 'reservations',
        component: () => import('@/views/ReservationsView.vue'),
        meta: { title: '预约管理', audience: 'admin' as Audience }
      },
      {
        path: 'users',
        name: 'users',
        component: () => import('@/views/UsersView.vue'),
        meta: { title: '用户管理', audience: 'admin' as Audience }
      },
      {
        path: 'config',
        name: 'config',
        component: () => import('@/views/ConfigView.vue'),
        meta: { title: '规则配置', audience: 'admin' as Audience }
      },
      {
        path: 'logs',
        name: 'logs',
        component: () => import('@/views/OperationLogsView.vue'),
        meta: { title: '操作日志', audience: 'admin' as Audience }
      }
    ]
  },
  {
    path: '/change-password',
    name: 'change-password',
    component: () => import('@/views/ChangePasswordView.vue'),
    meta: { title: '修改密码', audience: 'admin' as Audience }
  },
  {
    path: '/m',
    component: MobileShell,
    meta: { audience: 'student' as Audience },
    children: [
      {
        path: '',
        name: 'm-rooms',
        component: () => import('@/views/mobile/MobileRoomsView.vue'),
        meta: { title: '自习室', audience: 'student' as Audience, tabRoot: true }
      },
      {
        path: 'rooms/:roomId',
        name: 'm-slots',
        component: () => import('@/views/mobile/MobileSlotsView.vue'),
        meta: { title: '选择时段', audience: 'student' as Audience }
      },
      {
        path: 'reservations',
        name: 'm-reservations',
        component: () => import('@/views/mobile/MobileReservationsView.vue'),
        meta: { title: '我的预约', audience: 'student' as Audience, tabRoot: true }
      },
      {
        path: 'checkin',
        name: 'm-checkin',
        component: () => import('@/views/mobile/MobileCheckInView.vue'),
        meta: { title: '签到', audience: 'student' as Audience }
      },
      {
        path: 'waitlist',
        name: 'm-waitlist',
        component: () => import('@/views/mobile/MobileWaitlistView.vue'),
        meta: { title: '候补队列', audience: 'student' as Audience, tabRoot: true }
      },
      {
        path: 'notifications',
        name: 'm-notifications',
        component: () => import('@/views/mobile/MobileNotificationsView.vue'),
        meta: { title: '通知', audience: 'student' as Audience }
      },
      {
        path: 'me',
        name: 'm-me',
        component: () => import('@/views/mobile/MobileMeView.vue'),
        meta: { title: '我的', audience: 'student' as Audience, tabRoot: true }
      },
      {
        path: 'password',
        name: 'm-password',
        component: () => import('@/views/mobile/MobilePasswordView.vue'),
        meta: { title: '修改密码', audience: 'student' as Audience }
      }
    ]
  },
  {
    path: '/:pathMatch(.*)*',
    redirect: '/'
  }
]

const router = createRouter({
  history: createWebHistory(),
  routes,
  scrollBehavior: () => ({ top: 0 })
})

router.beforeEach((to) => {
  const auth = useAuthStore()
  const audience = (to.meta.audience as Audience | undefined) ?? 'admin'
  // 先把 store 换成目标受众的那份会话，否则管理员的令牌会被当成学生的用
  auth.useAudience(audience)
  const loginPath = audience === 'student' ? '/m/login' : '/login'
  const passwordPath = audience === 'student' ? '/m/password' : '/change-password'

  // 根路径没有自己的页面：哪一侧有会话就回哪一侧，管理员优先
  if (to.path === '/') {
    auth.useAudience('admin')
    if (auth.isAdmin) {
      return auth.homePath()
    }
    auth.useAudience('student')
    if (auth.isAuthenticated) {
      return auth.homePath()
    }
    auth.useAudience('admin')
    return '/login'
  }

  if (to.meta.public) {
    return auth.isAuthenticated ? auth.homePath() : true
  }

  if (!auth.isAuthenticated) {
    return { path: loginPath, query: { redirect: to.fullPath } }
  }
  // 管理端只认管理员令牌；学生端两种令牌都能用——预约类接口本来不看角色
  if (audience === 'admin' && !auth.isAdmin) {
    auth.logout()
    return { path: loginPath, query: { redirect: to.fullPath } }
  }
  if (auth.mustChangePassword && to.path !== passwordPath) {
    return { path: passwordPath }
  }
  return true
})

export default router
