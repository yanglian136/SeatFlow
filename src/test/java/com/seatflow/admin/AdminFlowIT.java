package com.seatflow.admin;

import com.fasterxml.jackson.databind.JsonNode;
import com.seatflow.reservation.ReservationTestSupport;
import org.junit.jupiter.api.Test;
import org.springframework.http.HttpHeaders;
import org.springframework.http.MediaType;

import java.time.LocalDate;
import java.time.LocalTime;
import java.util.Map;

import static org.assertj.core.api.Assertions.assertThat;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.put;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

class AdminFlowIT extends ReservationTestSupport {

    @Test
    void adminQueriesReservationsAndManuallyChecksIn() throws Exception {
        String admin = adminToken();
        long adminId = userId(admin);
        LocalDate today = LocalDate.now(ZONE);
        long roomId = createRoom(admin, uniqueRoomName(ROOM_PREFIX));
        LocalTime start = nearStartTime();
        batchSlots(admin, roomId, today, start, start.plusMinutes(30), 30, 5);
        long slotId = slotIds(roomId, today).get(0);

        String studentNo = USER_PREFIX + "ADMIN-" + java.util.UUID.randomUUID().toString().replace("-", "").substring(0, 8);
        mockMvc.perform(post("/api/auth/register")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(objectMapper.writeValueAsString(Map.of(
                                "studentNo", studentNo, "password", "Password@123", "nickname", "管理测试"))))
                .andExpect(status().isOk());
        String student = login(studentNo, "Password@123");
        JsonNode reservation = createReservationSuccess(student, slotId);
        long reservationId = reservation.path("reservationId").asLong();

        mockMvc.perform(get("/api/admin/reservations")
                        .param("roomId", String.valueOf(roomId))
                        .param("date", today.toString())
                        .param("studentNo", studentNo)
                        .param("status", "0")
                        .header(HttpHeaders.AUTHORIZATION, bearer(admin)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0))
                .andExpect(jsonPath("$.data.total").value(1))
                .andExpect(jsonPath("$.data.records[0].reservationId").value(reservationId))
                .andExpect(jsonPath("$.data.records[0].studentNo").value(studentNo))
                .andExpect(jsonPath("$.data.records[0].roomId").value(roomId))
                .andExpect(jsonPath("$.data.records[0].status").value(0));

        mockMvc.perform(get("/api/admin/reservations")
                        .param("studentNo", studentNo)
                        .param("status", "1")
                        .header(HttpHeaders.AUTHORIZATION, bearer(admin)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.total").value(0));

        mockMvc.perform(post("/api/admin/reservations/{id}/checkin", reservationId)
                        .header(HttpHeaders.AUTHORIZATION, bearer(admin)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.status").value(1));

        assertThat(jdbcTemplate.queryForObject(
                "SELECT COUNT(*) FROM check_in WHERE reservation_id = ? AND operator_type = 1 AND operator_id = ?",
                Long.class, reservationId, adminId)).isEqualTo(1);

        mockMvc.perform(get("/api/admin/stats")
                        .param("date", today.toString())
                        .param("roomId", String.valueOf(roomId))
                        .header(HttpHeaders.AUTHORIZATION, bearer(admin)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0))
                .andExpect(jsonPath("$.data.reservationCount").value(1))
                .andExpect(jsonPath("$.data.checkedInCount").value(1))
                .andExpect(jsonPath("$.data.checkinRate").value(1.0))
                .andExpect(jsonPath("$.data.capacity").value(5));

        mockMvc.perform(post("/api/admin/reservations/{id}/checkin", reservationId)
                        .header(HttpHeaders.AUTHORIZATION, bearer(admin)))
                .andExpect(status().isConflict())
                .andExpect(jsonPath("$.code").value(30013));

        mockMvc.perform(post("/api/reservations/{id}/cancel", reservationId)
                        .header(HttpHeaders.AUTHORIZATION, bearer(student)))
                .andExpect(status().isConflict())
                .andExpect(jsonPath("$.code").value(30010));
    }

    @Test
    void adminFindsUnbansUserAndResetsPassword() throws Exception {
        String admin = adminToken();
        String studentNo = USER_PREFIX + "BAN-" + java.util.UUID.randomUUID().toString().replace("-", "").substring(0, 8);
        mockMvc.perform(post("/api/auth/register")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(objectMapper.writeValueAsString(Map.of(
                                "studentNo", studentNo, "password", "Password@123", "nickname", "封禁测试"))))
                .andExpect(status().isOk());
        String student = login(studentNo, "Password@123");
        long userId = userId(student);
        jdbcTemplate.update("""
                UPDATE `user` SET violation_count = 2, ban_until = DATE_ADD(NOW(), INTERVAL 1 DAY)
                WHERE id = ?
                """, userId);

        mockMvc.perform(get("/api/admin/users")
                        .param("keyword", studentNo)
                        .header(HttpHeaders.AUTHORIZATION, bearer(admin)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.total").value(1))
                .andExpect(jsonPath("$.data.records[0].banned").value(true))
                .andExpect(jsonPath("$.data.records[0].violationCount").value(2));

        mockMvc.perform(put("/api/admin/users/{id}/unban", userId)
                        .header(HttpHeaders.AUTHORIZATION, bearer(admin)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.banned").value(false))
                .andExpect(jsonPath("$.data.violationCount").value(0));
        assertThat(jdbcTemplate.queryForObject(
                "SELECT ban_until FROM `user` WHERE id = ?", java.sql.Timestamp.class, userId)).isNull();

        mockMvc.perform(put("/api/admin/users/{id}/password", userId)
                        .header(HttpHeaders.AUTHORIZATION, bearer(admin))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(objectMapper.writeValueAsString(Map.of("newPassword", "NewPassword@456"))))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0));

        mockMvc.perform(post("/api/auth/login")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(objectMapper.writeValueAsString(Map.of(
                                "studentNo", studentNo, "password", "Password@123"))))
                .andExpect(status().isUnauthorized())
                .andExpect(jsonPath("$.code").value(20002));
        login(studentNo, "NewPassword@456");
    }
}
