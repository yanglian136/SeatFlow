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
