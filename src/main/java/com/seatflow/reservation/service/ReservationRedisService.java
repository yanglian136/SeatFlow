package com.seatflow.reservation.service;

import com.seatflow.config.ReservationProperties;
import com.seatflow.entity.TimeSlot;
import com.seatflow.mapper.ReservationMapper;
import com.seatflow.room.service.SlotRemainCache;
import io.micrometer.core.instrument.MeterRegistry;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.dao.DataAccessException;
import org.springframework.data.redis.core.StringRedisTemplate;
import org.springframework.data.redis.core.script.DefaultRedisScript;
import org.springframework.stereotype.Service;

import java.time.Clock;
import java.time.Duration;
import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.ZoneId;
import java.util.ArrayList;
import java.util.List;
import java.util.Set;
import java.util.concurrent.TimeUnit;
import java.util.function.Supplier;

@Slf4j
@Service
@RequiredArgsConstructor
public class ReservationRedisService {

    public static final String EXPIRE_QUEUE = "seatflow:reserve:expire:queue";
    private static final String DUP_PREFIX = "seatflow:user:dup:";
    private static final String DAILY_PREFIX = "seatflow:user:daily:";
    private static final String PENDING_PREFIX = "seatflow:user:pending:";
    private static final ZoneId ZONE = ZoneId.of("Asia/Shanghai");

    private final Clock clock;

    private static final DefaultRedisScript<Long> FAST_RESERVE_SCRIPT = new DefaultRedisScript<>("""
            if redis.call('EXISTS', KEYS[2]) == 1 then return -1 end
            local remain = redis.call('GET', KEYS[1])
            if not remain then return -3 end
            if tonumber(remain) <= 0 then return -2 end
            redis.call('DECR', KEYS[1])
            redis.call('SET', KEYS[2], '1', 'PX', ARGV[1])
            return 0
            """, Long.class);

    private static final DefaultRedisScript<Long> RESERVE_CAPACITY_SCRIPT = new DefaultRedisScript<>("""
            if redis.call('EXISTS', KEYS[2]) == 1 then return -1 end
            local remain = redis.call('GET', KEYS[1])
            if not remain then
              redis.call('SET', KEYS[1], ARGV[1], 'NX', 'PX', ARGV[2])
              remain = redis.call('GET', KEYS[1])
            end
            if not remain or tonumber(remain) <= 0 then return -2 end
            redis.call('DECR', KEYS[1])
            redis.call('SET', KEYS[2], '1', 'PX', ARGV[3])
            return tonumber(remain) - 1
            """, Long.class);

    private static final DefaultRedisScript<Long> RESERVE_QUOTA_SCRIPT = new DefaultRedisScript<>("""
            local daily = redis.call('GET', KEYS[1])
            if not daily then
              redis.call('SET', KEYS[1], '0', 'NX', 'PX', ARGV[3])
              daily = redis.call('GET', KEYS[1])
            end
            if tonumber(daily) >= tonumber(ARGV[1]) then return -3 end
            local pending = redis.call('GET', KEYS[2])
            if not pending then
              redis.call('SET', KEYS[2], '0', 'NX', 'PX', ARGV[4])
              pending = redis.call('GET', KEYS[2])
            end
            if tonumber(pending) >= tonumber(ARGV[2]) then return -4 end
            redis.call('INCR', KEYS[1])
            redis.call('INCR', KEYS[2])
            return 0
            """, Long.class);

    private static final DefaultRedisScript<Long> RELEASE_CAPACITY_SCRIPT = new DefaultRedisScript<>("""
            local remain = redis.call('GET', KEYS[1])
            if remain and tonumber(remain) < tonumber(ARGV[1]) then redis.call('INCR', KEYS[1]) end
            redis.call('DEL', KEYS[2])
            return 1
            """, Long.class);

    private static final DefaultRedisScript<Long> FAST_RELEASE_SCRIPT = new DefaultRedisScript<>("""
            local remain = redis.call('GET', KEYS[1])
            if remain then redis.call('INCR', KEYS[1]) end
            redis.call('DEL', KEYS[2])
            return 1
            """, Long.class);

    private static final DefaultRedisScript<Long> COMPENSATE_SCRIPT = new DefaultRedisScript<>("""
            local remain = redis.call('GET', KEYS[1])
            if remain and tonumber(remain) < tonumber(ARGV[1]) then redis.call('INCR', KEYS[1]) end
            redis.call('DEL', KEYS[2])
            local daily = redis.call('GET', KEYS[3])
            if daily and tonumber(daily) > 0 then redis.call('DECR', KEYS[3]) end
            local pending = redis.call('GET', KEYS[4])
            if pending and tonumber(pending) > 0 then redis.call('DECR', KEYS[4]) end
            return 1
            """, Long.class);

