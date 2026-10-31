package com.seatflow.admin;

import com.seatflow.reservation.ReservationTestSupport;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import org.springframework.http.HttpHeaders;
import org.springframework.http.MediaType;

import java.time.LocalDate;
import java.time.LocalTime;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.put;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

class AdminConfigIT extends ReservationTestSupport {

    @AfterEach
    void restoreDefaultRules() throws Exception {
        String admin = login(adminStudentNo, adminPassword);
        Map<String, Object> body = defaultConfig();
        mockMvc.perform(put("/api/admin/config")
                        .header(HttpHeaders.AUTHORIZATION, bearer(admin))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(objectMapper.writeValueAsString(body)))
                .andExpect(status().isOk());
    }

    @Test
    void updatesDailyLimitAndAppliesItImmediately() throws Exception {
        String admin = adminToken();
        mockMvc.perform(get("/api/admin/config").header(HttpHeaders.AUTHORIZATION, bearer(admin)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.dailyLimit").value(3))
                .andExpect(jsonPath("$.data.pendingLimit").value(2));

        mockMvc.perform(put("/api/admin/config")
                        .header(HttpHeaders.AUTHORIZATION, bearer(admin))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(objectMapper.writeValueAsString(Map.of("dailyLimit", 1))))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.dailyLimit").value(1))
                .andExpect(jsonPath("$.data.pendingLimit").value(2));

        long roomId = createRoom(admin, uniqueRoomName(ROOM_PREFIX));
        LocalDate date = LocalDate.now(ZONE).plusDays(1);
        batchSlots(admin, roomId, date, LocalTime.of(8, 0), LocalTime.of(10, 0), 60, 5);
        List<Long> slots = slotIds(roomId, date);
        String student = registerAndLogin(USER_PREFIX);

        mockMvc.perform(post("/api/reservations")
                        .header(HttpHeaders.AUTHORIZATION, bearer(student))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(reservationJson(slots.get(0))))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0));
        mockMvc.perform(post("/api/reservations")
                        .header(HttpHeaders.AUTHORIZATION, bearer(student))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(reservationJson(slots.get(1))))
                .andExpect(status().isConflict())
                .andExpect(jsonPath("$.code").value(30006));

        mockMvc.perform(get("/api/admin/config").header(HttpHeaders.AUTHORIZATION, bearer(admin)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.dailyLimit").value(1));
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
