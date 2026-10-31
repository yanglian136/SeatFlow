package com.seatflow.reservation.dto;

import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.Size;

public record CheckInRequest(
        @NotBlank(message = "签到码不能为空")
        @Size(max = 32, message = "签到码长度不能超过 32 位")
        String checkinCode
) {
}
