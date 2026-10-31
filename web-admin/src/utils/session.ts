import type { LoginResponse, UserProfile } from '@/types/api'

export const TOKEN_KEY = 'seatflow_admin_token'
export const USER_KEY = 'seatflow_admin_user'

export function readToken(): string {
  try {
    return sessionStorage.getItem(TOKEN_KEY) || ''
  } catch {
    return ''
  }
}

export function readStoredUser(): UserProfile | null {
  try {
    const value = sessionStorage.getItem(USER_KEY)
    return value ? (JSON.parse(value) as UserProfile) : null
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
  } catch {
    // Ignore storage failures; the in-memory store is cleared separately.
  }
}
