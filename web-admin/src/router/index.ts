import { createRouter, createWebHistory, type RouteRecordRaw } from 'vue-router'
import AdminLayout from '@/layouts/AdminLayout.vue'
import { useAuthStore } from '@/stores/auth'

const routes: RouteRecordRaw[] = [
  {
    path: '/login',
    name: 'login',
    component: () => import('@/views/LoginView.vue'),
    meta: { title: '登录', public: true }
  },
  {
    path: '/',
    component: AdminLayout,
    redirect: '/dashboard',
    children: [
      {
        path: 'dashboard',
        name: 'dashboard',
        component: () => import('@/views/DashboardView.vue'),
        meta: { title: '统计看板' }
      },
      {
        path: 'rooms',
        name: 'rooms',
        component: () => import('@/views/RoomsView.vue'),
        meta: { title: '自习室管理' }
      },
      {
        path: 'slots',
        name: 'slots',
        component: () => import('@/views/SlotsView.vue'),
        meta: { title: '时段管理' }
      },
      {
        path: 'reservations',
        name: 'reservations',
        component: () => import('@/views/ReservationsView.vue'),
        meta: { title: '预约管理' }
      },
      {
        path: 'users',
        name: 'users',
        component: () => import('@/views/UsersView.vue'),
        meta: { title: '用户管理' }
      },
      {
        path: 'config',
        name: 'config',
        component: () => import('@/views/ConfigView.vue'),
        meta: { title: '规则配置' }
      },
      {
        path: 'logs',
        name: 'logs',
        component: () => import('@/views/OperationLogsView.vue'),
        meta: { title: '操作日志' }
      }
    ]
  },
  {
    path: '/change-password',
    name: 'change-password',
    component: () => import('@/views/ChangePasswordView.vue'),
    meta: { title: '修改密码' }
  },
  {
    path: '/:pathMatch(.*)*',
    redirect: '/dashboard'
  }
]

const router = createRouter({
  history: createWebHistory(),
  routes,
  scrollBehavior: () => ({ top: 0 })
})

router.beforeEach((to) => {
  const auth = useAuthStore()
  if (to.meta.public) {
    if (to.path === '/login' && auth.isAdmin) {
      return { path: auth.user?.passwordChangeRequired ? '/change-password' : '/dashboard' }
    }
    return true
  }
  if (!auth.isAdmin) {
    auth.logout()
    return { path: '/login', query: { redirect: to.fullPath } }
  }
  if (auth.user?.passwordChangeRequired && to.path !== '/change-password') {
    return { path: '/change-password' }
  }
  return true
})

export default router
