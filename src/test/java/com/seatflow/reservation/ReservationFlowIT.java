package com.seatflow.reservation;

import com.fasterxml.jackson.databind.JsonNode;
import com.seatflow.reservation.service.ReservationRedisService;
import org.junit.jupiter.api.Test;
import org.springframework.http.HttpHeaders;
import org.springframework.http.MediaType;
import org.springframework.test.web.servlet.MvcResult;

import java.time.LocalDate;
import java.time.LocalTime;
import java.util.List;

import static org.assertj.core.api.Assertions.assertThat;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

class ReservationFlowIT extends ReservationTestSupport {

    @Test
    void createsReservationPersistsQuotasAndRejectsDuplicate() throws Exception {
        String admin = adminToken();
        long roomId = createRoom(admin, uniqueRoomName(ROOM_PREFIX));
        LocalDate date = LocalDate.now(ZONE).plusDays(1);
        batchSlots(admin, roomId, date, LocalTime.of(8, 0), LocalTime.of(12, 0), 60, 5);
        List<Long> slots = slotIds(roomId, date);
        assertThat(slots).hasSize(4);

        String student = registerAndLogin(USER_PREFIX);
        long slotId = slots.get(0);
        JsonNode created = createSuccess(student, slotId);
        long reservationId = created.path("reservationId").asLong();
        String checkinCode = created.path("checkinCode").asText();
        assertThat(checkinCode).hasSize(16);
        assertThat(created.path("status").asInt()).isZero();
        assertThat(created.path("checkinWindow").path("start").asText()).isNotBlank();
        assertThat(created.path("expireAt").asText()).isNotBlank();

        assertThat(jdbcTemplate.queryForObject(
                "SELECT remaining FROM time_slot WHERE id = ?", Integer.class, slotId)).isEqualTo(4);
        assertThat(redisTemplate.opsForValue().get(remainKey(slotId))).isEqualTo("4");
        assertThat(redisTemplate.opsForZSet().score(
                ReservationRedisService.EXPIRE_QUEUE, String.valueOf(reservationId))).isNotNull();
        long userId = userId(student);
        assertThat(redisTemplate.hasKey(ReservationRedisService.duplicateKey(userId, slotId))).isTrue();
        assertThat(redisTemplate.hasKey(ReservationRedisService.dailyKey(userId, date))).isTrue();
        assertThat(redisTemplate.hasKey(ReservationRedisService.pendingKey(userId))).isTrue();

        mockMvc.perform(post("/api/reservations")
                        .header(HttpHeaders.AUTHORIZATION, bearer(student))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(reservationJson(slotId)))
                .andExpect(status().isConflict())
                .andExpect(jsonPath("$.code").value(30005));

        assertThat(jdbcTemplate.queryForObject(
                "SELECT COUNT(*) FROM reservation WHERE slot_id = ?", Long.class, slotId)).isEqualTo(1);
        assertThat(redisTemplate.opsForValue().get(remainKey(slotId))).isEqualTo("4");

        mockMvc.perform(get("/api/reservations/my").header(HttpHeaders.AUTHORIZATION, bearer(student)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.total").value(1))
                .andExpect(jsonPath("$.data.records[0].reservationId").value(reservationId))
                .andExpect(jsonPath("$.data.records[0].status").value(0));
        mockMvc.perform(get("/api/reservations/{id}", reservationId)
                        .header(HttpHeaders.AUTHORIZATION, bearer(student)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.checkinCode").value(checkinCode));
    }

    @Test
    void enforcesPendingAndDailyLimitsAndReleasesOnCancel() throws Exception {
        String admin = adminToken();
        long roomId = createRoom(admin, uniqueRoomName(ROOM_PREFIX));
        LocalDate date = LocalDate.now(ZONE).plusDays(1);
        batchSlots(admin, roomId, date, LocalTime.of(8, 0), LocalTime.of(12, 0), 60, 10);
        List<Long> slots = slotIds(roomId, date);
        String student = registerAndLogin(USER_PREFIX);

        createSuccess(student, slots.get(0));
        createSuccess(student, slots.get(1));
        mockMvc.perform(post("/api/reservations")
                        .header(HttpHeaders.AUTHORIZATION, bearer(student))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(reservationJson(slots.get(2))))
                .andExpect(status().isConflict())
                .andExpect(jsonPath("$.code").value(30007));

        mockMvc.perform(post("/api/reservations/{id}/cancel", reservationId(student, slots.get(0)))
                        .header(HttpHeaders.AUTHORIZATION, bearer(student)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0))
                .andExpect(jsonPath("$.data.status").value(2))
                .andExpect(jsonPath("$.data.violationRecorded").value(false));

        long userId = userId(student);
        assertThat(jdbcTemplate.queryForObject(
                "SELECT remaining FROM time_slot WHERE id = ?", Integer.class, slots.get(0))).isEqualTo(10);
        assertThat(redisTemplate.opsForValue().get(remainKey(slots.get(0)))).isEqualTo("10");
        assertThat(redisTemplate.hasKey(ReservationRedisService.duplicateKey(userId, slots.get(0)))).isFalse();
        assertThat(redisTemplate.opsForValue().get(ReservationRedisService.pendingKey(userId))).isEqualTo("1");
        assertThat(redisTemplate.opsForValue().get(ReservationRedisService.dailyKey(userId, date))).isEqualTo("2");

        createSuccess(student, slots.get(2));
        mockMvc.perform(post("/api/reservations")
                        .header(HttpHeaders.AUTHORIZATION, bearer(student))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(reservationJson(slots.get(3))))
                .andExpect(status().isConflict())
                .andExpect(jsonPath("$.code").value(30006));

        mockMvc.perform(get("/api/reservations/my").header(HttpHeaders.AUTHORIZATION, bearer(student)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.total").value(3));
    }

    @Test
    void checksInInsideWindowAndRejectsEarlyOrRepeatedCheckIn() throws Exception {
        String admin = adminToken();
        LocalDate today = LocalDate.now(ZONE);
        long nearRoom = createRoom(admin, uniqueRoomName(ROOM_PREFIX));
        LocalTime nearStart = nearStartTime();
        batchSlots(admin, nearRoom, today, nearStart, nearStart.plusMinutes(30), 30, 5);
        long nearSlot = slotIds(nearRoom, today).get(0);

        LocalDate tomorrow = today.plusDays(1);
        long futureRoom = createRoom(admin, uniqueRoomName(ROOM_PREFIX));
        batchSlots(admin, futureRoom, tomorrow, LocalTime.of(8, 0), LocalTime.of(9, 0), 60, 5);
        long futureSlot = slotIds(futureRoom, tomorrow).get(0);

        String student = registerAndLogin(USER_PREFIX);
        JsonNode nearReservation = createSuccess(student, nearSlot);
        long nearReservationId = nearReservation.path("reservationId").asLong();
        String code = nearReservation.path("checkinCode").asText();

        mockMvc.perform(post("/api/reservations/{id}/checkin", nearReservationId)
                        .header(HttpHeaders.AUTHORIZATION, bearer(student))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(checkinJson("WRONGCODE")))
                .andExpect(status().isBadRequest())
                .andExpect(jsonPath("$.code").value(30012));

        mockMvc.perform(post("/api/reservations/{id}/checkin", nearReservationId)
                        .header(HttpHeaders.AUTHORIZATION, bearer(student))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(checkinJson(code)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.status").value(1));
        assertThat(jdbcTemplate.queryForObject(
                "SELECT COUNT(*) FROM check_in WHERE reservation_id = ?", Long.class, nearReservationId))
                .isEqualTo(1);

        mockMvc.perform(post("/api/reservations/{id}/checkin", nearReservationId)
                        .header(HttpHeaders.AUTHORIZATION, bearer(student))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(checkinJson(code)))
                .andExpect(status().isConflict())
                .andExpect(jsonPath("$.code").value(30013));

        mockMvc.perform(post("/api/reservations/{id}/cancel", nearReservationId)
                        .header(HttpHeaders.AUTHORIZATION, bearer(student)))
                .andExpect(status().isConflict())
                .andExpect(jsonPath("$.code").value(30010));

        JsonNode futureReservation = createSuccess(student, futureSlot);
        mockMvc.perform(post("/api/reservations/{id}/checkin", futureReservation.path("reservationId").asLong())
                        .header(HttpHeaders.AUTHORIZATION, bearer(student))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(checkinJson(futureReservation.path("checkinCode").asText())))
                .andExpect(status().isConflict())
                .andExpect(jsonPath("$.code").value(30011));
    }

    @Test
    void lateCancelRecordsViolationAndBansAfterThreshold() throws Exception {
        String admin = adminToken();
        LocalDate today = LocalDate.now(ZONE);
        long roomId = createRoom(admin, uniqueRoomName(ROOM_PREFIX));
        LocalTime start = nearStartTime();
        batchSlots(admin, roomId, today, start, start.plusMinutes(30), 30, 5);
        long slotId = slotIds(roomId, today).get(0);

        String student = registerAndLogin(USER_PREFIX);
        long userId = userId(student);
        jdbcTemplate.update("UPDATE `user` SET violation_count = 2 WHERE id = ?", userId);
        JsonNode created = createSuccess(student, slotId);
        long reservationId = created.path("reservationId").asLong();

        mockMvc.perform(post("/api/reservations/{id}/cancel", reservationId)
                        .header(HttpHeaders.AUTHORIZATION, bearer(student)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.status").value(2))
                .andExpect(jsonPath("$.data.violationRecorded").value(true))
                .andExpect(jsonPath("$.data.banned").value(true))
                .andExpect(jsonPath("$.data.banUntil").isNotEmpty());

        assertThat(jdbcTemplate.queryForObject(
                "SELECT COUNT(*) FROM violation WHERE reservation_id = ?", Long.class, reservationId))
                .isEqualTo(1);
        assertThat(jdbcTemplate.queryForObject(
                "SELECT violation_count FROM `user` WHERE id = ?", Integer.class, userId)).isZero();
        assertThat(jdbcTemplate.queryForObject(
                "SELECT ban_until FROM `user` WHERE id = ?", java.sql.Timestamp.class, userId)).isNotNull();
        assertThat(redisTemplate.opsForValue().get(remainKey(slotId))).isEqualTo("5");

        mockMvc.perform(post("/api/reservations")
                        .header(HttpHeaders.AUTHORIZATION, bearer(student))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(reservationJson(slotId)))
                .andExpect(status().isForbidden())
                .andExpect(jsonPath("$.code").value(30008));
    }

    private JsonNode createSuccess(String token, long slotId) throws Exception {
        MvcResult result = mockMvc.perform(post("/api/reservations")
                        .header(HttpHeaders.AUTHORIZATION, bearer(token))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(reservationJson(slotId)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0))
                .andExpect(jsonPath("$.data.status").value(0))
                .andReturn();
        return json(result).path("data");
    }

    private long reservationId(String token, long slotId) throws Exception {
        MvcResult result = mockMvc.perform(get("/api/reservations/my")
                        .param("size", "50")
                        .header(HttpHeaders.AUTHORIZATION, bearer(token)))
                .andExpect(status().isOk())
                .andReturn();
        JsonNode records = json(result).path("data").path("records");
        for (JsonNode record : records) {
            if (record.path("slotId").asLong() == slotId && record.path("status").asInt() == 0) {
                return record.path("reservationId").asLong();
            }
        }
        throw new AssertionError("No pending reservation for slot " + slotId);
    }
}