    // Cancelling releases `pending` but deliberately NOT the daily counter: 需求分析文档 §5.3 R2 says a
    // created reservation keeps counting for its slot date even after cancel/timeout/violation. Only
    // COMPENSATE_SCRIPT (a failed create) gives the daily slot back, because that request never
    // became a reservation. Adding a DECR of the daily key here would change the product rule.
    private static final DefaultRedisScript<Long> RELEASE_SCRIPT = new DefaultRedisScript<>("""
            local remain = redis.call('GET', KEYS[1])
            if remain and tonumber(remain) < tonumber(ARGV[1]) then redis.call('INCR', KEYS[1]) end
            redis.call('DEL', KEYS[2])
            local pending = redis.call('GET', KEYS[3])
            if pending and tonumber(pending) > 0 then redis.call('DECR', KEYS[3]) end
            return 1
            """, Long.class);

    private static final DefaultRedisScript<Long> CHECKIN_SCRIPT = new DefaultRedisScript<>("""
            local pending = redis.call('GET', KEYS[1])
            if pending and tonumber(pending) > 0 then redis.call('DECR', KEYS[1]) end
            return 1
            """, Long.class);

    private final StringRedisTemplate redisTemplate;
    private final ReservationMapper reservationMapper;
    private final ReservationProperties properties;
    private final MeterRegistry meterRegistry;

    /**
     * Fast path used when the slot remain key is already warmed.
     * Returns: -1 duplicate, -2 no remaining, -3 cache not initialized, 0 success.
     */
    public long fastReserve(Long userId, Long slotId) {
        long start = System.nanoTime();
        try {
            Long result = redisTemplate.execute(FAST_RESERVE_SCRIPT,
                    List.of(remainKey(slotId), duplicateKey(userId, slotId)),
                    String.valueOf(ttlMillis(pendingTtl())));
            return result == null ? -99 : result;
        } finally {
            meterRegistry.timer("seatflow.perf.redis_fast_reserve")
                    .record(System.nanoTime() - start, TimeUnit.NANOSECONDS);
        }
    }

    /**
     * Atomically reserves one capacity unit and the duplicate marker.
     * Returns: -1 duplicate, -2 no remaining, 0 success.
     */
    public long reserveCapacity(Long userId, TimeSlot slot) {
        Duration slotTtl = slotTtl(slot);
        Long result = redisTemplate.execute(RESERVE_CAPACITY_SCRIPT,
                List.of(remainKey(slot.getId()), duplicateKey(userId, slot.getId())),
                String.valueOf(slot.getRemaining() == null ? 0 : slot.getRemaining()),
                String.valueOf(ttlMillis(slotTtl)),
                String.valueOf(ttlMillis(slotTtl)));
        return result == null ? -99 : result;
    }

    /**
     * Checks and increments quota counters after capacity is reserved.
     * Returns: -3 daily limit, -4 pending limit, 0 success.
     */
    public long reserveQuota(Long userId, LocalDate slotDate) {
        String dailyKey = dailyKey(userId, slotDate);
        String pendingKey = pendingKey(userId);
        ensureCounter(dailyKey, () -> reservationMapper.countDailyBySlotDate(userId, slotDate),
                dailyTtl(slotDate));
        ensureCounter(pendingKey, () -> reservationMapper.countPending(userId), pendingTtl());
        Long result = redisTemplate.execute(RESERVE_QUOTA_SCRIPT,
                List.of(dailyKey, pendingKey),
                String.valueOf(properties.getDailyLimit()),
                String.valueOf(properties.getPendingLimit()),
                String.valueOf(ttlMillis(dailyTtl(slotDate))),
                String.valueOf(ttlMillis(pendingTtl())));
        return result == null ? -99 : result;
    }

    public void compensateCapacity(Long userId, TimeSlot slot) {
        try {
            redisTemplate.execute(RELEASE_CAPACITY_SCRIPT,
                    List.of(remainKey(slot.getId()), duplicateKey(userId, slot.getId())),
                    String.valueOf(slot.getCapacity()));
        } catch (DataAccessException exception) {
            log.warn("Failed to release reserved Redis capacity for user {} slot {}: {}",
                    userId, slot.getId(), exception.getMessage());
        }
    }

    public void compensateFastCapacity(Long userId, Long slotId) {
        try {
            redisTemplate.execute(FAST_RELEASE_SCRIPT,
                    List.of(remainKey(slotId), duplicateKey(userId, slotId)));
        } catch (DataAccessException exception) {
            log.warn("Failed to release fast-reserved Redis capacity for user {} slot {}: {}",
                    userId, slotId, exception.getMessage());
        }
    }

