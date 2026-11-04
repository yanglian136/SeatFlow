import { computed, ref } from 'vue'
import { defineStore } from 'pinia'
import type { LoginResponse, UserProfile } from '@/types/api'
import { clearSession, readStoredUser, readToken, saveSession, type Audience } from '@/utils/session'

export const useAuthStore = defineStore('auth', () => {
  //  store 只反映"当前这一侧"的会话；切受众时用 useAudience() 重新装载
  const audience = ref<Audience>('admin')
  const token = ref(readToken('admin'))
  const user = ref<UserProfile | null>(readStoredUser('admin'))

  const isAuthenticated = computed(() => Boolean(token.value))
  const isAdmin = computed(() => isAuthenticated.value && user.value?.role === 1)
  const isStudent = computed(() => isAuthenticated.value && user.value?.role !== 1)
  const mustChangePassword = computed(() => Boolean(user.value?.passwordChangeRequired))

  function homePath(): string {
    if (isAdmin.value) {
      return mustChangePassword.value ? '/change-password' : '/dashboard'
    }
    return mustChangePassword.value ? '/m/password' : '/m'
  }

  /** 路由换受众时调用：把 store 换成那一侧的会话，两边的登录状态互不干扰 */
  function useAudience(next: Audience): void {
    if (audience.value === next) {
      return
    }
    audience.value = next
    token.value = readToken(next)
    user.value = readStoredUser(next)
  }

  function setLogin(payload: LoginResponse, target: Audience = audience.value): void {
    audience.value = target
    token.value = payload.token
    user.value = payload.user
    saveSession(payload, target)
  }

  function setUser(profile: UserProfile): void {
    user.value = profile
    if (token.value) {
      saveSession({ token: token.value, tokenType: 'Bearer', expiresIn: 0, user: profile }, audience.value)
    }
  }

  function logout(): void {
    token.value = ''
    user.value = null
    clearSession(audience.value)
  }

  return {
    audience,
    token,
    user,
    isAuthenticated,
    isAdmin,
    isStudent,
    mustChangePassword,
    homePath,
    useAudience,
    setLogin,
    setUser,
    logout
  }
})
