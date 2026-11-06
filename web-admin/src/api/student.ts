import type {
  CancelResult,
  CheckInResponse,
  LoginResponse,
  MyReservation,
  NotificationItem,
  PageResult,
  Room,
  RoomSlots,
  UserProfile,
  ViolationSummary,
  WaitlistItem
} from '@/types/api'
import { request } from '@/utils/http'

export interface StudentLoginPayload {
  studentNo: string
  password: string
}

export function studentLogin(data: StudentLoginPayload): Promise<LoginResponse> {
  return request<LoginResponse>({ url: '/auth/login', method: 'post', data })
}

export function studentRegister(data: StudentLoginPayload & { nickname: string }): Promise<UserProfile> {
  return request<UserProfile>({ url: '/auth/register', method: 'post', data })
}

export function myProfile(): Promise<UserProfile> {
  return request<UserProfile>({ url: '/users/me', method: 'get' })
}

export function updateProfile(data: { nickname: string; phone: string | null }): Promise<UserProfile> {
  return request<UserProfile>({ url: '/users/me', method: 'put', data })
}

export function changeMyPassword(data: { oldPassword: string; newPassword: string }): Promise<void> {
  return request<void>({ url: '/users/me/password', method: 'put', data })
}

export function myViolations(page = 1, size = 10): Promise<ViolationSummary> {
  return request<ViolationSummary>({ url: '/users/me/violations', method: 'get', params: { page, size } })
}

export function studentRooms(): Promise<Room[]> {
  return request<Room[]>({ url: '/rooms', method: 'get' })
}

export function studentSlots(roomId: number, date: string): Promise<RoomSlots> {
  return request<RoomSlots>({ url: `/rooms/${roomId}/slots`, method: 'get', params: { date } })
}

export function createReservation(slotId: number): Promise<MyReservation> {
  return request<MyReservation>({ url: '/reservations', method: 'post', data: { slotId } })
}

export function myReservations(params: {
  status?: number
  page?: number
  size?: number
}): Promise<PageResult<MyReservation>> {
  return request<PageResult<MyReservation>>({ url: '/reservations/my', method: 'get', params })
}

export function cancelReservation(id: number): Promise<CancelResult> {
  return request<CancelResult>({ url: `/reservations/${id}/cancel`, method: 'post' })
}

export function checkIn(id: number, checkinCode: string): Promise<CheckInResponse> {
  return request<CheckInResponse>({ url: `/reservations/${id}/checkin`, method: 'post', data: { checkinCode } })
}

export function joinWaitlist(slotId: number): Promise<WaitlistItem> {
  return request<WaitlistItem>({ url: '/waitlist', method: 'post', data: { slotId } })
}

export function myWaitlist(): Promise<WaitlistItem[]> {
  return request<WaitlistItem[]>({ url: '/waitlist/my', method: 'get' })
}

export function leaveWaitlist(id: number): Promise<void> {
  return request<void>({ url: `/waitlist/${id}`, method: 'delete' })
}

export function confirmWaitlist(id: number): Promise<MyReservation> {
  return request<MyReservation>({ url: `/waitlist/${id}/confirm`, method: 'post' })
}

export function myNotifications(params: {
  unreadOnly?: boolean
  page?: number
  size?: number
}): Promise<PageResult<NotificationItem>> {
  return request<PageResult<NotificationItem>>({ url: '/notifications/my', method: 'get', params })
}

export function markNotificationRead(id: number): Promise<NotificationItem> {
  return request<NotificationItem>({ url: `/notifications/${id}/read`, method: 'post' })
}

export function markAllNotificationsRead(): Promise<{ updated: number }> {
  return request<{ updated: number }>({ url: '/notifications/read-all', method: 'post' })
}

/**
 * 侧栏角标。原先用 `unreadOnly=true&size=1` 拿分页 total 变通，每次轮询都要取一行并按
 * created_at 排序，只为读一个数字；接口补上 unread-count 之后换掉了。
 */
export function unreadNotificationCount(): Promise<number> {
  return request<number>({ url: '/notifications/unread-count', method: 'get' })
}
