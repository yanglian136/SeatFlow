package com.seatflow.reservation;

import java.time.LocalTime;

/**
 * The "a slot that starts soon" fixture, as a pure function of the current wall-clock time.
 *
 * Extracted because the previous inline guard was wrong in a way that only shows up between 23:20
 * and 23:59: it checked `start.plusMinutes(30).isBefore(23:59)`, and LocalTime wraps, so a 23:40
 * start produced an end of 00:10 which *is* before 23:59. The guard passed, the fixture posted
 * startTime=23:40 / endTime=00:10, and nine integration tests failed with
 * `30014 时长、容量或起止时间不合法` - a message that points at the product, not at the clock.
 *
 * A near-start slot genuinely cannot exist in that window: the room closes at 23:59 and the model
 * has no cross-midnight LocalTime range. So the honest behaviour is to refuse with an actionable
 * message rather than to emit an invalid payload.
 */
final class NearStartTime {

    static final LocalTime ROOM_CLOSE = LocalTime.of(23, 59);
    static final int LEAD_MINUTES = 10;
    static final int SLOT_MINUTES = 30;

    private NearStartTime() {
    }

    static LocalTime from(LocalTime now) {
        LocalTime start = now.plusMinutes(LEAD_MINUTES).withSecond(0).withNano(0);
        LocalTime end = start.plusMinutes(SLOT_MINUTES);
        // Two wrap tests, not one: `end.isBefore(start)` catches a 23:40 start whose end rolls to
        // 00:10, and `start.isBefore(now)` catches a 23:50 "now" whose *start* already rolled to
        // 00:00 - that one looks perfectly legal (00:00..00:30) but belongs to tomorrow, while every
        // caller passes today's date.
        if (start.isBefore(now) || end.isBefore(start) || end.isAfter(ROOM_CLOSE)) {
            throw new IllegalStateException(String.format(
                    "now=%s: a %d-minute slot starting at %s would end at %s, past the room's %s close. "
                            + "Re-run the integration suite before 23:20 or after 00:10 (Asia/Shanghai).",
                    now, SLOT_MINUTES, start, end, ROOM_CLOSE));
        }
        return start;
    }
}
