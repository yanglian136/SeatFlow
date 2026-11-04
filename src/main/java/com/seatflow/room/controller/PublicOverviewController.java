package com.seatflow.room.controller;

import com.seatflow.common.api.Result;
import com.seatflow.room.dto.PublicOverviewResponse;
import com.seatflow.room.service.PublicOverviewService;
import lombok.RequiredArgsConstructor;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

/**
 * 登录页看的今日余量。故意不带令牌也能读：只暴露房间名、开放时间和时段余量，
 * 这些内容本来就贴在自习室门口。写入路径仍然全部需要鉴权。
 */
@RestController
@RequestMapping("/api/public")
@RequiredArgsConstructor
public class PublicOverviewController {

    private final PublicOverviewService publicOverviewService;

    @GetMapping("/overview")
    public Result<PublicOverviewResponse> overview() {
        return Result.success(publicOverviewService.today());
    }
}
