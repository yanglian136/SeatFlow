package com.seatflow.user.dto;

import com.seatflow.common.api.PageResult;

import java.time.LocalDateTime;

public record ViolationSummaryResponse(
        Integer violationCount,
        LocalDateTime banUntil,
        boolean banned,
        PageResult<ViolationRecordResponse> records
) {
}
