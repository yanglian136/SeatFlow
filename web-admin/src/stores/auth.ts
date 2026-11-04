import { computed, ref } from 'vue'
import { defineStore } from 'pinia'
import type { LoginResponse, UserProfile } from '@/types/api'
import { clearSession, readStoredUser, readToken, saveSession } from '@/utils/session'

export const useAuthStore = defineStore('auth', () => {
  const token = ref(readToken())
  const user = ref<UserProfile | null>(readStoredUser())

  const isAuthenticated = computed(() => Boolean(token.value))
  const isAdmin = computed(() => isAuthenticated.value && user.value?.role === 1)
  const isStudent = computed(() => isAuthenticated.value && user.value?.role !== 1)
  const mustChangePassword = computed(() => Boolean(user.value?.passwordChangeRequired))

  /** 学生登录后应该去的页面；管理员仍走原来的管理端 */
  function homePath(): string {
    if (isAdmin.value) {
      return mustChangePassword.value ? '/change-password' : '/dashboard'
    }
    return mustChangePassword.value ? '/m/password' : '/m'
  }

  function setLogin(payload: LoginResponse): void {
    token.value = payload.token
    user.value = payload.user
    saveSession(payload)
  }

  /** 会话不变，只把本地缓存的用户资料换成服务端最新的（未读红点、违约次数都靠它） */
  function setUser(profile: UserProfile): void {
    user.value = profile
    if (token.value) {
      saveSession({ token: token.value, tokenType: 'Bearer', expiresIn: 0, user: profile })
    }
  }

  function logout(): void {
    token.value = ''
    user.value = null
    clearSession()
  }

  return {
    token,
    user,
    isAuthenticated,
    isAdmin,
    isStudent,
    mustChangePassword,
    homePath,
    setLogin,
    setUser,
    logout
  }
})
