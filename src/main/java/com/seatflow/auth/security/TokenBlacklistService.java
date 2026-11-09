package com.seatflow.auth.security;

import com.seatflow.common.exception.BusinessException;
import com.seatflow.common.exception.ErrorCode;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.dao.DataAccessException;
import org.springframework.data.redis.core.StringRedisTemplate;
import org.springframework.stereotype.Service;

import java.time.Clock;
import java.time.Duration;
import java.time.Instant;

/**
 * Server-side revocation list for otherwise-valid JWTs. Entries expire with the token they
 * revoke, so the keyspace cannot grow without bound.
 */
@Slf4j
@Service
@RequiredArgsConstructor
public class TokenBlacklistService {

    /** Request attribute carrying the JwtPayload resolved by {@link AuthInterceptor}. */
    public static final String TOKEN_ATTRIBUTE = "seatflow.jwt.payload";

    public static final String KEY_PREFIX = "seatflow:token:blacklist:";

    /**
     * A revocation is kept at least this long after the token would have died anyway, so a
     * request racing the expiry cannot leave a deny entry that evaporates before the peer read it.
     */
    private static final Duration MIN_TTL = Duration.ofMinutes(5);

    private final StringRedisTemplate redisTemplate;
    private final Clock clock;

    public void revoke(String jti, Long userId, Instant expiresAt) {
        Duration ttl = Duration.between(clock.instant(), expiresAt);
        if (ttl.compareTo(MIN_TTL) < 0) {
            ttl = MIN_TTL;
        }
        try {
            redisTemplate.opsForValue().set(KEY_PREFIX + jti, String.valueOf(userId), ttl);
        } catch (DataAccessException exception) {
            log.error("Token revocation skipped because Redis is unavailable: {}", exception.getMessage());
            throw new BusinessException(ErrorCode.DEPENDENCY_UNAVAILABLE);
        }
    }

    public boolean isRevoked(String jti) {
        try {
            return Boolean.TRUE.equals(redisTemplate.hasKey(KEY_PREFIX + jti));
        } catch (DataAccessException exception) {
            // Fail closed: an unreadable denylist must not be read as "this token is still good".
            log.error("Token blacklist lookup failed because Redis is unavailable: {}", exception.getMessage());
            throw new BusinessException(ErrorCode.DEPENDENCY_UNAVAILABLE);
        }
    }
}
