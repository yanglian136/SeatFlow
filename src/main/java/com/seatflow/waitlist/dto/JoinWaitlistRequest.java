package com.seatflow.waitlist.dto;

import jakarta.validation.constraints.NotNull;

public record JoinWaitlistRequest(
        @NotNull(message = "时段 ID 不能为空")
        Long slotId
) {
}
