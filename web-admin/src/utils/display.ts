/** 状态点的着色，与 main.css 的 .status.is-* 一一对应 */
export type StatusTone = 'is-ok' | 'is-warn' | 'is-live' | 'is-off' | 'is-bad'

export const RESERVATION_STATUS: Record<number, { label: string; tone: StatusTone }> = {
  0: { label: '待签到', tone: 'is-warn' },
  1: { label: '已签到', tone: 'is-ok' },
  2: { label: '已取消', tone: 'is-off' },
  3: { label: '超时取消', tone: 'is-bad' }
}

export const SLOT_STATUS: Record<string, { label: string; tone: StatusTone }> = {
  BOOKABLE: { label: '可预约', tone: 'is-ok' },
  FULL: { label: '已满', tone: 'is-warn' },
  ONGOING: { label: '进行中', tone: 'is-live' },
  ENDED: { label: '已结束', tone: 'is-off' },
  DISABLED: { label: '已停用', tone: 'is-bad' }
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

/**
 * 从 URL 取一个合法的 `YYYY-MM-DD`，非法就回今天。不做窗口限制——管理端要翻历史日期。
 */
export function isoDateOrToday(value: unknown): string {
  const today = todayString()
  return typeof value === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(value) ? value : today
}

/**
 * 学生端从 URL 取日期：只接受今天起的 7 天内（后端也就给这个窗口）。
 * 手打的越界值或乱码一律回今天，页面不会因此变成空白或 500。
 */
export function dateFromQuery(value: unknown): string {
  const today = todayString()
  const candidate = isoDateOrToday(value)
  for (let i = 0; i < 7; i++) {
    if (addDays(today, i) === candidate) {
      return candidate
    }
  }
  return today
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

/** "2026-11-03 14:25:15" -> 日期与时间两段，表格里分两行显示 */
export function splitDateTime(value: string | null | undefined): { date: string; time: string } {
  if (!value) {
    return { date: '-', time: '' }
  }
  const [date, rest] = String(value).split('T').join(' ').split(' ')
  return { date, time: rest || '' }
}

/** 表格行的入场错峰序号；超过 12 行不再累加，避免翻页时最后几行等太久 */
export function rowStagger(data: { rowIndex: number }): Record<string, string> {
  return { '--row-i': String(Math.min(data.rowIndex, 12)) }
}
