package com.seatflow.reservation;

import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;

import java.time.LocalTime;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class NearStartTimeTest {

    @Test
    void ordinaryEveningTimeGivesATenMinuteLead() {
        assertThat(NearStartTime.from(LocalTime.of(22, 0))).isEqualTo(LocalTime.of(22, 10));
    }

    @Test
    void secondsAndNanosAreDroppedSoThePayloadIsStable() {
        assertThat(NearStartTime.from(LocalTime.of(22, 0, 37, 123_000_000)))
                .isEqualTo(LocalTime.of(22, 10));
    }

    @Test
    void theLastLegalStartEndsExactlyAtTheRoomClose() {
        // 23:19 + 10 = 23:29, + 30 = 23:59 == closeTime, which the product accepts.
        LocalTime start = NearStartTime.from(LocalTime.of(23, 19));
        assertThat(start).isEqualTo(LocalTime.of(23, 29));
        assertThat(start.plusMinutes(30)).isEqualTo(NearStartTime.ROOM_CLOSE);
    }

    @ParameterizedTest
    @ValueSource(strings = {"23:20", "23:30", "23:40", "23:50", "23:55", "23:59"})
    void refusesTheWindowWhereAThirtyMinuteSlotCannotFit(String now) {
        // 23:30 is the one that actually happened: start 23:40, end 00:10, and the old guard
        // `end.isBefore(23:59)` said yes because LocalTime had wrapped.
        assertThatThrownBy(() -> NearStartTime.from(LocalTime.parse(now)))
                .isInstanceOf(IllegalStateException.class)
                .hasMessageContaining("past the room's 23:59 close")
                .hasMessageContaining("Re-run the integration suite before 23:20 or after 00:10");
    }

    @Test
    void justAfterMidnightIsFineAgain() {
        assertThat(NearStartTime.from(LocalTime.of(0, 5))).isEqualTo(LocalTime.of(0, 15));
    }

    @Test
    void everyAcceptedStartFitsInsideTheRoomWindow() {
        for (int minute = 0; minute < 24 * 60; minute++) {
            LocalTime now = LocalTime.of(minute / 60, minute % 60);
            try {
                LocalTime start = NearStartTime.from(now);
                assertThat(start.plusMinutes(30)).isBeforeOrEqualTo(NearStartTime.ROOM_CLOSE);
                assertThat(start.plusMinutes(30)).isAfter(start);
            } catch (IllegalStateException expected) {
                // The refused window is 23:20..23:59; nothing else may be refused.
                assertThat(now).isBetween(LocalTime.of(23, 20), LocalTime.of(23, 59));
            }
        }
    }
}
