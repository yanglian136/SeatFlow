import type { AdminUser, PageResult } from '@/types/api'
import { request } from '@/utils/http'

export interface UserQuery {
  keyword?: string
  page: number
  size: number
}

export function listUsers(query: UserQuery): Promise<PageResult<AdminUser>> {
  return request<PageResult<AdminUser>>({
    url: '/admin/users',
    method: 'get',
    params: query
  })
}

export function unbanUser(id: number): Promise<AdminUser> {
  return request<AdminUser>({
    url: `/admin/users/${id}/unban`,
    method: 'put'
  })
}

export function resetUserPassword(id: number, newPassword: string): Promise<void> {
  return request<void>({
    url: `/admin/users/${id}/password`,
    method: 'put',
    data: { newPassword }
  })
}
