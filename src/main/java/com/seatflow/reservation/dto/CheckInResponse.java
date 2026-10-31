package com.seatflow.reservation.dto;

import java.time.LocalDateTime;

public record CheckInResponse(
        Long reservationId,
        Integer status,
        String statusText,
        LocalDateTime checkinTime
) {
}
