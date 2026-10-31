import type { Stats } from '@/types/api'
import { request } from '@/utils/http'

export interface StatsQuery {
  date?: string
  roomId?: number
}

export function getStats(query: StatsQuery): Promise<Stats> {
  return request<Stats>({
    url: '/admin/stats',
    method: 'get',
    params: query
  })
}
