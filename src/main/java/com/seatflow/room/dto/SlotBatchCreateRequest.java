package com.seatflow.room.dto;

import jakarta.validation.constraints.Max;
import jakarta.validation.constraints.Min;
import jakarta.validation.constraints.NotEmpty;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.Size;

import java.time.LocalDate;
import java.time.LocalTime;
import java.util.List;

public record SlotBatchCreateRequest(
        @NotNull(message = "自习室 ID 不能为空")
        Long roomId,

        @NotNull(message = "开始日期不能为空")
        LocalDate startDate,

        @NotNull(message = "结束日期不能为空")
        LocalDate endDate,

        @NotEmpty(message = "星期列表不能为空")
        @Size(max = 7, message = "星期列表最多 7 个值")
        List<@Min(value = 1, message = "星期取值需为 1-7")
             @Max(value = 7, message = "星期取值需为 1-7") Integer> weekdays,

        @NotNull(message = "时段开始时间不能为空")
        LocalTime startTime,

        @NotNull(message = "时段结束时间不能为空")
        LocalTime endTime,

        @NotNull(message = "单场时长不能为空")
        @Min(value = 1, message = "单场时长必须大于 0")
        Integer durationMinutes,

        @NotNull(message = "容量不能为空")
        @Min(value = 1, message = "容量必须大于 0")
        Integer capacity
) {
}
