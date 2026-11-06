package com.seatflow.common.cache;

import org.junit.jupiter.api.Test;

import java.time.Instant;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.function.Supplier;

import static org.assertj.core.api.Assertions.assertThat;

class TimedSnapshotTest {

    private static final Instant T0 = Instant.parse("2026-11-06T04:00:00Z");

    private final AtomicInteger builds = new AtomicInteger();
    private final Supplier<String> loader = () -> "build-" + builds.incrementAndGet();

    @Test
    void aWindowOfZeroSharesNothing() {
        TimedSnapshot<String> snapshot = new TimedSnapshot<>(0);

        assertThat(snapshot.get(loader, T0)).isEqualTo("build-1");
        assertThat(snapshot.get(loader, T0)).isEqualTo("build-2");

        assertThat(snapshot.loads()).isEqualTo(2);
        assertThat(snapshot.hits()).isZero();
    }

    @Test
    void requestsInsideTheWindowAreAnsweredByOneBuild() {
        TimedSnapshot<String> snapshot = new TimedSnapshot<>(5);

        assertThat(snapshot.get(loader, T0)).isEqualTo("build-1");
        assertThat(snapshot.get(loader, T0.plusSeconds(1))).isEqualTo("build-1");
        assertThat(snapshot.get(loader, T0.plusSeconds(4))).isEqualTo("build-1");

        assertThat(snapshot.loads()).isEqualTo(1);
        assertThat(snapshot.hits()).isEqualTo(2);
    }

    @Test
    void theFirstRequestAfterTheWindowPaysForTheSweepAgain() {
        TimedSnapshot<String> snapshot = new TimedSnapshot<>(5);

        assertThat(snapshot.get(loader, T0)).isEqualTo("build-1");
        assertThat(snapshot.get(loader, T0.plusSeconds(6))).isEqualTo("build-2");

        assertThat(snapshot.loads()).isEqualTo(2);
    }

    @Test
    void theWindowBoundaryIsExclusive() {
        assertThat(TimedSnapshot.isFresh(T0, T0.plusSeconds(4), 5)).isTrue();
        assertThat(TimedSnapshot.isFresh(T0, T0.plusSeconds(5), 5)).isFalse();
    }

    @Test
    void aClockThatWentBackwardsDoesNotServeTheEntryForever() {
        assertThat(TimedSnapshot.isFresh(T0, T0.minusSeconds(1), 5)).isFalse();
    }

    @Test
    void noWindowIsEverFresh() {
        assertThat(TimedSnapshot.isFresh(T0, T0, 0)).isFalse();
        assertThat(TimedSnapshot.isFresh(T0, T0, -1)).isFalse();
    }
}
