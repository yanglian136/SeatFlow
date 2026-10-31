export type TagType = 'primary' | 'success' | 'warning' | 'info' | 'danger'

export const RESERVATION_STATUS: Record<number, { label: string; type: TagType }> = {
  0: { label: '待签到', type: 'warning' },
  1: { label: '已签到', type: 'success' },
  2: { label: '已取消', type: 'info' },
  3: { label: '超时取消', type: 'danger' }
}

export const SLOT_STATUS: Record<string, { label: string; type: TagType }> = {
  BOOKABLE: { label: '可预约', type: 'success' },
  FULL: { label: '已满', type: 'warning' },
  ONGOING: { label: '进行中', type: 'primary' },
  ENDED: { label: '已结束', type: 'info' },
  DISABLED: { label: '已停用', type: 'danger' }
}

export const ACTION_OPTIONS = [
  { value: 'RESERVATION_CHECKIN', label: '手动核销' },
  { value: 'USER_UNBAN', label: '解除限制' },
  { value: 'USER_RESET_PASSWORD', label: '重置密码' },
  { value: 'ROOM_CREATE', label: '新增自习室' },
  { value: 'ROOM_UPDATE', label: '修改自习室' },
  { value: 'ROOM_DISABLE', label: '停用自习室' },
  { value: 'SLOT_BATCH_CREATE', label: '批量生成时段' },
  { value: 'SLOT_CAPACITY_UPDATE', label: '调整时段容量' },
  { value: 'CONFIG_UPDATE', label: '修改规则配置' }
]

export const ACTION_LABELS: Record<string, string> = Object.fromEntries(
  ACTION_OPTIONS.map((item) => [item.value, item.label])
)

export const TARGET_TYPE_OPTIONS = [
  { value: 'RESERVATION', label: '预约' },
  { value: 'USER', label: '用户' },
  { value: 'ROOM', label: '自习室' },
  { value: 'SLOT', label: '时段' },
  { value: 'CONFIG', label: '规则配置' }
]

export const WEEKDAY_OPTIONS = [
  { value: 1, label: '周一' },
  { value: 2, label: '周二' },
  { value: 3, label: '周三' },
  { value: 4, label: '周四' },
  { value: 5, label: '周五' },
  { value: 6, label: '周六' },
  { value: 7, label: '周日' }
]

export function todayString(): string {
  const now = new Date()
  const month = String(now.getMonth() + 1).padStart(2, '0')
  const day = String(now.getDate()).padStart(2, '0')
  return `${now.getFullYear()}-${month}-${day}`
}

export function addDays(dateString: string, days: number): string {
  const date = new Date(`${dateString}T00:00:00`)
  date.setDate(date.getDate() + days)
  const month = String(date.getMonth() + 1).padStart(2, '0')
  const day = String(date.getDate()).padStart(2, '0')
  return `${date.getFullYear()}-${month}-${day}`
}

export function formatPercent(value: number | null | undefined): string {
  return `${((value ?? 0) * 100).toFixed(1)}%`
}

export function text(value: unknown): string {
  return value === null || value === undefined || value === '' ? '-' : String(value)
}

export function formatTimeRange(start: string, end: string): string {
  return `${start} - ${end}`
}
