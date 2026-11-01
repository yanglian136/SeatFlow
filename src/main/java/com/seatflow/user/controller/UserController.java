package com.seatflow.user.controller;

import com.seatflow.common.api.Result;
import com.seatflow.common.security.UserContext;
import com.seatflow.user.dto.ChangePasswordRequest;
import com.seatflow.user.dto.UpdateProfileRequest;
import com.seatflow.user.dto.UserProfileResponse;
import com.seatflow.user.dto.ViolationSummaryResponse;
import com.seatflow.user.service.UserService;
import jakarta.validation.Valid;
import jakarta.validation.constraints.Max;
import jakarta.validation.constraints.Min;
import lombok.RequiredArgsConstructor;
import org.springframework.validation.annotation.Validated;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PutMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

@Validated
@RestController
@RequestMapping("/api/users")
@RequiredArgsConstructor
public class UserController {

    private final UserService userService;

    @GetMapping("/me")
    public Result<UserProfileResponse> me() {
        return Result.success(userService.getProfile(UserContext.requireUserId()));
    }

    @PutMapping("/me")
    public Result<UserProfileResponse> updateMe(@Valid @RequestBody UpdateProfileRequest request) {
        return Result.success(userService.updateProfile(UserContext.requireUserId(), request));
    }

    @PutMapping("/me/password")
    public Result<Void> changePassword(@Valid @RequestBody ChangePasswordRequest request) {
        userService.changePassword(UserContext.requireUserId(), request);
        return Result.success();
    }

    @GetMapping("/me/violations")
    public Result<ViolationSummaryResponse> myViolations(
            @RequestParam(defaultValue = "1") @Min(value = 1, message = "page 最小为 1") long page,
            @RequestParam(defaultValue = "10") @Min(value = 1, message = "size 最小为 1")
            @Max(value = 50, message = "size 最大为 50") long size) {
        return Result.success(userService.getViolations(UserContext.requireUserId(), page, size));
    }
}
