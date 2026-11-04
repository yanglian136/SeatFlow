package com.seatflow.room;

import com.fasterxml.jackson.databind.JsonNode;
import com.seatflow.reservation.ReservationTestSupport;
import org.junit.jupiter.api.Test;
import org.springframework.test.web.servlet.MvcResult;

import java.time.LocalDate;
import java.time.LocalTime;

import static org.assertj.core.api.Assertions.assertThat;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.delete;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

class PublicOverviewIT extends ReservationTestSupport {

    @Test
    void overviewIsReadableWithoutAnyTokenAndCountsTodaysSlots() throws Exception {
        String admin = adminToken();
        String name = uniqueRoomName("IT-PUB-ROOM-");
        long roomId = createRoom(admin, name);
        LocalDate date = LocalDate.now(ZONE);
        batchSlots(admin, roomId, date, LocalTime.of(8, 0), LocalTime.of(10, 0), 120, 2);

        // 故意不带 Authorization：登录页拿数据时用户还没有令牌。
        MvcResult result = mockMvc.perform(get("/api/public/overview"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0))
                .andReturn();

        JsonNode data = json(result).path("data");
        assertThat(data.path("date").asText()).isEqualTo(date.toString());
        assertThat(data.path("totalSlots").asInt()).isGreaterThanOrEqualTo(1);
        assertThat(data.path("bookableSlots").asInt())
                .isBetween(0, data.path("totalSlots").asInt());
        assertThat(data.path("bookableSeats").asInt()).isGreaterThanOrEqualTo(0);
        if (data.path("bookableSlots").asInt() == 0) {
            assertThat(data.path("bookableSeats").asInt()).isZero();
        }

        JsonNode room = null;
        for (JsonNode node : data.path("rooms")) {
            if (name.equals(node.path("name").asText())) {
                room = node;
            }
        }
        assertThat(room).isNotNull();
        assertThat(room.path("openTime").asText()).startsWith("00:00");
        assertThat(room.path("slots").size()).isEqualTo(1);
        assertThat(room.path("slots").get(0).path("capacity").asInt()).isEqualTo(2);
        assertThat(room.path("slots").get(0).path("remaining").asInt()).isEqualTo(2);
    }

    @Test
    void disabledRoomsDisappearFromTheOverview() throws Exception {
        String admin = adminToken();
        String name = uniqueRoomName("IT-PUB-HIDDEN-");
        long roomId = createRoom(admin, name);
        batchSlots(admin, roomId, LocalDate.now(ZONE), LocalTime.of(8, 0), LocalTime.of(9, 0), 60, 2);

        mockMvc.perform(delete("/api/admin/rooms/" + roomId)
                        .header("Authorization", "Bearer " + admin))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0));

        JsonNode data = json(mockMvc.perform(get("/api/public/overview")).andReturn()).path("data");
        for (JsonNode node : data.path("rooms")) {
            assertThat(node.path("name").asText()).isNotEqualTo(name);
        }
    }
}
