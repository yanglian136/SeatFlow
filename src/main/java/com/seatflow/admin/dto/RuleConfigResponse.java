package com.seatflow.admin.dto;

public record RuleConfigResponse(
        int dailyLimit,
        int pendingLimit,
        int aheadDays,
        int checkinBeforeMinutes,
        int checkinAfterMinutes,
        int freeCancelBeforeMinutes,
        int violationThreshold,
        int banDays
) {
}
