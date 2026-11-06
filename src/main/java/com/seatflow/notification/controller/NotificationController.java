package com.seatflow.notification.controller;

import com.seatflow.common.api.PageResult;
import com.seatflow.common.api.Result;
import com.seatflow.common.security.UserContext;
import com.seatflow.notification.dto.MarkAllReadResponse;
import com.seatflow.notification.dto.NotificationResponse;
import com.seatflow.notification.service.NotificationService;
import jakarta.validation.constraints.Max;
import jakarta.validation.constraints.Min;
import lombok.RequiredArgsConstructor;
import org.springframework.validation.annotation.Validated;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

@Validated
@RestController
@RequestMapping("/api/notifications")
@RequiredArgsConstructor
public class NotificationController {

    private final NotificationService notificationService;

    @GetMapping("/my")
    public Result<PageResult<NotificationResponse>> my(
            @RequestParam(defaultValue = "false") boolean unreadOnly,
            @RequestParam(defaultValue = "1") @Min(value = 1, message = "page 最小为 1") long page,
            @RequestParam(defaultValue = "10") @Min(value = 1, message = "size 最小为 1")
            @Max(value = 50, message = "size 最大为 50") long size) {
        return Result.success(notificationService.list(UserContext.requireUserId(), unreadOnly, page, size));
    }

    @GetMapping("/unread-count")
    public Result<Long> unreadCount() {
        return Result.success(notificationService.unreadCount(UserContext.requireUserId()));
    }

    @PostMapping("/{id}/read")
    public Result<NotificationResponse> markRead(@PathVariable Long id) {
        return Result.success(notificationService.markRead(UserContext.requireUserId(), id));
    }

    @PostMapping("/read-all")
    public Result<MarkAllReadResponse> markAllRead() {
        return Result.success(new MarkAllReadResponse(
                notificationService.markAllRead(UserContext.requireUserId())));
    }
}
