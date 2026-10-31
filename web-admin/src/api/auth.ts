import type { LoginResponse } from '@/types/api'
import { request } from '@/utils/http'

export interface LoginPayload {
  studentNo: string
  password: string
}

export function login(payload: LoginPayload): Promise<LoginResponse> {
  return request<LoginResponse>({
    url: '/auth/login',
    method: 'post',
    data: payload
  })
}
