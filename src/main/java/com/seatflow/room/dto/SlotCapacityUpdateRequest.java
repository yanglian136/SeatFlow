package com.seatflow.room.dto;

import jakarta.validation.constraints.Max;
import jakarta.validation.constraints.Min;
import jakarta.validation.constraints.NotNull;

public record SlotCapacityUpdateRequest(
        @NotNull(message = "容量不能为空")
        @Min(value = 1, message = "容量最小为 1")
        @Max(value = 100000, message = "容量最大为 100000")
        Integer capacity
) {
}
