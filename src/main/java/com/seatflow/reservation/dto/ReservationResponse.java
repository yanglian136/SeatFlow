package com.seatflow.reservation.dto;

import java.time.LocalDate;
import java.time.LocalTime;

public record ReservationResponse(
        Long reservationId,
        Long slotId,
        String roomName,
        LocalDate slotDate,
        LocalTime startTime,
        LocalTime endTime,
        Integer status,
        String statusText,
        String checkinCode,
        CheckinWindowResponse checkinWindow,
        java.time.LocalDateTime expireAt
) {
}
