package com.seatflow.notification;

import com.fasterxml.jackson.databind.JsonNode;
import com.seatflow.notification.service.ReminderService;
import com.seatflow.reservation.ReservationTestSupport;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.http.HttpHeaders;
import org.springframework.test.web.servlet.MvcResult;

import java.time.LocalDate;
import java.time.LocalTime;

import static org.assertj.core.api.Assertions.assertThat;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

class NotificationFlowIT extends ReservationTestSupport {

    @Autowired
    private ReminderService reminderService;

    @Test
    void createsReminderOnceAndSupportsReadFlow() throws Exception {
        String admin = adminToken();
        long roomId = createRoom(admin, uniqueRoomName(ROOM_PREFIX));
        LocalDate today = LocalDate.now(ZONE);
        LocalTime start = nearStartTime();
        batchSlots(admin, roomId, today, start, start.plusMinutes(30), 30, 5);
        long slotId = slotIds(roomId, today).get(0);

        String token = registerAndLogin(USER_PREFIX);
        long userId = userId(token);
        long reservationId = createReservationSuccess(token, slotId).path("reservationId").asLong();

        reminderService.dispatchDueReminders();
        assertThat(notificationCount(reservationId)).isEqualTo(1);

        reminderService.dispatchDueReminders();
        assertThat(notificationCount(reservationId)).isEqualTo(1);

        MvcResult listResult = mockMvc.perform(get("/api/notifications/my")
                        .header(HttpHeaders.AUTHORIZATION, bearer(token)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.total").value(1))
                .andExpect(jsonPath("$.data.records[0].reservationId").value(reservationId))
                .andExpect(jsonPath("$.data.records[0].type").value(1))
                .andExpect(jsonPath("$.data.records[0].read").value(false))
                .andExpect(jsonPath("$.data.records[0].title").value("预约开始提醒"))
                .andReturn();
        JsonNode notification = json(listResult).path("data").path("records").get(0);
        long notificationId = notification.path("id").asLong();
        assertThat(notification.path("content").asText()).contains(today.toString());

        String other = registerAndLogin(USER_PREFIX);
        mockMvc.perform(post("/api/notifications/{id}/read", notificationId)
                        .header(HttpHeaders.AUTHORIZATION, bearer(other)))
                .andExpect(status().isNotFound())
                .andExpect(jsonPath("$.code").value(10006));

        mockMvc.perform(post("/api/notifications/{id}/read", notificationId)
                        .header(HttpHeaders.AUTHORIZATION, bearer(token)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.read").value(true));

        mockMvc.perform(get("/api/notifications/my")
                        .param("unreadOnly", "true")
                        .header(HttpHeaders.AUTHORIZATION, bearer(token)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.total").value(0));

        jdbcTemplate.update("""
                INSERT INTO notification (user_id, type, title, content)
                VALUES (?, 1, '补充通知', '测试全部已读')
                """, userId);
        mockMvc.perform(post("/api/notifications/read-all")
                        .header(HttpHeaders.AUTHORIZATION, bearer(token)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.updated").value(1));

        assertThat(jdbcTemplate.queryForObject(
                "SELECT COUNT(*) FROM notification WHERE user_id = ? AND is_read = 1",
                Long.class, userId)).isEqualTo(2);
    }

    @Test
    void doesNotRemindCancelledOrFarFutureReservations() throws Exception {
        String admin = adminToken();
        long roomId = createRoom(admin, uniqueRoomName(ROOM_PREFIX));
        LocalDate today = LocalDate.now(ZONE);
        LocalTime start = nearStartTime();
        batchSlots(admin, roomId, today, start, start.plusMinutes(30), 30, 5);
        long slotId = slotIds(roomId, today).get(0);
        String token = registerAndLogin(USER_PREFIX);

        long cancelledReservation = createReservationSuccess(token, slotId)
                .path("reservationId").asLong();
        jdbcTemplate.update("UPDATE reservation SET status = 2 WHERE id = ?", cancelledReservation);
        reminderService.dispatchDueReminders();
        assertThat(notificationCount(cancelledReservation)).isZero();

        LocalDate tomorrow = today.plusDays(1);
        long tomorrowRoomId = createRoom(admin, uniqueRoomName(ROOM_PREFIX));
        batchSlots(admin, tomorrowRoomId, tomorrow, start, start.plusMinutes(30), 30, 5);
        long tomorrowSlotId = slotIds(tomorrowRoomId, tomorrow).get(0);
        long futureReservation = createReservationSuccess(token, tomorrowSlotId)
                .path("reservationId").asLong();
        reminderService.dispatchDueReminders();
        assertThat(notificationCount(futureReservation)).isZero();
    }

    @Test
    void unreadCountAnswersTheSamePredicateAsTheUnreadOnlyPage() throws Exception {
        String admin = adminToken();
        long roomId = createRoom(admin, uniqueRoomName(ROOM_PREFIX));
        LocalDate today = LocalDate.now(ZONE);
        LocalTime start = nearStartTime();
        batchSlots(admin, roomId, today, start, start.plusMinutes(30), 30, 5);
        long slotId = slotIds(roomId, today).get(0);

        String token = registerAndLogin(USER_PREFIX);
        long userId = userId(token);
        createReservationSuccess(token, slotId);
        reminderService.dispatchDueReminders();

        // The badge number and the page total are two different queries written by two different
        // hands. They must agree, or the sidebar says "3" while the list shows 2.
        assertThat(unreadCount(token)).isEqualTo(1);
        mockMvc.perform(get("/api/notifications/my")
                        .param("unreadOnly", "true")
                        .param("size", "1")
                        .header(HttpHeaders.AUTHORIZATION, bearer(token)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.total").value(1));

        mockMvc.perform(get("/api/notifications/unread-count"))
                .andExpect(status().isUnauthorized());

        jdbcTemplate.update("""
                INSERT INTO notification (user_id, type, title, content)
                VALUES (?, 2, '候补席位释出', '测试角标'), (?, 2, '候补席位释出', '测试角标')
                """, userId, userId);
        assertThat(unreadCount(token)).isEqualTo(3);
        mockMvc.perform(get("/api/notifications/my")
                        .param("unreadOnly", "true")
                        .param("size", "1")
                        .header(HttpHeaders.AUTHORIZATION, bearer(token)))
                .andExpect(jsonPath("$.data.total").value(3));

        mockMvc.perform(post("/api/notifications/read-all")
                        .header(HttpHeaders.AUTHORIZATION, bearer(token)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.updated").value(3));
        assertThat(unreadCount(token)).isZero();
    }

    private long unreadCount(String token) throws Exception {
        MvcResult result = mockMvc.perform(get("/api/notifications/unread-count")
                        .header(HttpHeaders.AUTHORIZATION, bearer(token)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0))
                .andReturn();
        return json(result).path("data").asLong();
    }

    private long notificationCount(long reservationId) {
        return jdbcTemplate.queryForObject(
                "SELECT COUNT(*) FROM notification WHERE reservation_id = ? AND type = 1",
                Long.class, reservationId);
    }
}
