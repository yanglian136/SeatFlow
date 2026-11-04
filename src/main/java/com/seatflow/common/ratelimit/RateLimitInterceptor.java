package com.seatflow.common.ratelimit;

import com.seatflow.common.exception.BusinessException;
import com.seatflow.common.exception.ErrorCode;
import com.seatflow.common.security.UserContext;
import com.seatflow.config.RateLimitProperties;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import org.springframework.http.HttpMethod;
import org.springframework.stereotype.Component;
import org.springframework.web.servlet.HandlerInterceptor;

import java.time.Duration;

@Component
public class RateLimitInterceptor implements HandlerInterceptor {

    private final RateLimitService rateLimitService;
    private final RateLimitProperties properties;

    public RateLimitInterceptor(RateLimitService rateLimitService, RateLimitProperties properties) {
        this.rateLimitService = rateLimitService;
        this.properties = properties;
    }

    @Override
    public boolean preHandle(HttpServletRequest request, HttpServletResponse response, Object handler) {
        if (!properties.isEnabled() || HttpMethod.OPTIONS.matches(request.getMethod())) {
            return true;
        }
        String path = request.getRequestURI();
        String contextPath = request.getContextPath();
        if (contextPath != null && !contextPath.isEmpty() && path.startsWith(contextPath)) {
            path = path.substring(contextPath.length());
        }
        String method = request.getMethod();
        Rule rule = resolveRule(path, method, request);
        if (rule == null) {
            return true;
        }
        if (!rateLimitService.allow(rule.scope(), rule.identity(), rule.limit(), rule.window())) {
            response.setHeader("Retry-After", String.valueOf(Math.max(1, rule.window().toSeconds())));
            throw new BusinessException(ErrorCode.RATE_LIMITED);
        }
        return true;
    }

    private Rule resolveRule(String path, String method, HttpServletRequest request) {
        if (path.startsWith("/api/public/") && HttpMethod.GET.matches(method)) {
            return new Rule("public", clientIp(request), properties.getPublicPerMinute(), Duration.ofMinutes(1));
        }
        if (("/api/auth/login".equals(path) || "/api/auth/admin/login".equals(path))
                && HttpMethod.POST.matches(method)) {
            return new Rule("login", clientIp(request), properties.getLoginPerMinute(), Duration.ofMinutes(1));
        }
        if ("/api/auth/captcha".equals(path) && HttpMethod.GET.matches(method)) {
            return new Rule("captcha", clientIp(request), properties.getCaptchaPerMinute(), Duration.ofMinutes(1));
        }
        if ("/api/auth/register".equals(path) && HttpMethod.POST.matches(method)) {
            return new Rule("register", clientIp(request), properties.getRegisterPerHour(), Duration.ofHours(1));
        }
        if ("/api/reservations".equals(path) && HttpMethod.POST.matches(method)) {
            return new Rule("reservation", String.valueOf(UserContext.requireUserId()),
                    properties.getReservationPerMinute(), Duration.ofMinutes(1));
        }
        if (path.matches("/api/reservations/\\d+/checkin") && HttpMethod.POST.matches(method)) {
            return new Rule("checkin", String.valueOf(UserContext.requireUserId()),
                    properties.getCheckinPerMinute(), Duration.ofMinutes(1));
        }
        if (path.startsWith("/api/admin/")
                && !HttpMethod.GET.matches(method)
                && !HttpMethod.HEAD.matches(method)) {
            return new Rule("admin-write", String.valueOf(UserContext.requireUserId()),
                    properties.getAdminWritePerMinute(), Duration.ofMinutes(1));
        }
        return null;
    }

    private String clientIp(HttpServletRequest request) {
        String remoteAddr = request.getRemoteAddr();
        return remoteAddr == null || remoteAddr.isBlank() ? "unknown" : remoteAddr;
    }

    private record Rule(String scope, String identity, int limit, Duration window) {
    }
}
