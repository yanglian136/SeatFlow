package com.seatflow.room.service;

import com.baomidou.mybatisplus.core.conditions.query.LambdaQueryWrapper;
import com.seatflow.entity.TimeSlot;
import com.seatflow.mapper.TimeSlotMapper;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.dao.DataAccessException;
import org.springframework.data.redis.core.StringRedisTemplate;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Service;

import java.time.Duration;
import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.ZoneId;
import java.util.List;

@Slf4j
@Service
@RequiredArgsConstructor
public class CacheReconciliationService {

    private static final ZoneId ZONE = ZoneId.of("Asia/Shanghai");
    private static final int BATCH_SIZE = 1000;

    private final TimeSlotMapper timeSlotMapper;
    private final StringRedisTemplate redisTemplate;

    @Scheduled(fixedDelayString = "${seatflow.cache.reconcile-interval-ms:300000}")
    public void reconcile() {
        List<TimeSlot> slots = timeSlotMapper.selectList(new LambdaQueryWrapper<TimeSlot>()
                .ge(TimeSlot::getSlotDate, LocalDate.now(ZONE))
                .orderByAsc(TimeSlot::getSlotDate)
                .orderByAsc(TimeSlot::getStartTime)
                .last("LIMIT " + BATCH_SIZE));
        int checked = 0;
        int fixed = 0;
        for (TimeSlot slot : slots) {
            String key = SlotRemainCache.KEY_PREFIX + slot.getId();
            try {
                String cached = redisTemplate.opsForValue().get(key);
                if (cached == null) {
                    continue;
                }
                checked++;
                int cachedValue = Integer.parseInt(cached);
                int dbValue = slot.getRemaining() == null ? 0 : slot.getRemaining();
                if (cachedValue != dbValue) {
                    redisTemplate.opsForValue().set(key, String.valueOf(dbValue), ttlFor(slot));
                    fixed++;
                    log.warn("Slot {} remain mismatch: redis={}, db={}; cache corrected",
                            slot.getId(), cachedValue, dbValue);
                }
            } catch (NumberFormatException exception) {
                redisTemplate.delete(key);
                log.warn("Slot {} remain cache value is not numeric; cache deleted", slot.getId());
            } catch (DataAccessException exception) {
                log.warn("Reconciliation skipped because Redis is unavailable: {}", exception.getMessage());
                return;
            }
        }
        if (checked > 0) {
            log.info("Slot remain reconciliation checked {} slot(s), corrected {}", checked, fixed);
        }
    }

    private Duration ttlFor(TimeSlot slot) {
        LocalDateTime boundary = LocalDateTime.of(slot.getSlotDate(), slot.getEndTime()).plusHours(1);
        Duration ttl = Duration.between(LocalDateTime.now(ZONE), boundary);
        return ttl.isNegative() || ttl.isZero() ? Duration.ofMinutes(5) : ttl;
    }
}
