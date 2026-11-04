import axios, { type AxiosRequestConfig } from 'axios'
import type { ApiResult } from '@/types/api'
import { clearSession, currentAudience, readToken } from '@/utils/session'

export class ApiError extends Error {
  readonly code: number
  readonly status?: number

  constructor(code: number, message: string, status?: number) {
    super(message)
    this.name = 'ApiError'
    this.code = code
    this.status = status
  }
}

const client = axios.create({
  baseURL: import.meta.env.VITE_API_BASE_URL || '/api',
  timeout: 15000
})

client.interceptors.request.use((config) => {
  const token = readToken(currentAudience())
  if (token) {
    config.headers.Authorization = `Bearer ${token}`
  }
  return config
})

client.interceptors.response.use(
  (response) => response,
  (error) => {
    const status = error.response?.status as number | undefined
    const body = error.response?.data as Partial<ApiResult<unknown>> | undefined
    const url = String(error.config?.url || '')
    // 同一个应用里有两套受众：过期的学生要回学生登录页，不能把他扔到管理端登录框前。
    const audience = currentAudience()
    const loginPath = audience === 'student' ? '/m/login' : '/login'
    const passwordPath = audience === 'student' ? '/m/password' : '/change-password'
    if (status === 401 && !url.includes('/auth/login')) {
      clearSession(audience)
      if (!window.location.pathname.endsWith('/login')) {
        const redirect = encodeURIComponent(window.location.pathname + window.location.search)
        window.location.href = `${loginPath}?redirect=${redirect}`
      }
    }
    // The server refuses everything but the password change for a bootstrap token; send the
    // console there instead of leaving the user on a page that can only fail.
    if (body?.code === 20006 && readToken(audience) && !window.location.pathname.endsWith(passwordPath)) {
      window.location.href = passwordPath
    }
    return Promise.reject(new ApiError(body?.code ?? status ?? -1, body?.message || '网络请求失败', status))
  }
)

export async function request<T>(config: AxiosRequestConfig): Promise<T> {
  const response = await client.request<ApiResult<T>>(config)
  const payload = response.data
  if (!payload || payload.code !== 0) {
    throw new ApiError(payload?.code ?? -1, payload?.message || '请求失败', response.status)
  }
  return payload.data
}

export function getErrorMessage(error: unknown): string {
  if (error instanceof ApiError) {
    return error.message
  }
  if (error instanceof Error) {
    return error.message
  }
  return '操作失败'
}
