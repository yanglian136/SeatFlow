package com.seatflow.admin.controller;

import com.seatflow.admin.dto.RuleConfigRequest;
import com.seatflow.admin.dto.RuleConfigResponse;
import com.seatflow.admin.service.AdminConfigService;
import com.seatflow.admin.service.OperationLogService;
import com.seatflow.common.api.Result;
import jakarta.validation.Valid;
import lombok.RequiredArgsConstructor;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PutMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

import static com.seatflow.admin.service.OperationLogCatalog.ACTION_CONFIG_UPDATE;
import static com.seatflow.admin.service.OperationLogCatalog.TARGET_CONFIG;

@RestController
@RequestMapping("/api/admin/config")
@RequiredArgsConstructor
public class AdminConfigController {

    private final AdminConfigService adminConfigService;
    private final OperationLogService operationLogService;

    @GetMapping
    public Result<RuleConfigResponse> current() {
        return Result.success(adminConfigService.current());
    }

    @PutMapping
    public Result<RuleConfigResponse> update(@Valid @RequestBody RuleConfigRequest request) {
        return Result.success(operationLogService.execute(
                ACTION_CONFIG_UPDATE,
                TARGET_CONFIG,
                "config",
                "修改动态规则配置",
                () -> adminConfigService.update(request)));
    }
}
