import type { OperationLog, PageResult } from '@/types/api'
import { request } from '@/utils/http'

export interface LogQuery {
  action?: string
  targetType?: string
  targetId?: string
  operatorId?: number
  result?: number
  page: number
  size: number
}

export function listOperationLogs(query: LogQuery): Promise<PageResult<OperationLog>> {
  return request<PageResult<OperationLog>>({
    url: '/admin/logs',
    method: 'get',
    params: query
  })
}
