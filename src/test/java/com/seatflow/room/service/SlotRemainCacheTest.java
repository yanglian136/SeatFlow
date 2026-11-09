package com.seatflow.room.service;

import com.seatflow.entity.TimeSlot;
import com.seatflow.mapper.TimeSlotMapper;
import io.micrometer.core.instrument.simple.SimpleMeterRegistry;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.mockito.Mock;
import org.mockito.junit.jupiter.MockitoExtension;
import org.springframework.data.redis.RedisConnectionFailureException;
import org.springframework.data.redis.core.StringRedisTemplate;
import org.springframework.data.redis.core.ValueOperations;

import java.time.Duration;
import java.time.LocalDate;
import java.time.LocalTime;
import java.util.Arrays;
import java.util.List;
import java.util.Map;

import static org.assertj.core.api.Assertions.assertThat;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyList;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

@ExtendWith(MockitoExtension.class)
class SlotRemainCacheTest {

    @Mock
    private StringRedisTemplate redisTemplate;

    @Mock
    private ValueOperations<String, String> valueOperations;

    @Mock
    private TimeSlotMapper timeSlotMapper;

    @Test
    void returnsCachedValuesAndInitializesMissingKeysFromDatabase() {
        when(redisTemplate.opsForValue()).thenReturn(valueOperations);
        when(valueOperations.multiGet(anyList())).thenReturn(Arrays.asList("7", null));
        SlotRemainCache cache = new SlotRemainCache(redisTemplate, timeSlotMapper, new SimpleMeterRegistry(), java.time.Clock.systemUTC());
        TimeSlot cached = slot(1L, 5);
        TimeSlot missing = slot(2L, 9);

        Map<Long, Integer> remaining = cache.getRemaining(List.of(cached, missing));

        assertThat(remaining).containsEntry(1L, 7).containsEntry(2L, 9);
        assertThat(cache.getHits()).isEqualTo(1);
        assertThat(cache.getMisses()).isEqualTo(1);
        assertThat(cache.getHitRate()).isEqualTo(0.5);
        verify(valueOperations).setIfAbsent(eq(SlotRemainCache.KEY_PREFIX + 2L), eq("9"), any(Duration.class));
    }

    @Test
    void fallsBackToDatabaseWhenRedisIsUnavailable() {
        when(redisTemplate.opsForValue()).thenReturn(valueOperations);
        when(valueOperations.multiGet(anyList())).thenThrow(new RedisConnectionFailureException("down"));
        SlotRemainCache cache = new SlotRemainCache(redisTemplate, timeSlotMapper, new SimpleMeterRegistry(), java.time.Clock.systemUTC());

        Map<Long, Integer> remaining = cache.getRemaining(List.of(slot(3L, 4)));

        assertThat(remaining).containsEntry(3L, 4);
    }

    private TimeSlot slot(long id, int remaining) {
        TimeSlot slot = new TimeSlot();
        slot.setId(id);
        slot.setSlotDate(LocalDate.now().plusDays(1));
        slot.setStartTime(LocalTime.of(8, 0));
        slot.setEndTime(LocalTime.of(10, 0));
        slot.setCapacity(10);
        slot.setRemaining(remaining);
        return slot;
    }
}
