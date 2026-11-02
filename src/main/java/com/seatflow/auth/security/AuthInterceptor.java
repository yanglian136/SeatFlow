package com.seatflow.auth.security;

import com.seatflow.common.exception.BusinessException;
import com.seatflow.common.exception.ErrorCode;
import com.seatflow.common.security.CurrentUser;
import com.seatflow.common.security.UserContext;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import org.springframework.http.HttpMethod;
import org.springframework.stereotype.Component;
import org.springframework.util.StringUtils;
import org.springframework.web.servlet.HandlerInterceptor;

@Component
public class AuthInterceptor implements HandlerInterceptor {

    private static final String BEARER_PREFIX = "Bearer ";

    private final JwtService jwtService;
    private final TokenBlacklistService tokenBlacklistService;
    private final SessionVersionService sessionVersionService;

    public AuthInterceptor(JwtService jwtService, TokenBlacklistService tokenBlacklistService,
                           SessionVersionService sessionVersionService) {
        this.jwtService = jwtService;
        this.tokenBlacklistService = tokenBlacklistService;
        this.sessionVersionService = sessionVersionService;
    }

    @Override
    public boolean preHandle(HttpServletRequest request, HttpServletResponse response, Object handler) {
        if (HttpMethod.OPTIONS.matches(request.getMethod())) {
            return true;
        }

        String authorization = request.getHeader("Authorization");
        if (authorization == null || !authorization.regionMatches(true, 0, BEARER_PREFIX, 0, BEARER_PREFIX.length())) {
            throw new BusinessException(ErrorCode.UNAUTHORIZED);
        }
        String token = authorization.substring(BEARER_PREFIX.length()).trim();
        if (token.isEmpty()) {
            throw new BusinessException(ErrorCode.UNAUTHORIZED);
        }

        JwtPayload payload = jwtService.parseToken(token);
        if (!StringUtils.hasText(payload.jti()) || tokenBlacklistService.isRevoked(payload.jti())) {
            throw new BusinessException(ErrorCode.UNAUTHORIZED);
        }
        if (sessionVersionService.isStale(payload)) {
            throw new BusinessException(ErrorCode.UNAUTHORIZED);
        }
        request.setAttribute(TokenBlacklistService.TOKEN_ATTRIBUTE, payload);

        String path = pathOf(request);
        if (payload.passwordChangeRequired() && !isAllowedWhilePasswordChangeRequired(path, request.getMethod())) {
            throw new BusinessException(ErrorCode.PASSWORD_CHANGE_REQUIRED);
        }
        CurrentUser user = payload.user();
        UserContext.set(user);

        if (isAdminPath(path) && !user.isAdmin()) {
            UserContext.clear();
            throw new BusinessException(ErrorCode.FORBIDDEN);
        }
        return true;
    }

    @Override
    public void afterCompletion(HttpServletRequest request, HttpServletResponse response, Object handler, Exception ex) {
        UserContext.clear();
    }

    /** A token issued before the password was changed stays restricted until the client logs in again. */
    private boolean isAllowedWhilePasswordChangeRequired(String path, String method) {
        if ("/api/auth/logout".equals(path)) {
            return HttpMethod.POST.matches(method);
        }
        if ("/api/users/me".equals(path)) {
            return HttpMethod.GET.matches(method);
        }
        return "/api/users/me/password".equals(path) && HttpMethod.PUT.matches(method);
    }

    private boolean isAdminPath(String path) {
        return path.equals("/api/admin") || path.startsWith("/api/admin/");
    }

    private String pathOf(HttpServletRequest request) {
        String path = request.getRequestURI();
        String contextPath = request.getContextPath();
        if (contextPath != null && !contextPath.isEmpty() && path.startsWith(contextPath)) {
            path = path.substring(contextPath.length());
        }
        return path;
    }
}
