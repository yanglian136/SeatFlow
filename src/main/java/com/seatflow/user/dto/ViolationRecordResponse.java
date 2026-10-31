package com.seatflow.user.dto;

import com.seatflow.entity.Violation;

import java.time.LocalDateTime;

public record ViolationRecordResponse(
        Long id,
        Long reservationId,
        Integer type,
        String typeText,
        LocalDateTime createdAt
) {

    public static ViolationRecordResponse from(Violation violation) {
        return new ViolationRecordResponse(
                violation.getId(),
                violation.getReservationId(),
                violation.getType(),
                violation.getType() != null && violation.getType() == 1 ? "超时未签到" : "临近取消",
                violation.getCreatedAt()
        );
    }
}
