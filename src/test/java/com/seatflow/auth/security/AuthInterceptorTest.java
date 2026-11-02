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
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

class AuthInterceptorTest {

    private final TokenBlacklistService tokenBlacklistService = mock(TokenBlacklistService.class);
    private final SessionVersionService sessionVersionService = mock(SessionVersionService.class);

    @AfterEach
    void clearContext() {
        UserContext.clear();
    }

    private AuthInterceptor interceptor(JwtService jwtService) {
        return new AuthInterceptor(jwtService, tokenBlacklistService, sessionVersionService);
    }

    private JwtPayload payload(CurrentUser user, String jti) {
        return new JwtPayload(user, jti, Instant.now().plusSeconds(60), false, 3);
    }

    private JwtPayload restrictedPayload(CurrentUser user, String jti) {
        return new JwtPayload(user, jti, Instant.now().plusSeconds(60), true, 3);
    }

    private MockHttpServletRequest request(String method, String path, String token) {
        MockHttpServletRequest request = new MockHttpServletRequest(method, path);
        request.addHeader("Authorization", "Bearer " + token);
        return request;
    }

    @Test
    void authenticatesBearerTokenAndClearsContext() {
        JwtService jwtService = mock(JwtService.class);
        when(jwtService.parseToken("valid")).thenReturn(payload(new CurrentUser(7L, "20260007", 0), "jti-1"));
        AuthInterceptor interceptor = interceptor(jwtService);
        MockHttpServletRequest request = request("GET", "/api/users/me", "valid");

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
        when(jwtService.parseToken("loggedout")).thenReturn(payload(new CurrentUser(9L, "20260009", 0), "jti-9"));
        when(tokenBlacklistService.isRevoked("jti-9")).thenReturn(true);
        AuthInterceptor interceptor = interceptor(jwtService);
        MockHttpServletRequest request = request("GET", "/api/users/me", "loggedout");

        assertThatThrownBy(() -> interceptor.preHandle(request, new MockHttpServletResponse(), new Object()))
                .isInstanceOfSatisfying(BusinessException.class,
                        exception -> assertThat(exception.getCode()).isEqualTo(10002));
        assertThatThrownBy(UserContext::get).isInstanceOf(BusinessException.class);
        assertThat(request.getAttribute(TokenBlacklistService.TOKEN_ATTRIBUTE)).isNull();
    }

    @Test
    void rejectsTokenWithoutIdBecauseItCannotBeRevoked() {
        JwtService jwtService = mock(JwtService.class);
        when(jwtService.parseToken("nojti")).thenReturn(
                new JwtPayload(new CurrentUser(10L, "20260010", 0), null, Instant.now().plusSeconds(600), false, 0));
        AuthInterceptor interceptor = interceptor(jwtService);
        MockHttpServletRequest request = request("GET", "/api/users/me", "nojti");

        assertThatThrownBy(() -> interceptor.preHandle(request, new MockHttpServletResponse(), new Object()))
                .isInstanceOfSatisfying(BusinessException.class,
                        exception -> assertThat(exception.getCode()).isEqualTo(10002));
        verify(tokenBlacklistService, never()).isRevoked(anyString());
    }

    @Test
    void rejectsTokenWhoseSessionVersionIsOlder() {
        JwtService jwtService = mock(JwtService.class);
        CurrentUser user = new CurrentUser(11L, "20260011", 0);
        when(jwtService.parseToken("stale")).thenReturn(payload(user, "jti-11"));
        when(sessionVersionService.isStale(any(JwtPayload.class))).thenReturn(true);
        AuthInterceptor interceptor = interceptor(jwtService);
        MockHttpServletRequest request = request("GET", "/api/users/me", "stale");

        assertThatThrownBy(() -> interceptor.preHandle(request, new MockHttpServletResponse(), new Object()))
                .isInstanceOfSatisfying(BusinessException.class,
                        exception -> assertThat(exception.getCode()).isEqualTo(10002));
        assertThatThrownBy(UserContext::get).isInstanceOf(BusinessException.class);
    }

