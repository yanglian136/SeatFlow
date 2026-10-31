package com.seatflow.reservation.dto;

import java.time.LocalDateTime;

public record CancelReservationResponse(
        Long reservationId,
        Integer status,
        String statusText,
        boolean violationRecorded,
        boolean banned,
        LocalDateTime banUntil
) {
}
