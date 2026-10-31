package com.seatflow.admin.controller;

import com.seatflow.admin.dto.RuleConfigRequest;
import com.seatflow.admin.dto.RuleConfigResponse;
import com.seatflow.admin.service.AdminConfigService;
import com.seatflow.common.api.Result;
import jakarta.validation.Valid;
import lombok.RequiredArgsConstructor;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PutMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

@RestController
@RequestMapping("/api/admin/config")
@RequiredArgsConstructor
public class AdminConfigController {

    private final AdminConfigService adminConfigService;

    @GetMapping
    public Result<RuleConfigResponse> current() {
        return Result.success(adminConfigService.current());
    }

    @PutMapping
    public Result<RuleConfigResponse> update(@Valid @RequestBody RuleConfigRequest request) {
        return Result.success(adminConfigService.update(request));
    }
}
