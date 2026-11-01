package com.seatflow.auth.controller;

import com.seatflow.auth.dto.AdminLoginRequest;
import com.seatflow.auth.dto.CaptchaResponse;
import com.seatflow.auth.dto.LoginRequest;
import com.seatflow.auth.dto.LoginResponse;
import com.seatflow.auth.dto.RegisterRequest;
import com.seatflow.auth.security.JwtPayload;
import com.seatflow.auth.security.TokenBlacklistService;
import com.seatflow.auth.service.AuthService;
import com.seatflow.auth.service.CaptchaService;
import com.seatflow.common.api.Result;
import com.seatflow.user.dto.UserProfileResponse;
import jakarta.validation.Valid;
import lombok.RequiredArgsConstructor;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestAttribute;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

@RestController
@RequestMapping("/api/auth")
@RequiredArgsConstructor
public class AuthController {

    private final AuthService authService;
    private final CaptchaService captchaService;
    private final TokenBlacklistService tokenBlacklistService;

    @GetMapping("/captcha")
    public Result<CaptchaResponse> captcha() {
        return Result.success(captchaService.generate());
    }

    @PostMapping("/admin/login")
    public Result<LoginResponse> adminLogin(@Valid @RequestBody AdminLoginRequest request) {
        return Result.success(authService.loginAdmin(request));
    }

    @PostMapping("/register")
    public Result<UserProfileResponse> register(@Valid @RequestBody RegisterRequest request) {
        return Result.success(authService.register(request));
    }

    @PostMapping("/login")
    public Result<LoginResponse> login(@Valid @RequestBody LoginRequest request) {
        return Result.success(authService.login(request));
    }

    @PostMapping("/logout")
    public Result<Void> logout(@RequestAttribute(TokenBlacklistService.TOKEN_ATTRIBUTE) JwtPayload token) {
        tokenBlacklistService.revoke(token.jti(), token.user().id(), token.expiresAt());
        return Result.success();
    }
}