    public void compensateAfterCreate(Long userId, TimeSlot slot) {
        try {
            redisTemplate.execute(COMPENSATE_SCRIPT,
                    List.of(remainKey(slot.getId()), duplicateKey(userId, slot.getId()),
                            dailyKey(userId, slot.getSlotDate()), pendingKey(userId)),
                    String.valueOf(slot.getCapacity()));
        } catch (DataAccessException exception) {
            log.warn("Failed to compensate Redis after reservation failure for user {} slot {}: {}",
                    userId, slot.getId(), exception.getMessage());
        }
    }

    public void releaseAfterCancel(Long userId, TimeSlot slot, Long reservationId) {
        try {
            redisTemplate.execute(RELEASE_SCRIPT,
                    List.of(remainKey(slot.getId()), duplicateKey(userId, slot.getId()), pendingKey(userId)),
                    String.valueOf(slot.getCapacity()));
            removeExpire(reservationId);
        } catch (DataAccessException exception) {
            log.warn("Cancel committed but Redis sync failed for reservation {}: {}",
                    reservationId, exception.getMessage());
        }
    }

    public void afterCheckIn(Long userId, Long reservationId) {
        try {
            redisTemplate.execute(CHECKIN_SCRIPT, List.of(pendingKey(userId)));
            removeExpire(reservationId);
        } catch (DataAccessException exception) {
            log.warn("Check-in committed but Redis sync failed for reservation {}: {}",
                    reservationId, exception.getMessage());
        }
    }

    public void enqueueExpire(Long reservationId, LocalDateTime expireAt) {
        try {
            long score = expireAt.atZone(ZONE).toInstant().toEpochMilli();
            redisTemplate.opsForZSet().add(EXPIRE_QUEUE, String.valueOf(reservationId), score);
        } catch (DataAccessException exception) {
            log.warn("Failed to enqueue expiry for reservation {}; DB scan will handle it: {}",
                    reservationId, exception.getMessage());
        }
    }

    public void removeExpire(Long reservationId) {
        try {
            redisTemplate.opsForZSet().remove(EXPIRE_QUEUE, String.valueOf(reservationId));
        } catch (DataAccessException exception) {
            log.warn("Failed to remove reservation {} from expiry queue: {}",
                    reservationId, exception.getMessage());
        }
    }

    public List<Long> pollExpiredIds(int limit) {
        try {
            Set<String> members = redisTemplate.opsForZSet().rangeByScore(
                    EXPIRE_QUEUE, 0, clock.millis(), 0, limit);
            if (members == null || members.isEmpty()) {
                return List.of();
            }
            List<Long> result = new ArrayList<>(members.size());
            for (String member : members) {
                try {
                    result.add(Long.valueOf(member));
                } catch (NumberFormatException exception) {
                    redisTemplate.opsForZSet().remove(EXPIRE_QUEUE, member);
                }
            }
            return result;
        } catch (DataAccessException exception) {
            log.warn("Failed to poll expiry queue: {}", exception.getMessage());
            return List.of();
        }
    }

    public static String remainKey(Long slotId) {
        return SlotRemainCache.KEY_PREFIX + slotId;
    }

    public static String duplicateKey(Long userId, Long slotId) {
        return DUP_PREFIX + userId + ":" + slotId;
    }

    public static String dailyKey(Long userId, LocalDate slotDate) {
        return DAILY_PREFIX + userId + ":" + slotDate;
    }

    public static String pendingKey(Long userId) {
        return PENDING_PREFIX + userId;
    }

    private void ensureCounter(String key, Supplier<Long> databaseCount, Duration ttl) {
        if (Boolean.TRUE.equals(redisTemplate.hasKey(key))) {
            return;
        }
        long count = databaseCount.get();
        redisTemplate.opsForValue().setIfAbsent(key, String.valueOf(count), ttl);
    }

    private Duration dailyTtl(LocalDate slotDate) {
        return positive(Duration.between(LocalDateTime.now(clock),
                slotDate.plusDays(1).atStartOfDay(ZONE).plusMinutes(10)));
    }

    private Duration pendingTtl() {
        return Duration.ofDays(Math.max(properties.getAheadDays(), 1) + 1L);
    }

    private Duration slotTtl(TimeSlot slot) {
        LocalDateTime boundary = LocalDateTime.of(slot.getSlotDate(), slot.getEndTime()).plusHours(1);
        return positive(Duration.between(LocalDateTime.now(clock), boundary));
    }

    private Duration positive(Duration duration) {
        return duration.isNegative() || duration.isZero() ? Duration.ofMinutes(5) : duration;
    }

    private long ttlMillis(Duration duration) {
        return Math.max(60000L, duration.toMillis());
    }
}
