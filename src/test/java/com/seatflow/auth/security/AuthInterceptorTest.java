package com.seatflow.auth.security;

import com.seatflow.common.exception.BusinessException;
import com.seatflow.common.security.CurrentUser;
import com.seatflow.common.security.UserContext;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import org.springframework.mock.web.MockHttpServletRequest;
import org.springframework.mock.web.MockHttpServletResponse;

import java.time.Instant;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

class AuthInterceptorTest {

    @AfterEach
    void clearContext() {
        UserContext.clear();
    }

    @Test
    void authenticatesBearerTokenAndClearsContext() {
        JwtService jwtService = mock(JwtService.class);
        when(jwtService.parseToken("valid")).thenReturn(new JwtPayload(
                new CurrentUser(7L, "20260007", 0), "jti-1", Instant.now().plusSeconds(60)));
        AuthInterceptor interceptor = new AuthInterceptor(jwtService);
        MockHttpServletRequest request = new MockHttpServletRequest("GET", "/api/users/me");
        request.addHeader("Authorization", "Bearer valid");

        assertThat(interceptor.preHandle(request, new MockHttpServletResponse(), new Object())).isTrue();
        assertThat(UserContext.requireUserId()).isEqualTo(7L);
        interceptor.afterCompletion(request, new MockHttpServletResponse(), new Object(), null);
        assertThatThrownBy(UserContext::get).isInstanceOf(BusinessException.class);
    }

    @Test
    void rejectsMissingAuthorization() {
        AuthInterceptor interceptor = new AuthInterceptor(mock(JwtService.class));
        MockHttpServletRequest request = new MockHttpServletRequest("GET", "/api/users/me");

        assertThatThrownBy(() -> interceptor.preHandle(request, new MockHttpServletResponse(), new Object()))
                .isInstanceOfSatisfying(BusinessException.class,
                        exception -> assertThat(exception.getCode()).isEqualTo(10002));
    }

    @Test
    void rejectsInvalidToken() {
        JwtService jwtService = mock(JwtService.class);
        when(jwtService.parseToken("bad")).thenThrow(new BusinessException(
                com.seatflow.common.exception.ErrorCode.UNAUTHORIZED));
        AuthInterceptor interceptor = new AuthInterceptor(jwtService);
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
        AuthInterceptor interceptor = new AuthInterceptor(jwtService);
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
        AuthInterceptor interceptor = new AuthInterceptor(jwtService);
        MockHttpServletRequest request = new MockHttpServletRequest("GET", "/api/admin/rooms");
        request.addHeader("Authorization", "Bearer admin");

        assertThat(interceptor.preHandle(request, new MockHttpServletResponse(), new Object())).isTrue();
        assertThat(UserContext.get().isAdmin()).isTrue();
    }

    @Test
    void allowsCorsPreflightWithoutToken() {
        AuthInterceptor interceptor = new AuthInterceptor(mock(JwtService.class));
        MockHttpServletRequest request = new MockHttpServletRequest("OPTIONS", "/api/users/me");

        assertThat(interceptor.preHandle(request, new MockHttpServletResponse(), new Object())).isTrue();
    }
}
