package com.seatflow.auth.security;

import com.seatflow.common.exception.BusinessException;
import com.seatflow.common.exception.ErrorCode;
import com.seatflow.common.security.CurrentUser;
import com.seatflow.common.security.UserContext;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import org.springframework.mock.web.MockHttpServletRequest;
import org.springframework.mock.web.MockHttpServletResponse;

import java.time.Instant;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

class AuthInterceptorTest {

    private final TokenBlacklistService tokenBlacklistService = mock(TokenBlacklistService.class);

    @AfterEach
    void clearContext() {
        UserContext.clear();
    }

    private AuthInterceptor interceptor(JwtService jwtService) {
        return new AuthInterceptor(jwtService, tokenBlacklistService);
    }

    @Test
    void authenticatesBearerTokenAndClearsContext() {
        JwtService jwtService = mock(JwtService.class);
        when(jwtService.parseToken("valid")).thenReturn(new JwtPayload(
                new CurrentUser(7L, "20260007", 0), "jti-1", Instant.now().plusSeconds(60)));
        AuthInterceptor interceptor = interceptor(jwtService);
        MockHttpServletRequest request = new MockHttpServletRequest("GET", "/api/users/me");
        request.addHeader("Authorization", "Bearer valid");

        assertThat(interceptor.preHandle(request, new MockHttpServletResponse(), new Object())).isTrue();
        assertThat(UserContext.requireUserId()).isEqualTo(7L);
        assertThat(((JwtPayload) request.getAttribute(TokenBlacklistService.TOKEN_ATTRIBUTE)).jti()).isEqualTo("jti-1");
        verify(tokenBlacklistService).isRevoked("jti-1");
        interceptor.afterCompletion(request, new MockHttpServletResponse(), new Object(), null);
        assertThatThrownBy(UserContext::get).isInstanceOf(BusinessException.class);
    }

    @Test
    void rejectsRevokedTokenBeforeSettingContext() {
        JwtService jwtService = mock(JwtService.class);
        when(jwtService.parseToken("loggedout")).thenReturn(new JwtPayload(
                new CurrentUser(9L, "20260009", 0), "jti-9", Instant.now().plusSeconds(600)));
        when(tokenBlacklistService.isRevoked("jti-9")).thenReturn(true);
        AuthInterceptor interceptor = interceptor(jwtService);
        MockHttpServletRequest request = new MockHttpServletRequest("GET", "/api/users/me");
        request.addHeader("Authorization", "Bearer loggedout");

        assertThatThrownBy(() -> interceptor.preHandle(request, new MockHttpServletResponse(), new Object()))
                .isInstanceOfSatisfying(BusinessException.class,
                        exception -> assertThat(exception.getCode()).isEqualTo(10002));
        assertThatThrownBy(UserContext::get).isInstanceOf(BusinessException.class);
        assertThat(request.getAttribute(TokenBlacklistService.TOKEN_ATTRIBUTE)).isNull();
    }

    @Test
    void rejectsTokenWithoutIdBecauseItCannotBeRevoked() {
        JwtService jwtService = mock(JwtService.class);
        when(jwtService.parseToken("nojti")).thenReturn(new JwtPayload(
                new CurrentUser(10L, "20260010", 0), null, Instant.now().plusSeconds(600)));
        AuthInterceptor interceptor = interceptor(jwtService);
        MockHttpServletRequest request = new MockHttpServletRequest("GET", "/api/users/me");
        request.addHeader("Authorization", "Bearer nojti");

        assertThatThrownBy(() -> interceptor.preHandle(request, new MockHttpServletResponse(), new Object()))
                .isInstanceOfSatisfying(BusinessException.class,
                        exception -> assertThat(exception.getCode()).isEqualTo(10002));
        verify(tokenBlacklistService, never()).isRevoked(anyString());
    }

    @Test
    void keepsUnauthenticatedRequestsOffRedis() {
        AuthInterceptor interceptor = interceptor(mock(JwtService.class));
        MockHttpServletRequest request = new MockHttpServletRequest("GET", "/api/users/me");

        assertThatThrownBy(() -> interceptor.preHandle(request, new MockHttpServletResponse(), new Object()))
                .isInstanceOf(BusinessException.class);
        verify(tokenBlacklistService, never()).isRevoked(anyString());
    }

    @Test
    void rejectsMissingAuthorization() {
        AuthInterceptor interceptor = interceptor(mock(JwtService.class));
        MockHttpServletRequest request = new MockHttpServletRequest("GET", "/api/users/me");

        assertThatThrownBy(() -> interceptor.preHandle(request, new MockHttpServletResponse(), new Object()))
                .isInstanceOfSatisfying(BusinessException.class,
                        exception -> assertThat(exception.getCode()).isEqualTo(10002));
    }

    @Test
    void rejectsInvalidToken() {
        JwtService jwtService = mock(JwtService.class);
        when(jwtService.parseToken("bad")).thenThrow(new BusinessException(ErrorCode.UNAUTHORIZED));
        AuthInterceptor interceptor = interceptor(jwtService);
        MockHttpServletRequest request = new MockHttpServletRequest("GET", "/api/users/me");
        request.addHeader("Authorization", "Bearer bad");

        assertThatThrownBy(() -> interceptor.preHandle(request, new MockHttpServletResponse(), new Object()))
                .isInstanceOfSatisfying(BusinessException.class,
                        exception -> assertThat(exception.getCode()).isEqualTo(10002));
    }

    @Test
    void blocksStudentFromAdminPath() {
        JwtService jwtService = mock(JwtService.class);
        when(jwtService.parseToken("student")).thenReturn(new JwtPayload(
                new CurrentUser(8L, "20260008", 0), "jti-2", Instant.now().plusSeconds(60)));
        AuthInterceptor interceptor = interceptor(jwtService);
        MockHttpServletRequest request = new MockHttpServletRequest("GET", "/api/admin/rooms");
        request.addHeader("Authorization", "Bearer student");

        assertThatThrownBy(() -> interceptor.preHandle(request, new MockHttpServletResponse(), new Object()))
                .isInstanceOfSatisfying(BusinessException.class,
                        exception -> assertThat(exception.getCode()).isEqualTo(10004));
        assertThatThrownBy(UserContext::get).isInstanceOf(BusinessException.class);
    }

    @Test
    void allowsAdminOnAdminPath() {
        JwtService jwtService = mock(JwtService.class);
        when(jwtService.parseToken("admin")).thenReturn(new JwtPayload(
                new CurrentUser(1L, "admin", 1), "jti-3", Instant.now().plusSeconds(60)));
        AuthInterceptor interceptor = interceptor(jwtService);
        MockHttpServletRequest request = new MockHttpServletRequest("GET", "/api/admin/rooms");
        request.addHeader("Authorization", "Bearer admin");

        assertThat(interceptor.preHandle(request, new MockHttpServletResponse(), new Object())).isTrue();
        assertThat(UserContext.get().isAdmin()).isTrue();
    }

    @Test
    void allowsCorsPreflightWithoutToken() {
        AuthInterceptor interceptor = interceptor(mock(JwtService.class));
        MockHttpServletRequest request = new MockHttpServletRequest("OPTIONS", "/api/users/me");

        assertThat(interceptor.preHandle(request, new MockHttpServletResponse(), new Object())).isTrue();
        verify(tokenBlacklistService, never()).isRevoked(anyString());
    }
}
