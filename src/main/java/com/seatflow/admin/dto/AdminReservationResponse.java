package com.seatflow.admin.dto;

import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.LocalTime;

public record AdminReservationResponse(
        Long reservationId,
        Long userId,
        String studentNo,
        String nickname,
        Long roomId,
        String roomName,
        Long slotId,
        LocalDate slotDate,
        LocalTime startTime,
        LocalTime endTime,
        Integer status,
        String statusText,
        LocalDateTime expireAt,
        LocalDateTime createdAt
) {
}
