package com.seatflow.reservation.service;

import java.time.LocalDateTime;

public record ViolationOutcome(
        boolean recorded,
        boolean banned,
        int violationCount,
        LocalDateTime banUntil
) {
}
