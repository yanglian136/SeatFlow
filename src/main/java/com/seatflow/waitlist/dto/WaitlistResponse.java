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
        LocalDateTime notifyExpireAt
) {

    public static WaitlistResponse of(Waitlist waitlist, TimeSlot slot, Room room) {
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
                waitlist.getNotifyExpireAt()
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
