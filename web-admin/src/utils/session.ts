import type { LoginResponse, UserProfile } from '@/types/api'

export const TOKEN_KEY = 'seatflow_token'
export const USER_KEY = 'seatflow_user'

// 合并学生端之前，会话键叫 seatflow_admin_*。改名会让已登录的人被踢出去一次，
// 所以这里保留一次性的旧键读取。
const LEGACY_TOKEN_KEY = 'seatflow_admin_token'
const LEGACY_USER_KEY = 'seatflow_admin_user'

function read(key: string, legacy: string): string | null {
  try {
    const value = sessionStorage.getItem(key)
    if (value) {
      return value
    }
    const old = sessionStorage.getItem(legacy)
    if (old) {
      sessionStorage.setItem(key, old)
      sessionStorage.removeItem(legacy)
      return old
    }
    return null
  } catch {
    return null
  }
}

export function readToken(): string {
  return read(TOKEN_KEY, LEGACY_TOKEN_KEY) || ''
}

export function readStoredUser(): UserProfile | null {
  const value = read(USER_KEY, LEGACY_USER_KEY)
  if (!value) {
    return null
  }
  try {
    return JSON.parse(value) as UserProfile
  } catch {
    return null
  }
}

export function saveSession(payload: LoginResponse): void {
  sessionStorage.setItem(TOKEN_KEY, payload.token)
  sessionStorage.setItem(USER_KEY, JSON.stringify(payload.user))
}

export function clearSession(): void {
  try {
    sessionStorage.removeItem(TOKEN_KEY)
    sessionStorage.removeItem(USER_KEY)
    sessionStorage.removeItem(LEGACY_TOKEN_KEY)
    sessionStorage.removeItem(LEGACY_USER_KEY)
  } catch {
    // Ignore storage failures; the in-memory store is cleared separately.
  }
}
