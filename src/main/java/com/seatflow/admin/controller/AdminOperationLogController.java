package com.seatflow.admin.controller;

import com.seatflow.admin.dto.OperationLogResponse;
import com.seatflow.admin.service.OperationLogService;
import com.seatflow.common.api.PageResult;
import com.seatflow.common.api.Result;
import jakarta.validation.constraints.Max;
import jakarta.validation.constraints.Min;
import lombok.RequiredArgsConstructor;
import org.springframework.validation.annotation.Validated;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

@Validated
@RestController
@RequestMapping("/api/admin/logs")
@RequiredArgsConstructor
public class AdminOperationLogController {

    private final OperationLogService operationLogService;

    @GetMapping
    public Result<PageResult<OperationLogResponse>> list(
            @RequestParam(required = false) String action,
            @RequestParam(required = false) String targetType,
            @RequestParam(required = false) String targetId,
            @RequestParam(required = false) Long operatorId,
            @RequestParam(required = false) @Min(value = 0, message = "结果只能为 0 或 1")
            @Max(value = 1, message = "结果只能为 0 或 1") Integer result,
            @RequestParam(defaultValue = "1") @Min(value = 1, message = "page 最小为 1") long page,
            @RequestParam(defaultValue = "10") @Min(value = 1, message = "size 最小为 1")
            @Max(value = 50, message = "size 最大为 50") long size) {
        return Result.success(operationLogService.query(
                action, targetType, targetId, operatorId, result, page, size));
    }
}
