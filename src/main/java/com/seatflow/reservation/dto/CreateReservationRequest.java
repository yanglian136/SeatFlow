package com.seatflow.reservation.dto;

import jakarta.validation.constraints.NotNull;

public record CreateReservationRequest(
        @NotNull(message = "时段 ID 不能为空")
        Long slotId
) {
}
