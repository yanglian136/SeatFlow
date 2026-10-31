package com.seatflow.admin.dto;

import java.time.LocalDate;

public record AdminStatsResponse(
        LocalDate date,
        Long roomId,
        long reservationCount,
        long pendingCount,
        long checkedInCount,
        long cancelledCount,
        long timeoutCount,
        long violationCount,
        long capacity,
        double checkinRate,
        double cancelRate
) {
}
