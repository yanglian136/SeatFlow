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
 * Integration-only clock. Two modes, both anchored to a safe hour of the current date
 * (TEST_CLOCK_LOCAL_TIME, default 10:00 Asia/Shanghai) so the historical 23:20-23:59 window in
 * which a near-start slot cannot fit before the room's 23:59 close simply does not exist:
 *
 *   frozen (default) - a fixed instant at the target hour; nothing moves until a test calls
 *                      MutableClock.advance(...). Expiry/reminder cases use this to assert cause
 *                      and effect with no Thread.sleep at all, and the whole suite becomes
 *                      independent of real elapsed time (confirmed by a full-tier run).
 *   offset           - real time shifted to the target hour; keeps ticking, for the rare case that
 *                      wants wall-clock-like behaviour (TEST_CLOCK_MODE=offset).
 *
 * The bean's runtime type is MutableClock in both modes, so a test can autowire MutableClock and
 * advance it; the same body then runs unchanged under either mode. Setting
 * TEST_CLOCK_LOCAL_TIME=23:35 reproduces the old near-midnight failure on purpose - the
 * counterfactual that proves the suite's outcome depends on this bean, not on the host clock.
 */
@Configuration
@Profile("integration")
public class TestClockConfig {

    @Bean
    @Primary
    public MutableClock testClock() {
        String wanted = System.getenv().getOrDefault("TEST_CLOCK_LOCAL_TIME", "10:00");
        boolean frozen = !"offset".equalsIgnoreCase(System.getenv().getOrDefault("TEST_CLOCK_MODE", "frozen"));
        LocalTime target = LocalTime.parse(wanted);
        ZonedDateTime real = ZonedDateTime.now(ClockConfig.ZONE);
        ZonedDateTime shifted = LocalDate.now(ClockConfig.ZONE).atTime(target).atZone(ClockConfig.ZONE);
        MutableClock clock = frozen
                ? MutableClock.frozenAt(shifted.toInstant(), ClockConfig.ZONE)
                : MutableClock.ticking(Clock.offset(Clock.system(ClockConfig.ZONE), Duration.between(real, shifted)));
        System.out.println("integration clock: mode=" + (frozen ? "frozen" : "offset")
                + " target=" + wanted + " Asia/Shanghai (TEST_CLOCK_MODE / TEST_CLOCK_LOCAL_TIME)");
        return clock;
    }
}
