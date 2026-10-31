import type { RoomSlots, Slot, SlotBatchCreateRequest, SlotBatchCreateResponse } from '@/types/api'
import { request } from '@/utils/http'

export function listSlots(roomId: number, date: string): Promise<RoomSlots> {
  return request<RoomSlots>({
    url: '/admin/slots',
    method: 'get',
    params: { roomId, date }
  })
}

export function batchCreateSlots(data: SlotBatchCreateRequest): Promise<SlotBatchCreateResponse> {
  return request<SlotBatchCreateResponse>({
    url: '/admin/slots/batch',
    method: 'post',
    data
  })
}

export function updateSlotCapacity(id: number, capacity: number): Promise<Slot> {
  return request<Slot>({
    url: `/admin/slots/${id}`,
    method: 'put',
    data: { capacity }
  })
}
