import { computed, ref } from 'vue'
import { defineStore } from 'pinia'
import type { LoginResponse, UserProfile } from '@/types/api'
import { clearSession, readStoredUser, readToken, saveSession } from '@/utils/session'

export const useAuthStore = defineStore('auth', () => {
  const token = ref(readToken())
  const user = ref<UserProfile | null>(readStoredUser())
  const isAdmin = computed(() => Boolean(token.value) && user.value?.role === 1)

  function setLogin(payload: LoginResponse): void {
    token.value = payload.token
    user.value = payload.user
    saveSession(payload)
  }

  function logout(): void {
    token.value = ''
    user.value = null
    clearSession()
  }

  return { token, user, isAdmin, setLogin, logout }
})
