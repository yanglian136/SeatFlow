package com.seatflow.room.dto;

import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.Size;

import java.time.LocalTime;

public record RoomCreateRequest(
        @NotBlank(message = "自习室名称不能为空")
        @Size(max = 50, message = "自习室名称不能超过 50 个字符")
        String name,

        @NotBlank(message = "位置不能为空")
        @Size(max = 100, message = "位置不能超过 100 个字符")
        String location,

        @NotNull(message = "开放开始时间不能为空")
        LocalTime openTime,

        @NotNull(message = "开放结束时间不能为空")
        LocalTime closeTime
) {
}
