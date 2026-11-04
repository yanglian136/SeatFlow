package com.seatflow.waitlist;

import com.fasterxml.jackson.databind.JsonNode;
import com.seatflow.reservation.ReservationTestSupport;
import com.seatflow.waitlist.service.WaitlistService;
import org.junit.jupiter.api.Test;
import org.springframework.http.HttpHeaders;
import org.springframework.http.MediaType;
import org.springframework.test.web.servlet.MvcResult;

import java.time.LocalDate;
import java.time.LocalTime;
import java.util.List;
import java.util.Map;

import static org.assertj.core.api.Assertions.assertThat;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.delete;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.put;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

class WaitlistFlowIT extends ReservationTestSupport {

    @Test
    void fullSlotWaitlistNotifiesHeadAndConfirmCreatesReservation() throws Exception {
        String admin = adminToken();
        long roomId = createRoom(admin, uniqueRoomName(ROOM_PREFIX));
        LocalDate date = LocalDate.now(ZONE).plusDays(1);
        batchSlots(admin, roomId, date, LocalTime.of(8, 0), LocalTime.of(10, 0), 120, 1);
        long slotId = slotIds(roomId, date).get(0);

        String studentA = registerAndLogin(USER_PREFIX);
        String studentB = registerAndLogin(USER_PREFIX);

        mockMvc.perform(post("/api/waitlist")
                        .header(HttpHeaders.AUTHORIZATION, bearer(studentB))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(objectMapper.writeValueAsString(Map.of("slotId", slotId))))
                .andExpect(status().isConflict())
                .andExpect(jsonPath("$.code").value(40001));

        createReservationSuccess(studentA, slotId);

        MvcResult joinResult = mockMvc.perform(post("/api/waitlist")
                        .header(HttpHeaders.AUTHORIZATION, bearer(studentB))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(objectMapper.writeValueAsString(Map.of("slotId", slotId))))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0))
                .andExpect(jsonPath("$.data.status").value(0))
                .andReturn();
        long waitlistId = json(joinResult).path("data").path("id").asLong();
        assertThat(redisTemplate.opsForZSet().score(WaitlistService.waitlistKey(slotId),
                String.valueOf(waitlistId))).isNotNull();

        mockMvc.perform(get("/api/waitlist/my").header(HttpHeaders.AUTHORIZATION, bearer(studentB)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data[0].id").value(waitlistId))
                .andExpect(jsonPath("$.data[0].status").value(0));

        long reservationA = userId(studentA);
        long reservationIdA = jdbcTemplate.queryForObject(
                "SELECT id FROM reservation WHERE user_id = ? AND slot_id = ? AND status = 0",
                Long.class, reservationA, slotId);
        mockMvc.perform(post("/api/reservations/{id}/cancel", reservationIdA)
                        .header(HttpHeaders.AUTHORIZATION, bearer(studentA)))
                .andExpect(status().isOk());

        mockMvc.perform(get("/api/waitlist/my").header(HttpHeaders.AUTHORIZATION, bearer(studentB)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data[0].status").value(1))
                .andExpect(jsonPath("$.data[0].notifyExpireAt").isNotEmpty());

        // The promoted head must be told, not left guessing for five minutes.
        assertThat(jdbcTemplate.queryForObject(
                "SELECT COUNT(*) FROM notification WHERE type = 2 AND user_id = ? AND reservation_id IS NULL",
                Integer.class, userId(studentB))).isEqualTo(1);
        mockMvc.perform(get("/api/notifications/my").header(HttpHeaders.AUTHORIZATION, bearer(studentB)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.records[0].type").value(2))
                .andExpect(jsonPath("$.data.records[0].title").value("候补席位已释出"))
                .andExpect(jsonPath("$.data.records[0].read").value(false));

        MvcResult confirmResult = mockMvc.perform(post("/api/waitlist/{id}/confirm", waitlistId)
                        .header(HttpHeaders.AUTHORIZATION, bearer(studentB)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0))
                .andExpect(jsonPath("$.data.status").value(0))
                .andReturn();
        JsonNode reservation = json(confirmResult).path("data");
        assertThat(reservation.path("reservationId").asLong()).isPositive();

        assertThat(jdbcTemplate.queryForObject(
                "SELECT status FROM waitlist WHERE id = ?", Integer.class, waitlistId)).isEqualTo(2);
        assertThat(jdbcTemplate.queryForObject(
                "SELECT remaining FROM time_slot WHERE id = ?", Integer.class, slotId)).isZero();
        assertThat(redisTemplate.opsForZSet().score(WaitlistService.waitlistKey(slotId),
                String.valueOf(waitlistId))).isNull();
    }

    @Test
    void confirmKeepsItsPlaceWhenTheDailyLimitBlocksIt() throws Exception {
        String admin = adminToken();
        int savedDailyLimit = dailyLimit(admin);
        long roomId = createRoom(admin, uniqueRoomName(ROOM_PREFIX));
        LocalDate date = LocalDate.now(ZONE).plusDays(1);
        // Two slots on one date: the daily limit counts per slot date, so holding the other slot is
        // what makes the promoted confirm fail with 30006 while the waitlisted seat is still free.
        batchSlots(admin, roomId, date, LocalTime.of(8, 0), LocalTime.of(10, 0), 120, 1);
        batchSlots(admin, roomId, date, LocalTime.of(10, 0), LocalTime.of(12, 0), 120, 5);
        List<Long> slots = slotIds(roomId, date);
        long waitSlot = slots.get(0);
        long otherSlot = slots.get(1);

        String holder = registerAndLogin(USER_PREFIX);
        String student = registerAndLogin(USER_PREFIX);
        createReservationSuccess(holder, waitSlot);
        long waitlistId = joinWaitlist(student, waitSlot);
        createReservationSuccess(student, otherSlot);

        putDailyLimit(admin, 1);
        try {
            cancelReservation(holder, waitSlot);
            assertThat(waitlistStatus(waitlistId)).isEqualTo(1);

            mockMvc.perform(post("/api/waitlist/{id}/confirm", waitlistId)
                            .header(HttpHeaders.AUTHORIZATION, bearer(student)))
                    .andExpect(status().isConflict())
                    .andExpect(jsonPath("$.code").value(30006));

            // A limit is not "this seat is gone": the place and its single notification survive.
            assertThat(waitlistStatus(waitlistId)).isEqualTo(1);
            assertThat(notificationCount(student)).isEqualTo(1);

            mockMvc.perform(post("/api/waitlist/{id}/confirm", waitlistId)
                            .header(HttpHeaders.AUTHORIZATION, bearer(student)))
                    .andExpect(status().isConflict())
                    .andExpect(jsonPath("$.code").value(30006));
            assertThat(notificationCount(student)).isEqualTo(1);
        } finally {
            putDailyLimit(admin, savedDailyLimit);
        }

        mockMvc.perform(post("/api/waitlist/{id}/confirm", waitlistId)
                        .header(HttpHeaders.AUTHORIZATION, bearer(student)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0));
        assertThat(waitlistStatus(waitlistId)).isEqualTo(2);
        assertThat(jdbcTemplate.queryForObject(
                "SELECT remaining FROM time_slot WHERE id = ?", Integer.class, waitSlot)).isZero();
    }

    @Test
    void takenSeatExpiresOnePlaceWithoutWalkingTheRestOfTheQueue() throws Exception {
        String admin = adminToken();
        long roomId = createRoom(admin, uniqueRoomName(ROOM_PREFIX));
        LocalDate date = LocalDate.now(ZONE).plusDays(1);
        batchSlots(admin, roomId, date, LocalTime.of(8, 0), LocalTime.of(10, 0), 120, 1);
        long slotId = slotIds(roomId, date).get(0);

        String holder = registerAndLogin(USER_PREFIX);
        String first = registerAndLogin(USER_PREFIX);
        String second = registerAndLogin(USER_PREFIX);
        String jumper = registerAndLogin(USER_PREFIX);

        createReservationSuccess(holder, slotId);
        long firstPlace = joinWaitlist(first, slotId);
        long secondPlace = joinWaitlist(second, slotId);
        cancelReservation(holder, slotId);

        assertThat(waitlistStatus(firstPlace)).isEqualTo(1);
        assertThat(waitlistStatus(secondPlace)).isEqualTo(0);

        // The released seat is taken by someone else before the notified head confirms.
        createReservationSuccess(jumper, slotId);
        mockMvc.perform(post("/api/waitlist/{id}/confirm", firstPlace)
                        .header(HttpHeaders.AUTHORIZATION, bearer(first)))
                .andExpect(status().isConflict())
                .andExpect(jsonPath("$.code").value(30004));

        assertThat(waitlistStatus(firstPlace)).isEqualTo(3);
        // Nobody may be promised a seat that does not exist: the next head stays in the queue
        // unwarned instead of burning its own place on an empty slot.
        assertThat(waitlistStatus(secondPlace)).isEqualTo(0);
        assertThat(notificationCount(second)).isZero();

        cancelReservation(jumper, slotId);
        assertThat(waitlistStatus(secondPlace)).isEqualTo(1);
        assertThat(notificationCount(second)).isEqualTo(1);
    }

    private long joinWaitlist(String token, long slotId) throws Exception {
        MvcResult result = mockMvc.perform(post("/api/waitlist")
                        .header(HttpHeaders.AUTHORIZATION, bearer(token))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(objectMapper.writeValueAsString(Map.of("slotId", slotId))))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0))
                .andReturn();
        return json(result).path("data").path("id").asLong();
    }

    private int waitlistStatus(long waitlistId) {
        Integer status = jdbcTemplate.queryForObject(
                "SELECT status FROM waitlist WHERE id = ?", Integer.class, waitlistId);
        return status == null ? -1 : status;
    }

    private int notificationCount(String token) {
        Integer count = jdbcTemplate.queryForObject(
                "SELECT COUNT(*) FROM notification WHERE type = 2 AND user_id = ?",
                Integer.class, userId(token));
        return count == null ? 0 : count;
    }

    @Test
    void waitlistPositionCountsTheQueueAheadAndShiftsWhenSomeoneLeaves() throws Exception {
        String admin = adminToken();
        long roomId = createRoom(admin, uniqueRoomName(ROOM_PREFIX));
        LocalDate date = LocalDate.now(ZONE).plusDays(1);
        batchSlots(admin, roomId, date, LocalTime.of(8, 0), LocalTime.of(10, 0), 120, 1);
        long slotId = slotIds(roomId, date).get(0);

        String holder = registerAndLogin(USER_PREFIX);
        String first = registerAndLogin(USER_PREFIX);
        String second = registerAndLogin(USER_PREFIX);
        createReservationSuccess(holder, slotId);

        long firstPlace = joinWaitlist(first, slotId);
        long secondPlace = joinWaitlist(second, slotId);

        // 位次按加入顺序（id 升序）算，和 notifyHead 取队首的规则一致，否则页面说的"前面几个人"是假的
        mockMvc.perform(get("/api/waitlist/my").header(HttpHeaders.AUTHORIZATION, bearer(first)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data[?(@.id==" + firstPlace + ")].position").value(1));
        mockMvc.perform(get("/api/waitlist/my").header(HttpHeaders.AUTHORIZATION, bearer(second)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data[?(@.id==" + secondPlace + ")].position").value(2));

        mockMvc.perform(delete("/api/waitlist/{id}", firstPlace)
                        .header(HttpHeaders.AUTHORIZATION, bearer(first)))
                .andExpect(status().isOk());

        mockMvc.perform(get("/api/waitlist/my").header(HttpHeaders.AUTHORIZATION, bearer(second)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data[?(@.id==" + secondPlace + ")].position").value(1));
    }

    private void cancelReservation(String ownerToken, long slotId) throws Exception {
        Long reservationId = jdbcTemplate.queryForObject(
                "SELECT id FROM reservation WHERE user_id = ? AND slot_id = ? AND status = 0",
                Long.class, userId(ownerToken), slotId);
        mockMvc.perform(post("/api/reservations/{id}/cancel", reservationId)
                        .header(HttpHeaders.AUTHORIZATION, bearer(ownerToken)))
                .andExpect(status().isOk());
    }

    private int dailyLimit(String admin) throws Exception {
        MvcResult result = mockMvc.perform(get("/api/admin/config")
                        .header(HttpHeaders.AUTHORIZATION, bearer(admin)))
                .andExpect(status().isOk())
                .andReturn();
        return json(result).path("data").path("dailyLimit").asInt();
    }

    private void putDailyLimit(String admin, int value) throws Exception {
        mockMvc.perform(put("/api/admin/config")
                        .header(HttpHeaders.AUTHORIZATION, bearer(admin))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(objectMapper.writeValueAsString(Map.of("dailyLimit", value))))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.dailyLimit").value(value));
    }
}
