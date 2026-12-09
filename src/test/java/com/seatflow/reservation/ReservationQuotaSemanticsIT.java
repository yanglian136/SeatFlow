package com.seatflow.reservation;

import com.fasterxml.jackson.databind.JsonNode;
import com.seatflow.mapper.ReservationMapper;
import com.seatflow.reservation.service.ReservationRedisService;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.http.HttpHeaders;
import org.springframework.http.MediaType;

import java.time.LocalDate;
import java.time.LocalTime;
import java.util.List;

import static org.assertj.core.api.Assertions.assertThat;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

/**
 * Locks the daily-quota rule of 需求分析文档 §5.3 R2 / FR-13: a reservation counts for its slot date
 * once it is created, and cancelling it (or letting it time out, or a violation) does NOT give that
 * count back; a rejected request counts for nothing.
 *
 * Why a dedicated test: the rule only exists as a comment on countDailyBySlotDate, and adding
 * `AND status = 0` there looks exactly like a bug fix. The Redis counter alone would hide that change
 * (cancel never decrements it), so these tests assert the SQL count directly AND drop the Redis daily
 * key so the next booking rebuilds it from the database.
 */
class ReservationQuotaSemanticsIT extends ReservationTestSupport {

    @Autowired
    private ReservationMapper reservationMapper;

    private record Fixture(String admin, LocalDate date, List<Long> slots, String student) {
    }

    private Fixture fixture() throws Exception {
        String admin = adminToken();
        LocalDate date = LocalDate.now(ZONE).plusDays(1);
        long roomId = createRoom(admin, uniqueRoomName(ROOM_PREFIX));
        batchSlots(admin, roomId, date, LocalTime.of(10, 0), LocalTime.of(14, 0), 60, 5);
        List<Long> slots = slotIds(roomId, date);
        assertThat(slots).hasSize(4);
        return new Fixture(admin, date, slots, registerAndLogin(USER_PREFIX));
    }

    private long book(String student, long slotId) throws Exception {
        return createReservationSuccess(student, slotId).path("reservationId").asLong();
    }

    private void cancel(String student, long reservationId) throws Exception {
        mockMvc.perform(post("/api/reservations/{id}/cancel", reservationId)
                        .header(HttpHeaders.AUTHORIZATION, bearer(student)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0))
                .andExpect(jsonPath("$.data.status").value(2))
                .andExpect(jsonPath("$.data.violationRecorded").value(false));
    }

    private void expectDailyLimit(String student, long slotId) throws Exception {
        mockMvc.perform(post("/api/reservations")
                        .header(HttpHeaders.AUTHORIZATION, bearer(student))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(reservationJson(slotId)))
                .andExpect(status().isConflict())
                .andExpect(jsonPath("$.code").value(30006));
    }

    @Test
    void cancelledBookingsKeepCountingTowardsTheDailyQuota() throws Exception {
        Fixture f = fixture();
        long userId = userId(f.student());
        for (int i = 0; i < 3; i++) {
            cancel(f.student(), book(f.student(), f.slots().get(i)));
        }

        // The rule itself: three cancelled reservations still count for that slot date.
        assertThat(reservationMapper.countDailyBySlotDate(userId, f.date())).isEqualTo(3);
        // The asymmetry is deliberate: cancelling releases the PENDING slot (RELEASE_SCRIPT decrements
        // pending) but never the DAILY one (需求分析文档 §5.3 R2 / FR-13). Do not "align" the two -
        // making cancel give the daily count back would turn the quota into "concurrent bookings",
        // which is what the pending limit already covers.
        assertThat(redisTemplate.opsForValue().get(ReservationRedisService.dailyKey(userId, f.date()))).isEqualTo("3");
        assertThat(redisTemplate.opsForValue().get(ReservationRedisService.pendingKey(userId))).isEqualTo("0");

        // Drop the counter so the next booking rebuilds it from the database, which is where a
        // `status = 0` filter would silently change the rule.
        redisTemplate.delete(ReservationRedisService.dailyKey(userId, f.date()));
        expectDailyLimit(f.student(), f.slots().get(3));
        assertThat(redisTemplate.opsForValue().get(ReservationRedisService.dailyKey(userId, f.date()))).isEqualTo("3");
    }

    @Test
    void aRejectedDuplicateDoesNotConsumeTheDailyQuota() throws Exception {
        Fixture f = fixture();
        long userId = userId(f.student());
        long first = book(f.student(), f.slots().get(0));

        mockMvc.perform(post("/api/reservations")
                        .header(HttpHeaders.AUTHORIZATION, bearer(f.student()))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(reservationJson(f.slots().get(0))))
                .andExpect(status().isConflict())
                .andExpect(jsonPath("$.code").value(30005));
        assertThat(reservationMapper.countDailyBySlotDate(userId, f.date())).isEqualTo(1);

        book(f.student(), f.slots().get(1));
        cancel(f.student(), first);
        book(f.student(), f.slots().get(2));
        assertThat(reservationMapper.countDailyBySlotDate(userId, f.date())).isEqualTo(3);

        redisTemplate.delete(ReservationRedisService.dailyKey(userId, f.date()));
        expectDailyLimit(f.student(), f.slots().get(3));
    }
}
