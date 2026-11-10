package com.seatflow.config;

import org.junit.jupiter.api.Test;

import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.ZoneId;

import static org.assertj.core.api.Assertions.assertThat;

class MutableClockTest {

    private static final ZoneId ZONE = ZoneId.of("Asia/Shanghai");

    @Test
    void frozenClockDoesNotTickUntilAdvanced() throws Exception {
        Instant start = Instant.parse("2026-11-09T02:00:00Z");
        MutableClock clock = MutableClock.frozenAt(start, ZONE);
        assertThat(clock.isFrozen()).isTrue();
        Thread.sleep(60);
        assertThat(clock.instant()).isEqualTo(start);
        clock.advance(Duration.ofMinutes(5));
        assertThat(clock.instant()).isEqualTo(start.plus(Duration.ofMinutes(5)));
        Thread.sleep(60);
        assertThat(clock.instant()).isEqualTo(start.plus(Duration.ofMinutes(5)));
    }

    @Test
    void tickingClockKeepsMovingAndAdvancingAddsOnTop() throws Exception {
        MutableClock clock = MutableClock.ticking(Clock.system(ZONE));
        assertThat(clock.isFrozen()).isFalse();
        Instant before = clock.instant();
        Thread.sleep(60);
        assertThat(clock.instant()).isAfter(before);
        clock.advance(Duration.ofHours(1));
        assertThat(clock.instant()).isAfter(before.plus(Duration.ofMinutes(59)));
    }

    @Test
    void withZoneKeepsTheInstantAndTheOffset() {
        Instant start = Instant.parse("2026-11-09T02:00:00Z");
        MutableClock clock = MutableClock.frozenAt(start, ZONE);
        clock.advance(Duration.ofMinutes(7));
        Clock utc = clock.withZone(ZoneId.of("UTC"));
        assertThat(utc.instant()).isEqualTo(start.plus(Duration.ofMinutes(7)));
        assertThat(utc.getZone()).isEqualTo(ZoneId.of("UTC"));
    }
}
