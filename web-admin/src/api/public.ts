import type { PublicOverview } from '@/types/api'
import { request } from '@/utils/http'

export function fetchPublicOverview(): Promise<PublicOverview> {
  return request<PublicOverview>({ url: '/public/overview', method: 'get' })
}
