package com.seatflow.common.ratelimit;

import com.seatflow.common.exception.BusinessException;
import com.seatflow.common.security.CurrentUser;
import com.seatflow.common.security.UserContext;
import com.seatflow.config.RateLimitProperties;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import org.springframework.mock.web.MockHttpServletRequest;
import org.springframework.mock.web.MockHttpServletResponse;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyInt;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

class RateLimitInterceptorTest {

    @AfterEach
    void clearContext() {
        UserContext.clear();
    }

    @Test
    void rejectsLoginWhenLimitExceededAndSetsRetryAfter() {
        RateLimitService service = mock(RateLimitService.class);
        when(service.allow(anyString(), anyString(), anyInt(), any())).thenReturn(false);
        RateLimitProperties properties = new RateLimitProperties();
        RateLimitInterceptor interceptor = new RateLimitInterceptor(service, properties);
        MockHttpServletRequest request = new MockHttpServletRequest("POST", "/api/auth/login");
        MockHttpServletResponse response = new MockHttpServletResponse();

        assertThatThrownBy(() -> interceptor.preHandle(request, response, new Object()))
                .isInstanceOfSatisfying(BusinessException.class,
                        exception -> assertThat(exception.getCode()).isEqualTo(10005));
        assertThat(response.getHeader("Retry-After")).isEqualTo("60");
    }

    @Test
    void skipsWhenRateLimitDisabled() {
        RateLimitService service = mock(RateLimitService.class);
        RateLimitProperties properties = new RateLimitProperties();
        properties.setEnabled(false);
        RateLimitInterceptor interceptor = new RateLimitInterceptor(service, properties);
        MockHttpServletRequest request = new MockHttpServletRequest("POST", "/api/auth/login");

        assertThat(interceptor.preHandle(request, new MockHttpServletResponse(), new Object())).isTrue();
    }

    @Test
    void usesAuthenticatedUserForReservationLimit() {
        RateLimitService service = mock(RateLimitService.class);
        when(service.allow(eq("reservation"), eq("7"), eq(10), any())).thenReturn(false);
        RateLimitInterceptor interceptor = new RateLimitInterceptor(service, new RateLimitProperties());
        UserContext.set(new CurrentUser(7L, "20260007", 0));
        MockHttpServletRequest request = new MockHttpServletRequest("POST", "/api/reservations");

        assertThatThrownBy(() -> interceptor.preHandle(request, new MockHttpServletResponse(), new Object()))
                .isInstanceOf(BusinessException.class);
        verify(service).allow(eq("reservation"), eq("7"), eq(10), any());
    }
}
