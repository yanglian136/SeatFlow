import type { Room, RoomForm } from '@/types/api'
import { request } from '@/utils/http'

export function listRooms(): Promise<Room[]> {
  return request<Room[]>({
    url: '/admin/rooms',
    method: 'get'
  })
}

export function createRoom(data: Omit<RoomForm, 'status'>): Promise<Room> {
  return request<Room>({
    url: '/admin/rooms',
    method: 'post',
    data
  })
}

export function updateRoom(id: number, data: RoomForm): Promise<Room> {
  return request<Room>({
    url: `/admin/rooms/${id}`,
    method: 'put',
    data
  })
}

export function disableRoom(id: number): Promise<void> {
  return request<void>({
    url: `/admin/rooms/${id}`,
    method: 'delete'
  })
}
