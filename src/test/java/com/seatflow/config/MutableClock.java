package com.seatflow.config;

import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.ZoneId;
import java.util.concurrent.atomic.AtomicLong;

/**
 * A test clock the suite can push forward by hand, so expiry/reminder cases assert cause and
 * effect instead of sleeping until a real-time scheduler happens to notice.
 *
 * Two bases, chosen by TestClockConfig: a fixed instant (TEST_CLOCK_MODE=frozen, nothing moves
 * until a test advances it) or the system clock shifted to a safe hour (default, keeps ticking so
 * TTL durations and sleeps elsewhere still behave). Advancing adds to either base, which is what
 * lets one test body run in both modes.
 */
public final class MutableClock extends Clock {

    private final Clock base;
    private final boolean frozen;
    private final ZoneId zone;
    private final AtomicLong extraNanos = new AtomicLong();

    private MutableClock(Clock base, boolean frozen, ZoneId zone, long extraNanos) {
        this.base = base;
        this.frozen = frozen;
        this.zone = zone;
        this.extraNanos.set(extraNanos);
    }

    public static MutableClock ticking(Clock base) {
        return new MutableClock(base, false, base.getZone(), 0);
    }

    public static MutableClock frozenAt(Instant instant, ZoneId zone) {
        return new MutableClock(Clock.fixed(instant, zone), true, zone, 0);
    }

    public boolean isFrozen() {
        return frozen;
    }

    public void advance(Duration duration) {
        extraNanos.addAndGet(duration.toNanos());
    }

    @Override
    public ZoneId getZone() {
        return zone;
    }

    @Override
    public Clock withZone(ZoneId other) {
        return new MutableClock(base.withZone(other), frozen, other, extraNanos.get());
    }

    @Override
    public Instant instant() {
        return base.instant().plusNanos(extraNanos.get());
    }
}
