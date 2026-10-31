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
}
