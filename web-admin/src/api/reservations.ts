import type { CheckInResponse, PageResult, Reservation } from '@/types/api'
import { request } from '@/utils/http'

export interface ReservationQuery {
  roomId?: number
  date?: string
  status?: number
  studentNo?: string
  page: number
  size: number
}

export function listReservations(query: ReservationQuery): Promise<PageResult<Reservation>> {
  return request<PageResult<Reservation>>({
    url: '/admin/reservations',
    method: 'get',
    params: query
  })
}

export function manualCheckIn(id: number): Promise<CheckInResponse> {
  return request<CheckInResponse>({
    url: `/admin/reservations/${id}/checkin`,
    method: 'post'
  })
}
