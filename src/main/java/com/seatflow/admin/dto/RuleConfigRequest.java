package com.seatflow.admin.dto;

import jakarta.validation.constraints.Max;
import jakarta.validation.constraints.Min;

public record RuleConfigRequest(
        @Min(value = 1, message = "每日预约上限至少为 1")
        @Max(value = 20, message = "每日预约上限不能超过 20")
        Integer dailyLimit,

        @Min(value = 1, message = "同时待签到上限至少为 1")
        @Max(value = 10, message = "同时待签到上限不能超过 10")
        Integer pendingLimit,

        @Min(value = 1, message = "可预约天数至少为 1")
        @Max(value = 31, message = "可预约天数不能超过 31")
        Integer aheadDays,

        @Min(value = 0, message = "签到提前分钟数不能为负")
        @Max(value = 120, message = "签到提前分钟数不能超过 120")
        Integer checkinBeforeMinutes,

        @Min(value = 0, message = "签到延后分钟数不能为负")
        @Max(value = 120, message = "签到延后分钟数不能超过 120")
        Integer checkinAfterMinutes,

        @Min(value = 0, message = "免费取消提前分钟数不能为负")
        @Max(value = 1440, message = "免费取消提前分钟数不能超过 1440")
        Integer freeCancelBeforeMinutes,

        @Min(value = 1, message = "违约阈值至少为 1")
        @Max(value = 10, message = "违约阈值不能超过 10")
        Integer violationThreshold,

        @Min(value = 1, message = "封禁天数至少为 1")
        @Max(value = 365, message = "封禁天数不能超过 365")
        Integer banDays
) {
}
