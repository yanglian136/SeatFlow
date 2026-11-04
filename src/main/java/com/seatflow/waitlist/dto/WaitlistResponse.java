package com.seatflow.waitlist.dto;

import com.seatflow.entity.Room;
import com.seatflow.entity.TimeSlot;
import com.seatflow.entity.Waitlist;

import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.LocalTime;

public record WaitlistResponse(
        Long id,
        Long slotId,
        String roomName,
        LocalDate slotDate,
        LocalTime startTime,
        LocalTime endTime,
        Integer status,
        String statusText,
        LocalDateTime joinedAt,
        LocalDateTime notifiedAt,
        LocalDateTime notifyExpireAt,
        Integer position
) {

    /**
     * position 是"队列里的第几位"（1 起），只对排队中与已通知有意义：
     * 已通知就是轮到你了，固定 1；已确认/已过期没有位次，返回 null 而不是 0，
     * 免得前端把"没有位次"读成"排在第 0 位"。
     */
    public static WaitlistResponse of(Waitlist waitlist, TimeSlot slot, Room room, Integer position) {
        return new WaitlistResponse(
                waitlist.getId(),
                slot.getId(),
                room.getName(),
                slot.getSlotDate(),
                slot.getStartTime(),
                slot.getEndTime(),
                waitlist.getStatus(),
                statusText(waitlist.getStatus()),
                waitlist.getJoinedAt(),
                waitlist.getNotifiedAt(),
                waitlist.getNotifyExpireAt(),
                position
        );
    }

    private static String statusText(Integer status) {
        if (status == null) {
            return "未知";
        }
        return switch (status) {
            case 0 -> "排队中";
            case 1 -> "已通知";
            case 2 -> "已确认";
            case 3 -> "已过期或取消";
            default -> "未知";
        };
    }
}