    @Test
    void whitelistCoversExactlyWhatTheChangePasswordScreenNeeds() {
        // Drift guard: the console's forced-change screen calls GET /api/users/me,
        // PUT /api/users/me/password and POST /api/auth/logout. Dropping any of them locks the
        // operator out of changing the password, and that failure only shows up at runtime.
        assertThat(AuthInterceptor.SELF_SERVICE_WHITELIST).containsExactlyInAnyOrder(
                "GET /api/users/me",
                "PUT /api/users/me/password",
                "POST /api/auth/logout");
    }

    @Test
    void pendingPasswordChangeOnlyAllowsSelfServicePasswordAndLogout() {
        JwtService jwtService = mock(JwtService.class);
        when(jwtService.parseToken("fresh")).thenReturn(restrictedPayload(new CurrentUser(5L, "admin", 1), "jti-5"));
        AuthInterceptor interceptor = interceptor(jwtService);

        assertThat(interceptor.preHandle(request("GET", "/api/users/me", "fresh"),
                new MockHttpServletResponse(), new Object())).isTrue();
        assertThat(interceptor.preHandle(request("PUT", "/api/users/me/password", "fresh"),
                new MockHttpServletResponse(), new Object())).isTrue();
        assertThat(interceptor.preHandle(request("POST", "/api/auth/logout", "fresh"),
                new MockHttpServletResponse(), new Object())).isTrue();
    }

    @Test
    void pendingPasswordChangeBlocksEverythingElse() {
        JwtService jwtService = mock(JwtService.class);
        when(jwtService.parseToken("fresh")).thenReturn(restrictedPayload(new CurrentUser(5L, "admin", 1), "jti-5"));
        AuthInterceptor interceptor = interceptor(jwtService);

        String[][] blocked = {
                {"GET", "/api/admin/rooms"},
                {"PUT", "/api/users/me"},
                {"GET", "/api/users/me/violations"},
                {"POST", "/api/reservations"}
        };
        for (String[] call : blocked) {
            assertThatThrownBy(() -> interceptor.preHandle(request(call[0], call[1], "fresh"),
                    new MockHttpServletResponse(), new Object()))
                    .as("%s %s", call[0], call[1])
                    .isInstanceOfSatisfying(BusinessException.class,
                            exception -> assertThat(exception.getCode()).isEqualTo(20006));
        }
        assertThatThrownBy(UserContext::get).isInstanceOf(BusinessException.class);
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
        MockHttpServletRequest request = request("GET", "/api/users/me", "bad");

        assertThatThrownBy(() -> interceptor.preHandle(request, new MockHttpServletResponse(), new Object()))
                .isInstanceOfSatisfying(BusinessException.class,
                        exception -> assertThat(exception.getCode()).isEqualTo(10002));
    }

    @Test
    void blocksStudentFromAdminPath() {
        JwtService jwtService = mock(JwtService.class);
        when(jwtService.parseToken("student")).thenReturn(payload(new CurrentUser(8L, "20260008", 0), "jti-2"));
        AuthInterceptor interceptor = interceptor(jwtService);
        MockHttpServletRequest request = request("GET", "/api/admin/rooms", "student");

        assertThatThrownBy(() -> interceptor.preHandle(request, new MockHttpServletResponse(), new Object()))
                .isInstanceOfSatisfying(BusinessException.class,
                        exception -> assertThat(exception.getCode()).isEqualTo(10004));
        assertThatThrownBy(UserContext::get).isInstanceOf(BusinessException.class);
    }

    @Test
    void allowsAdminOnAdminPath() {
        JwtService jwtService = mock(JwtService.class);
        when(jwtService.parseToken("admin")).thenReturn(payload(new CurrentUser(1L, "admin", 1), "jti-3"));
        AuthInterceptor interceptor = interceptor(jwtService);
        MockHttpServletRequest request = request("GET", "/api/admin/rooms", "admin");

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
