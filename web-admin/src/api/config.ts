import type { RuleConfig } from '@/types/api'
import { request } from '@/utils/http'

export function getRuleConfig(): Promise<RuleConfig> {
  return request<RuleConfig>({
    url: '/admin/config',
    method: 'get'
  })
}

export function updateRuleConfig(data: RuleConfig): Promise<RuleConfig> {
  return request<RuleConfig>({
    url: '/admin/config',
    method: 'put',
    data
  })
}
