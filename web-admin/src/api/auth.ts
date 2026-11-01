import type { CaptchaResponse, LoginResponse } from '@/types/api'
import { request } from '@/utils/http'

export interface AdminLoginPayload {
  studentNo: string
  password: string
  captchaId: string
  captchaCode: string
}

export function getCaptcha(): Promise<CaptchaResponse> {
  return request<CaptchaResponse>({
    url: '/auth/captcha',
    method: 'get'
  })
}

export function adminLogin(payload: AdminLoginPayload): Promise<LoginResponse> {
  return request<LoginResponse>({
    url: '/auth/admin/login',
    method: 'post',
    data: payload
  })
}

export function revokeSession(): Promise<void> {
  return request<void>({
    url: '/auth/logout',
    method: 'post'
  })
}

export function changePassword(payload: { oldPassword: string; newPassword: string }): Promise<void> {
  return request<void>({
    url: '/users/me/password',
    method: 'put',
    data: payload
  })
}
