package com.seatflow.reservation;

import com.fasterxml.jackson.databind.JsonNode;
import com.seatflow.reservation.service.ReservationExpireService;
import com.seatflow.reservation.service.ReservationRedisService;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;

import java.time.LocalDate;
import java.time.LocalTime;

import static org.assertj.core.api.Assertions.assertThat;

class ReservationExpireIT extends ReservationTestSupport {

    @Autowired
    private ReservationExpireService expireService;

    @Test
    void delayQueueExpiresDueReservationAndRecordsViolation() throws Exception {
        ExpiryFixture fixture = nearStartFixture();
        long reservationId = fixture.reservationId();
        long userId = userId(fixture.studentToken());

        jdbcTemplate.update("UPDATE reservation SET expire_at = ? WHERE id = ?",
                java.time.LocalDateTime.now(clock).minusSeconds(1), reservationId);
        redisTemplate.opsForZSet().add(ReservationRedisService.EXPIRE_QUEUE,
                String.valueOf(reservationId), clock.millis() - 1000);

        expireService.pollDelayQueue();

        assertExpired(fixture, userId, reservationId);
    }

    @Test
    void databaseScanCatchesReservationWhenQueueEntryIsMissing() throws Exception {
        ExpiryFixture fixture = nearStartFixture();
        long reservationId = fixture.reservationId();
        long userId = userId(fixture.studentToken());

        jdbcTemplate.update("UPDATE reservation SET expire_at = ? WHERE id = ?",
                java.time.LocalDateTime.now(clock).minusSeconds(1), reservationId);
        redisTemplate.opsForZSet().remove(ReservationRedisService.EXPIRE_QUEUE, String.valueOf(reservationId));

        for (int i = 0; i < 40; i++) {
            Integer status = jdbcTemplate.queryForObject(
                    "SELECT status FROM reservation WHERE id = ?", Integer.class, reservationId);
            if (Integer.valueOf(3).equals(status)) {
                break;
            }
            Thread.sleep(250);
        }

        assertExpired(fixture, userId, reservationId);
    }

    private ExpiryFixture nearStartFixture() throws Exception {
        String admin = adminToken();
        LocalDate today = LocalDate.now(ZONE);
        long roomId = createRoom(admin, uniqueRoomName(ROOM_PREFIX));
        LocalTime start = nearStartTime();
        batchSlots(admin, roomId, today, start, start.plusMinutes(30), 30, 5);
        long slotId = slotIds(roomId, today).get(0);
        String student = registerAndLogin(USER_PREFIX);
        JsonNode created = createReservationSuccess(student, slotId);
        return new ExpiryFixture(student, slotId, created.path("reservationId").asLong());
    }

    private void assertExpired(ExpiryFixture fixture, long userId, long reservationId) throws InterruptedException {
        Integer status = null;
        String cachedRemaining = null;
        for (int i = 0; i < 40; i++) {
            status = jdbcTemplate.queryForObject(
                    "SELECT status FROM reservation WHERE id = ?", Integer.class, reservationId);
            cachedRemaining = redisTemplate.opsForValue().get(remainKey(fixture.slotId()));
            if (Integer.valueOf(3).equals(status) && "5".equals(cachedRemaining)) {
                break;
            }
            Thread.sleep(250);
        }
        assertThat(status).isEqualTo(3);
        assertThat(jdbcTemplate.queryForObject(
                "SELECT remaining FROM time_slot WHERE id = ?", Integer.class, fixture.slotId())).isEqualTo(5);
        assertThat(cachedRemaining).isEqualTo("5");
        assertThat(jdbcTemplate.queryForObject(
                "SELECT COUNT(*) FROM violation WHERE reservation_id = ?", Long.class, reservationId)).isEqualTo(1);
        assertThat(jdbcTemplate.queryForObject(
                "SELECT violation_count FROM `user` WHERE id = ?", Integer.class, userId)).isEqualTo(1);
        assertThat(redisTemplate.hasKey(ReservationRedisService.duplicateKey(userId, fixture.slotId()))).isFalse();
        assertThat(redisTemplate.opsForValue().get(ReservationRedisService.pendingKey(userId))).isEqualTo("0");
    }

    private record ExpiryFixture(String studentToken, long slotId, long reservationId) {
    }
}
