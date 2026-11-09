package com.seatflow.config;

import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;

import java.time.Clock;
import java.time.ZoneId;

/**
 * The single source of "what time is it" for business logic.
 *
 * Every service reads time through this bean instead of {@code LocalDateTime.now(ZONE)}, and the
 * mappers bind it as a parameter instead of calling SQL {@code NOW()}, so the whole application
 * agrees on one instant. That is what lets the integration suite run at any wall-clock hour: the
 * test profile supplies an offset clock (see TestClockConfig) and the 23:20-23:59 window in which a
 * near-start slot cannot fit before the room's 23:59 close simply stops existing.
 *
 * Deliberately NOT routed through here: the rate limiter's bucket arithmetic (real elapsed time by
 * definition, and disabled under the integration profile) and MySQL's own CURRENT_TIMESTAMP
 * defaults on created_at/updated_at, which are audit columns no business rule compares.
 */
@Configuration
public class ClockConfig {

    public static final ZoneId ZONE = ZoneId.of("Asia/Shanghai");

    @Bean
    public Clock seatflowClock() {
        return Clock.system(ZONE);
    }
}
