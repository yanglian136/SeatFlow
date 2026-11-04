import type { LoginResponse, UserProfile } from '@/types/api'

export type Audience = 'admin' | 'student'

/**
 * 两端各存一份会话。合成一份的话，在同一浏览器里登录学生端就会把管理员顶掉——
 * 答辩时要同时开两个窗口演示，所以这里按受众分键，登出也只清自己那一侧。
 */
const KEYS: Record<Audience, { token: string; user: string }> = {
  admin: { token: 'seatflow_admin_token', user: 'seatflow_admin_user' },
  student: { token: 'seatflow_student_token', user: 'seatflow_student_user' }
}

// V2.6 曾短暂用过这对不带受众的键，读到就归位到管理员槽，学生需要重新登录一次。
const LEGACY_TOKEN_KEY = 'seatflow_token'
const LEGACY_USER_KEY = 'seatflow_user'

function storage(): Storage | null {
  try {
    return window.sessionStorage
  } catch {
    return null
  }
}

export function currentAudience(): Audience {
  return window.location.pathname.startsWith('/m') ? 'student' : 'admin'
}

export function readToken(audience: Audience): string {
  const store = storage()
  if (!store) {
    return ''
  }
  const value = store.getItem(KEYS[audience].token)
  if (value) {
    return value
  }
  if (audience === 'admin') {
    const legacy = store.getItem(LEGACY_TOKEN_KEY)
    if (legacy) {
      store.setItem(KEYS.admin.token, legacy)
      store.removeItem(LEGACY_TOKEN_KEY)
      return legacy
    }
  }
  return ''
}

export function readStoredUser(audience: Audience): UserProfile | null {
  const store = storage()
  if (!store) {
    return null
  }
  let value = store.getItem(KEYS[audience].user)
  if (!value && audience === 'admin') {
    value = store.getItem(LEGACY_USER_KEY)
    if (value) {
      store.setItem(KEYS.admin.user, value)
      store.removeItem(LEGACY_USER_KEY)
    }
  }
  if (!value) {
    return null
  }
  try {
    return JSON.parse(value) as UserProfile
  } catch {
    return null
  }
}

export function saveSession(payload: LoginResponse, audience: Audience): void {
  const store = storage()
  if (!store) {
    return
  }
  store.setItem(KEYS[audience].token, payload.token)
  store.setItem(KEYS[audience].user, JSON.stringify(payload.user))
}

export function clearSession(audience: Audience): void {
  const store = storage()
  if (!store) {
    return
  }
  store.removeItem(KEYS[audience].token)
  store.removeItem(KEYS[audience].user)
  store.removeItem(LEGACY_TOKEN_KEY)
  store.removeItem(LEGACY_USER_KEY)
}
