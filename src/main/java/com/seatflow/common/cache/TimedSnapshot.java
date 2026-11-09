package com.seatflow.common.cache;

import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.util.concurrent.atomic.AtomicLong;
import java.util.concurrent.atomic.AtomicReference;
import java.util.function.Supplier;

/**
 * One shared, short-lived snapshot of a value that is expensive to build and tolerably stale.
 *
 * Why this exists: the public board loops every room and reads every slot of today, and the login
 * page polls it every 30 seconds - per browser tab. Without a shared snapshot that is
 * "rooms x tabs" full sweeps; with one it is one sweep per window no matter how many tabs ask.
 * The price is stated where it is used: the board may be up to the window old.
 *
 * The window only buys something when it is strictly longer than the caller's own period. A tab that
 * asks every 30 seconds sees an expired snapshot at every poll while the window is 30 or under, so it
 * pays the full sweep exactly as before - the cache then only collapses requests that overlap in time.
 * That arithmetic is a test
 * ({@code TimedSnapshotTest#aWindowShorterThanThePollPeriodFoldsNothing}) and a static check
 * ({@code scripts/check-board-cadence.sh}), not a comment.
 *
 * A window of 0 disables caching entirely, which is what the integration profile uses so that a
 * test that books a seat sees it on the next read.
 */
public final class TimedSnapshot<T> {

    private final long windowSeconds;
    private final Clock clock;
    private final AtomicReference<Entry<T>> current = new AtomicReference<>();
    private final AtomicLong loads = new AtomicLong();
    private final AtomicLong hits = new AtomicLong();

    public TimedSnapshot(long windowSeconds, Clock clock) {
        this.windowSeconds = windowSeconds;
        this.clock = clock;
    }

    public T get(Supplier<T> loader) {
        return get(loader, clock.instant());
    }

    T get(Supplier<T> loader, Instant now) {
        if (windowSeconds <= 0) {
            loads.incrementAndGet();
            return loader.get();
        }
        Entry<T> entry = current.get();
        if (entry != null && isFresh(entry.generatedAt(), now, windowSeconds)) {
            hits.incrementAndGet();
            return entry.value();
        }
        T value = loader.get();
        loads.incrementAndGet();
        current.set(new Entry<>(value, now));
        return value;
    }

    /**
     * Pure so the boundary is a test instead of a comment: an entry born at {@code generatedAt} is
     * fresh while its age is strictly below the window, so a snapshot built at t and read at t+5s
     * with a 5 second window is already stale. A clock running backwards (NTP correction) must not
     * serve an entry forever either, so a negative age counts as stale.
     */
    static boolean isFresh(Instant generatedAt, Instant now, long windowSeconds) {
        if (windowSeconds <= 0) {
            return false;
        }
        Duration age = Duration.between(generatedAt, now);
        return !age.isNegative() && age.getSeconds() < windowSeconds;
    }

    public long loads() {
        return loads.get();
    }

    public long hits() {
        return hits.get();
    }

    public long windowSeconds() {
        return windowSeconds;
    }

    private record Entry<T>(T value, Instant generatedAt) {
    }
}
