package com.seatflow.auth.security;

import com.seatflow.common.exception.BusinessException;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.mockito.ArgumentCaptor;
import org.mockito.Mock;
import org.mockito.junit.jupiter.MockitoExtension;
import org.springframework.data.redis.RedisConnectionFailureException;
import org.springframework.data.redis.core.StringRedisTemplate;
import org.springframework.data.redis.core.ValueOperations;

import java.time.Duration;
import java.time.Instant;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.doThrow;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

@ExtendWith(MockitoExtension.class)
class TokenBlacklistServiceTest {

    @Mock
    private StringRedisTemplate redisTemplate;

    @Mock
    private ValueOperations<String, String> valueOperations;

    private TokenBlacklistService service() {
        return new TokenBlacklistService(redisTemplate, java.time.Clock.systemUTC());
    }

    @Test
    void revokeStoresTheJtiWithTheTokensRemainingLifetime() {
        when(redisTemplate.opsForValue()).thenReturn(valueOperations);

        service().revoke("jti-1", 42L, Instant.now().plusSeconds(3600));

        ArgumentCaptor<Duration> ttl = ArgumentCaptor.forClass(Duration.class);
        verify(valueOperations).set(eq("seatflow:token:blacklist:jti-1"), eq("42"), ttl.capture());
        assertThat(ttl.getValue()).isBetween(Duration.ofSeconds(3595), Duration.ofSeconds(3601));
    }

    @Test
    void revokeKeepsATinyFloorSoAnAlmostExpiredTokenStaysDenied() {
        when(redisTemplate.opsForValue()).thenReturn(valueOperations);

        service().revoke("jti-2", 42L, Instant.now().minusSeconds(30));

        ArgumentCaptor<Duration> ttl = ArgumentCaptor.forClass(Duration.class);
        verify(valueOperations).set(eq("seatflow:token:blacklist:jti-2"), eq("42"), ttl.capture());
        assertThat(ttl.getValue()).isEqualTo(Duration.ofMinutes(5));
    }

    @Test
    void isRevokedReadsTheSameKeyItWrites() {
        when(redisTemplate.hasKey("seatflow:token:blacklist:jti-3")).thenReturn(true);

        assertThat(service().isRevoked("jti-3")).isTrue();
    }

    @Test
    void unknownJtiIsNotRevoked() {
        when(redisTemplate.hasKey("seatflow:token:blacklist:jti-4")).thenReturn(false);

        assertThat(service().isRevoked("jti-4")).isFalse();
    }

    @Test
    void failsClosedWhenTheDenylistCannotBeRead() {
        when(redisTemplate.hasKey(any())).thenThrow(new RedisConnectionFailureException("down"));

        assertThatThrownBy(() -> service().isRevoked("jti-5"))
                .isInstanceOfSatisfying(BusinessException.class,
                        exception -> assertThat(exception.getCode()).isEqualTo(50002));
    }

    @Test
    void reportsFailureWhenRevocationCannotBeWritten() {
        when(redisTemplate.opsForValue()).thenReturn(valueOperations);
        doThrow(new RedisConnectionFailureException("down"))
                .when(valueOperations).set(any(), any(), any(Duration.class));

        assertThatThrownBy(() -> service().revoke("jti-6", 42L, Instant.now().plusSeconds(60)))
                .isInstanceOfSatisfying(BusinessException.class,
                        exception -> assertThat(exception.getCode()).isEqualTo(50002));
    }
}
