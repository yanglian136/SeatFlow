package com.seatflow.common.ratelimit;

import com.seatflow.config.RateLimitProperties;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.dao.DataAccessException;
import org.springframework.data.redis.core.StringRedisTemplate;
import org.springframework.data.redis.core.script.DefaultRedisScript;
import org.springframework.stereotype.Service;

import java.time.Duration;
import java.util.List;

@Slf4j
@Service
@RequiredArgsConstructor
public class RateLimitService {

    private static final DefaultRedisScript<Long> COUNTER_SCRIPT = new DefaultRedisScript<>("""
            local count = redis.call('INCR', KEYS[1])
            if count == 1 then
              redis.call('PEXPIRE', KEYS[1], ARGV[1])
            end
            return count
            """, Long.class);

    private final StringRedisTemplate redisTemplate;
    private final RateLimitProperties properties;

    public boolean allow(String scope, String identity, int limit, Duration window) {
        if (!properties.isEnabled() || limit <= 0) {
            return true;
        }
        long bucket = System.currentTimeMillis() / Math.max(1, window.toMillis());
        String key = "seatflow:limit:" + scope + ":" + identity + ":" + bucket;
        try {
            Long count = redisTemplate.execute(COUNTER_SCRIPT, List.of(key),
                    String.valueOf(window.toMillis()));
            return count == null || count <= limit;
        } catch (DataAccessException exception) {
            log.warn("Rate limit skipped because Redis is unavailable: {}", exception.getMessage());
            return true;
        }
    }
}
