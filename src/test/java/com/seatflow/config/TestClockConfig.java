package com.seatflow.config;

import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.context.annotation.Primary;
import org.springframework.context.annotation.Profile;

import java.time.Clock;
import java.time.Duration;
import java.time.LocalDate;
import java.time.LocalTime;
import java.time.ZonedDateTime;

/**
 * Integration-only clock: real time shifted so that "now" always lands on a safe hour of the
 * current date (default 10:00 Asia/Shanghai, override with TEST_CLOCK_LOCAL_TIME=HH:mm).
 *
 * An OFFSET clock, not a frozen one: it keeps ticking, so sleeps, TTL durations and the expire
 * queue still behave like real elapsed time. Only the wall-clock hour moves, which is exactly the
 * variable that used to make nine integration tests fail between 23:20 and 23:59.
 *
 * Setting TEST_CLOCK_LOCAL_TIME=23:35 reproduces the old failure on purpose - it is the
 * counterfactual that proves the suite's outcome now depends on this bean and not on the host
 * clock. Durations are unaffected by the shift, so Redis/MySQL TTL semantics stay real.
 */
@Configuration
@Profile("integration")
public class TestClockConfig {

    @Bean
    @Primary
    public Clock testClock() {
        String wanted = System.getenv().getOrDefault("TEST_CLOCK_LOCAL_TIME", "10:00");
        LocalTime target = LocalTime.parse(wanted);
        ZonedDateTime real = ZonedDateTime.now(ClockConfig.ZONE);
        ZonedDateTime shifted = LocalDate.now(ClockConfig.ZONE).atTime(target).atZone(ClockConfig.ZONE);
        return Clock.offset(Clock.system(ClockConfig.ZONE), Duration.between(real, shifted));
    }
}
