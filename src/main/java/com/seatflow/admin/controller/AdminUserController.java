package com.seatflow.admin.controller;

import com.seatflow.admin.dto.AdminUserResponse;
import com.seatflow.admin.dto.ResetPasswordRequest;
import com.seatflow.admin.service.AdminUserService;
import com.seatflow.admin.service.OperationLogService;
import com.seatflow.common.api.PageResult;
import com.seatflow.common.api.Result;
import jakarta.validation.Valid;
import jakarta.validation.constraints.Max;
import jakarta.validation.constraints.Min;
import lombok.RequiredArgsConstructor;
import org.springframework.validation.annotation.Validated;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PutMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

import static com.seatflow.admin.service.OperationLogCatalog.ACTION_USER_RESET_PASSWORD;
import static com.seatflow.admin.service.OperationLogCatalog.ACTION_USER_UNBAN;
import static com.seatflow.admin.service.OperationLogCatalog.TARGET_USER;

@Validated
@RestController
@RequestMapping("/api/admin/users")
@RequiredArgsConstructor
public class AdminUserController {

    private final AdminUserService adminUserService;
    private final OperationLogService operationLogService;

    @GetMapping
    public Result<PageResult<AdminUserResponse>> list(
            @RequestParam(required = false) String keyword,
            @RequestParam(defaultValue = "1") @Min(value = 1, message = "page 最小为 1") long page,
            @RequestParam(defaultValue = "10") @Min(value = 1, message = "size 最小为 1")
            @Max(value = 50, message = "size 最大为 50") long size) {
        return Result.success(adminUserService.query(keyword, page, size));
    }

    @PutMapping("/{id}/unban")
    public Result<AdminUserResponse> unban(@PathVariable Long id) {
        return Result.success(operationLogService.execute(
                ACTION_USER_UNBAN,
                TARGET_USER,
                String.valueOf(id),
                "解除违约限制",
                () -> adminUserService.unban(id)));
    }

    @PutMapping("/{id}/password")
    public Result<Void> resetPassword(@PathVariable Long id, @Valid @RequestBody ResetPasswordRequest request) {
        operationLogService.execute(
                ACTION_USER_RESET_PASSWORD,
                TARGET_USER,
                String.valueOf(id),
                "重置用户密码",
                () -> {
                    adminUserService.resetPassword(id, request.newPassword());
                    return null;
                });
        return Result.success();
    }
}
