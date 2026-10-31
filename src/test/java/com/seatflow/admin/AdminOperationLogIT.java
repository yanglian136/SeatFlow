package com.seatflow.admin;

import com.seatflow.reservation.ReservationTestSupport;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.http.HttpHeaders;
import org.springframework.http.MediaType;

import java.time.LocalDate;
import java.time.LocalTime;
import java.util.LinkedHashMap;
import java.util.Map;

import static org.assertj.core.api.Assertions.assertThat;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.delete;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.put;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

class AdminOperationLogIT extends ReservationTestSupport {

    @BeforeEach
    void clearOperationLogsBeforeTest() {
        clearOperationLogs();
    }

    @AfterEach
    void clearOperationLogsAfterTest() {
        clearOperationLogs();
    }

    private void clearOperationLogs() {
        jdbcTemplate.update("DELETE FROM operation_log");
    }

    @Test
    void recordsSuccessfulAdminWritesAndSupportsFilters() throws Exception {
        String admin = adminToken();
        long adminId = userId(admin);
        LocalDate today = LocalDate.now(ZONE);
        LocalTime start = nearStartTime();
        long roomId = createRoom(admin, uniqueRoomName(ROOM_PREFIX));
        batchSlots(admin, roomId, today, start, start.plusMinutes(30), 30, 5);
        long slotId = slotIds(roomId, today).get(0);

        String student = registerAndLogin(USER_PREFIX);
        long studentId = userId(student);
        long reservationId = createReservationSuccess(student, slotId)
                .path("reservationId").asLong();

        mockMvc.perform(put("/api/admin/slots/{id}", slotId)
                        .header(HttpHeaders.AUTHORIZATION, bearer(admin))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(objectMapper.writeValueAsString(Map.of("capacity", 8))))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.capacity").value(8))
                .andExpect(jsonPath("$.data.remaining").value(7));
        assertThat(jdbcTemplate.queryForObject(
                "SELECT capacity FROM time_slot WHERE id = ?", Integer.class, slotId)).isEqualTo(8);
        assertThat(jdbcTemplate.queryForObject(
                "SELECT remaining FROM time_slot WHERE id = ?", Integer.class, slotId)).isEqualTo(7);

        mockMvc.perform(get("/api/admin/slots")
                        .param("roomId", String.valueOf(roomId))
                        .param("date", today.toString())
                        .header(HttpHeaders.AUTHORIZATION, bearer(admin)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.slots[0].capacity").value(8))
                .andExpect(jsonPath("$.data.slots[0].remaining").value(7));

        mockMvc.perform(post("/api/admin/reservations/{id}/checkin", reservationId)
                        .header(HttpHeaders.AUTHORIZATION, bearer(admin)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.status").value(1));

        Map<String, Object> roomUpdate = new LinkedHashMap<>();
        roomUpdate.put("name", uniqueRoomName(ROOM_PREFIX));
        roomUpdate.put("location", "IT 测试楼 2");
        roomUpdate.put("openTime", "00:00");
        roomUpdate.put("closeTime", "23:59");
        roomUpdate.put("status", 1);
        mockMvc.perform(put("/api/admin/rooms/{id}", roomId)
                        .header(HttpHeaders.AUTHORIZATION, bearer(admin))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(objectMapper.writeValueAsString(roomUpdate)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.id").value(roomId));

        jdbcTemplate.update("""
                UPDATE `user` SET violation_count = 2, ban_until = DATE_ADD(NOW(), INTERVAL 1 DAY)
                WHERE id = ?
                """, studentId);
        mockMvc.perform(put("/api/admin/users/{id}/unban", studentId)
                        .header(HttpHeaders.AUTHORIZATION, bearer(admin)))
                .andExpect(status().isOk());
        mockMvc.perform(put("/api/admin/users/{id}/password", studentId)
                        .header(HttpHeaders.AUTHORIZATION, bearer(admin))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(objectMapper.writeValueAsString(Map.of("newPassword", "NewPassword@123"))))
                .andExpect(status().isOk());

        mockMvc.perform(put("/api/admin/config")
                        .header(HttpHeaders.AUTHORIZATION, bearer(admin))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(objectMapper.writeValueAsString(defaultConfig())))
                .andExpect(status().isOk());

        mockMvc.perform(delete("/api/admin/rooms/{id}", roomId)
                        .header(HttpHeaders.AUTHORIZATION, bearer(admin)))
                .andExpect(status().isOk());

        assertLog(admin, "ROOM_CREATE", "ROOM", String.valueOf(roomId), 1, adminId);
        assertLog(admin, "SLOT_BATCH_CREATE", "ROOM", String.valueOf(roomId), 1, adminId);
        assertLog(admin, "SLOT_CAPACITY_UPDATE", "SLOT", String.valueOf(slotId), 1, adminId);
        assertLog(admin, "RESERVATION_CHECKIN", "RESERVATION", String.valueOf(reservationId), 1, adminId);
        assertLog(admin, "USER_UNBAN", "USER", String.valueOf(studentId), 1, adminId);
        assertLog(admin, "USER_RESET_PASSWORD", "USER", String.valueOf(studentId), 1, adminId);
        assertLog(admin, "ROOM_UPDATE", "ROOM", String.valueOf(roomId), 1, adminId);
        assertLog(admin, "ROOM_DISABLE", "ROOM", String.valueOf(roomId), 1, adminId);
        assertLog(admin, "CONFIG_UPDATE", "CONFIG", "config", 1, adminId);
    }

    @Test
    void recordsFailedCapacityUpdateAndBlocksStudentAccess() throws Exception {
        String admin = adminToken();
        long roomId = createRoom(admin, uniqueRoomName(ROOM_PREFIX));
        LocalDate date = LocalDate.now(ZONE).plusDays(1);
        batchSlots(admin, roomId, date, LocalTime.of(8, 0), LocalTime.of(10, 0), 60, 2);
        long slotId = slotIds(roomId, date).get(0);

        String first = registerAndLogin(USER_PREFIX);
        String second = registerAndLogin(USER_PREFIX);
        createReservationSuccess(first, slotId);
        createReservationSuccess(second, slotId);

        mockMvc.perform(put("/api/admin/slots/{id}", slotId)
                        .header(HttpHeaders.AUTHORIZATION, bearer(admin))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(objectMapper.writeValueAsString(Map.of("capacity", 1))))
                .andExpect(status().isConflict())
                .andExpect(jsonPath("$.code").value(30016));

        assertThat(jdbcTemplate.queryForObject(
                "SELECT capacity FROM time_slot WHERE id = ?", Integer.class, slotId)).isEqualTo(2);
        assertThat(jdbcTemplate.queryForObject(
                "SELECT remaining FROM time_slot WHERE id = ?", Integer.class, slotId)).isZero();

        mockMvc.perform(get("/api/admin/logs")
                        .param("action", "SLOT_CAPACITY_UPDATE")
                        .param("targetType", "SLOT")
                        .param("targetId", String.valueOf(slotId))
                        .param("result", "0")
                        .header(HttpHeaders.AUTHORIZATION, bearer(admin)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.total").value(1))
                .andExpect(jsonPath("$.data.records[0].result").value(0))
                .andExpect(jsonPath("$.data.records[0].errorMessage").value("容量调整低于已占用量"))
                .andExpect(jsonPath("$.data.records[0].detail").value("调整时段容量至 1"));

        mockMvc.perform(get("/api/admin/logs")
                        .header(HttpHeaders.AUTHORIZATION, bearer(first)))
                .andExpect(status().isForbidden())
                .andExpect(jsonPath("$.code").value(10004));
    }

    private void assertLog(String admin, String action, String targetType, String targetId,
                           int result, long adminId) throws Exception {
        mockMvc.perform(get("/api/admin/logs")
                        .param("action", action)
                        .param("targetType", targetType)
                        .param("targetId", targetId)
                        .param("result", String.valueOf(result))
                        .header(HttpHeaders.AUTHORIZATION, bearer(admin)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.total").value(1))
                .andExpect(jsonPath("$.data.records[0].action").value(action))
                .andExpect(jsonPath("$.data.records[0].targetType").value(targetType))
                .andExpect(jsonPath("$.data.records[0].targetId").value(targetId))
                .andExpect(jsonPath("$.data.records[0].result").value(result))
                .andExpect(jsonPath("$.data.records[0].operatorId").value(adminId))
                .andExpect(jsonPath("$.data.records[0].operatorStudentNo").value(adminStudentNo));
    }

    private Map<String, Object> defaultConfig() {
        Map<String, Object> body = new LinkedHashMap<>();
        body.put("dailyLimit", 3);
        body.put("pendingLimit", 2);
        body.put("aheadDays", 7);
        body.put("checkinBeforeMinutes", 15);
        body.put("checkinAfterMinutes", 15);
        body.put("freeCancelBeforeMinutes", 30);
        body.put("violationThreshold", 3);
        body.put("banDays", 7);
        return body;
    }
}
