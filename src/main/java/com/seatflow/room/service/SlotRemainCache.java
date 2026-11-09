package com.seatflow.room.service;

import com.baomidou.mybatisplus.core.conditions.query.LambdaQueryWrapper;
import com.seatflow.entity.TimeSlot;
import com.seatflow.mapper.TimeSlotMapper;
import io.micrometer.core.instrument.Counter;
import io.micrometer.core.instrument.Gauge;
import io.micrometer.core.instrument.MeterRegistry;
import lombok.extern.slf4j.Slf4j;
import org.springframework.dao.DataAccessException;
import org.springframework.data.redis.core.StringRedisTemplate;
import org.springframework.stereotype.Component;

import java.time.Clock;
import java.time.Duration;
import java.time.LocalDateTime;
import java.time.ZoneId;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicLong;

@Slf4j
@Component
public class SlotRemainCache {

    public static final String KEY_PREFIX = "seatflow:slot:remain:";
    private final Clock clock;

    private final StringRedisTemplate redisTemplate;
    private final TimeSlotMapper timeSlotMapper;
    private final Counter hitMetric;
    private final Counter missMetric;

    private final AtomicLong hits = new AtomicLong();
    private final AtomicLong misses = new AtomicLong();

    public SlotRemainCache(StringRedisTemplate redisTemplate, TimeSlotMapper timeSlotMapper, MeterRegistry meterRegistry,
                           Clock clock) {
        this.redisTemplate = redisTemplate;
        this.timeSlotMapper = timeSlotMapper;
        this.clock = clock;
        this.hitMetric = meterRegistry.counter("seatflow.slot_remain.cache.hits");
        this.missMetric = meterRegistry.counter("seatflow.slot_remain.cache.misses");
        Gauge.builder("seatflow.slot_remain.cache.hit_rate", this, SlotRemainCache::getHitRate)
                .description("Slot remain cache hit ratio")
                .register(meterRegistry);
    }

    public Map<Long, Integer> getRemaining(List<TimeSlot> slots) {
        Map<Long, Integer> result = new LinkedHashMap<>();
        if (slots == null || slots.isEmpty()) {
            return result;
        }

        List<String> keys = slots.stream()
                .map(slot -> KEY_PREFIX + slot.getId())
                .toList();
        try {
            List<String> values = redisTemplate.opsForValue().multiGet(keys);
            for (int i = 0; i < slots.size(); i++) {
                TimeSlot slot = slots.get(i);
                String cached = values == null || i >= values.size() ? null : values.get(i);
                if (cached != null) {
                    try {
                        result.put(slot.getId(), Integer.parseInt(cached));
                        hits.incrementAndGet();
                        hitMetric.increment();
                        continue;
                    } catch (NumberFormatException exception) {
                        redisTemplate.delete(KEY_PREFIX + slot.getId());
                    }
                }
                misses.incrementAndGet();
                missMetric.increment();
                int remaining = slot.getRemaining() == null ? 0 : slot.getRemaining();
                result.put(slot.getId(), remaining);
                cacheRemaining(slot, remaining);
            }
        } catch (DataAccessException exception) {
            log.warn("Redis unavailable while reading slot remain, fallback to DB: {}", exception.getMessage());
            result.clear();
            for (TimeSlot slot : slots) {
                result.put(slot.getId(), slot.getRemaining() == null ? 0 : slot.getRemaining());
            }
            return result;
        }

        log.debug("Slot remain cache hits={}, misses={}, hitRate={}", getHits(), getMisses(), getHitRate());
        return result;
    }

    public void evictSlot(Long slotId) {
        if (slotId == null) {
            return;
        }
        try {
            redisTemplate.delete(KEY_PREFIX + slotId);
        } catch (DataAccessException exception) {
            log.warn("Failed to evict slot remain cache for slot {}: {}", slotId, exception.getMessage());
        }
    }

    public void evictRoom(Long roomId) {
        List<TimeSlot> slots = timeSlotMapper.selectList(new LambdaQueryWrapper<TimeSlot>()
                .select(TimeSlot::getId)
                .eq(TimeSlot::getRoomId, roomId));
        if (slots.isEmpty()) {
            return;
        }
        List<String> keys = slots.stream().map(slot -> KEY_PREFIX + slot.getId()).toList();
        try {
            redisTemplate.delete(keys);
        } catch (DataAccessException exception) {
            log.warn("Failed to evict room remain cache for room {}: {}", roomId, exception.getMessage());
        }
    }

    public long getHits() {
        return hits.get();
    }

    public long getMisses() {
        return misses.get();
    }

    public double getHitRate() {
        long total = hits.get() + misses.get();
        return total == 0 ? 0.0 : (double) hits.get() / total;
    }

    private void cacheRemaining(TimeSlot slot, int remaining) {
        Duration ttl = ttlFor(slot);
        redisTemplate.opsForValue().setIfAbsent(KEY_PREFIX + slot.getId(), String.valueOf(remaining), ttl);
    }

    private Duration ttlFor(TimeSlot slot) {
        LocalDateTime slotEnd = LocalDateTime.of(slot.getSlotDate(), slot.getEndTime()).plusHours(1);
        Duration ttl = Duration.between(LocalDateTime.now(clock), slotEnd);
        return ttl.isNegative() || ttl.isZero() ? Duration.ofMinutes(5) : ttl;
    }
}
