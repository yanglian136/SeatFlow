export interface ApiResult<T> {
  code: number
  message: string
  data: T
}

export interface PageResult<T> {
  records: T[]
  total: number
  page: number
  size: number
}

export interface UserProfile {
  id: number
  studentNo: string
  nickname: string
  phone: string | null
  role: number
  violationCount: number
  banUntil: string | null
  banned: boolean
  passwordChangeRequired: boolean
}

export interface LoginResponse {
  token: string
  tokenType: string
  expiresIn: number
  user: UserProfile
}

export interface CaptchaResponse {
  captchaId: string
  image: string
  expiresIn: number
}

export interface Room {
  id: number
  name: string
  location: string
  openTime: string
  closeTime: string
  status: number
}

export interface RoomForm {
  name: string
  location: string
  openTime: string
  closeTime: string
  status: number
}

export interface Slot {
  slotId: number
  startTime: string
  endTime: string
  capacity: number
  remaining: number
  status: string
  bookable: boolean
}

export interface RoomSlots {
  roomId: number
  roomName: string
  date: string
  slots: Slot[]
}

/** 登录页公开概览：只有房间与今日时段，不含个人数据 */
export interface PublicRoomOverview {
  roomId: number
  name: string
  location: string
  openTime: string
  closeTime: string
  slots: Slot[]
}

export interface PublicOverview {
  serverTime: string
  date: string
  bookableSlots: number
  totalSlots: number
  /** 只统计现在能约的时段；已结束的时段不算"空闲座位" */
  bookableSeats: number
  rooms: PublicRoomOverview[]
}

export interface SlotBatchCreateRequest {
  roomId: number
  startDate: string
  endDate: string
  weekdays: number[]
  startTime: string
  endTime: string
  durationMinutes: number
  capacity: number
}

export interface SlotBatchCreateResponse {
  created: number
  skipped: number
}

export interface Reservation {
  reservationId: number
  userId: number
  studentNo: string
  nickname: string
  roomId: number
  roomName: string
  slotId: number
  slotDate: string
  startTime: string
  endTime: string
  status: number
  statusText: string
  expireAt: string
  createdAt: string
}

export interface AdminUser {
  id: number
  studentNo: string
  nickname: string
  phone: string | null
  role: number
  violationCount: number
  banUntil: string | null
  banned: boolean
  createdAt: string
}

export interface Stats {
  date: string
  roomId: number | null
  reservationCount: number
  pendingCount: number
  checkedInCount: number
  cancelledCount: number
  timeoutCount: number
  violationCount: number
  capacity: number
  checkinRate: number
  cancelRate: number
}

export interface RuleConfig {
  dailyLimit: number
  pendingLimit: number
  aheadDays: number
  checkinBeforeMinutes: number
  checkinAfterMinutes: number
  freeCancelBeforeMinutes: number
  violationThreshold: number
  banDays: number
}

export interface OperationLog {
  id: number
  operatorId: number
  operatorStudentNo: string
  action: string
  targetType: string
  targetId: string | null
  result: number
  detail: string | null
  errorMessage: string | null
  createdAt: string
}

export interface CheckInResponse {
  reservationId: number
  status: number
  statusText: string
  checkinTime: string
}

/* ---------- 学生端（/api/**，非 admin）---------- */

export interface MyReservation {
  reservationId: number
  slotId: number
  roomName: string
  slotDate: string
  startTime: string
  endTime: string
  status: number
  statusText: string
  checkinCode: string
  checkinWindow: { start: string; end: string } | null
  expireAt: string
}

export interface CancelResult {
  reservationId: number
  status: number
  statusText: string
  violationRecorded: boolean
  banned: boolean
  banUntil: string | null
}

export interface WaitlistItem {
  id: number
  slotId: number
  roomName: string
  slotDate: string
  startTime: string
  endTime: string
  status: number
  statusText: string
  joinedAt: string
  notifiedAt: string | null
  notifyExpireAt: string | null
  /** 队列里的第几位（1 起）；已确认/已过期为 null */
  position: number | null
}

export interface NotificationItem {
  id: number
  type: number
  title: string
  content: string
  reservationId: number | null
  read: boolean
  readAt: string | null
  createdAt: string
}

export interface ViolationRecord {
  id: number
  reservationId: number
  type: number
  typeText: string
  createdAt: string
}

export interface ViolationSummary {
  violationCount: number
  banUntil: string | null
  banned: boolean
  /** 后端返回的是分页对象，不是裸数组 */
  records: PageResult<ViolationRecord>
}
