package com.seatflow.room;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.seatflow.room.service.SlotRemainCache;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.test.autoconfigure.web.servlet.AutoConfigureMockMvc;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.data.redis.core.StringRedisTemplate;
import org.springframework.http.HttpHeaders;
import org.springframework.http.MediaType;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.context.ActiveProfiles;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.test.web.servlet.MvcResult;

import java.nio.charset.StandardCharsets;
import java.time.LocalDate;
import java.time.ZoneId;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.UUID;

import static org.assertj.core.api.Assertions.assertThat;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.delete;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

@SpringBootTest
@AutoConfigureMockMvc
@ActiveProfiles("integration")
class RoomSlotFlowIT {

    private static final ZoneId ZONE = ZoneId.of("Asia/Shanghai");

    @Autowired
    private MockMvc mockMvc;

    @Autowired
    private ObjectMapper objectMapper;

    @Autowired
    private JdbcTemplate jdbcTemplate;

    @Autowired
    private StringRedisTemplate redisTemplate;

    @Autowired
    private SlotRemainCache slotRemainCache;

    @Value("${seatflow.admin.student-no}")
    private String adminStudentNo;

    @Value("${seatflow.admin.password}")
    private String adminPassword;

    @AfterEach
    void cleanUp() {
        jdbcTemplate.update("DELETE FROM time_slot WHERE room_id IN (SELECT id FROM room WHERE name LIKE 'IT-ROOM-%')");
        jdbcTemplate.update("DELETE FROM room WHERE name LIKE 'IT-ROOM-%'");
        jdbcTemplate.update("""
                DELETE n FROM notification n
                JOIN `user` u ON n.user_id = u.id
                WHERE u.student_no LIKE 'IT-%'
                """);
        jdbcTemplate.update("DELETE FROM `user` WHERE student_no LIKE 'IT-%'");
        Set<String> keys = redisTemplate.keys("seatflow:*");
        if (keys != null && !keys.isEmpty()) {
            redisTemplate.delete(keys);
        }
    }

    @Test
    void adminCreatesRoomAndSlotsAndStudentQueriesAvailability() throws Exception {
        String adminToken = adminToken();
        String roomName = "IT-ROOM-" + UUID.randomUUID().toString().replace("-", "").substring(0, 8);
        long roomId = createRoom(adminToken, roomName);
        LocalDate date = LocalDate.now(ZONE).plusDays(1);

        String batchBody = objectMapper.writeValueAsString(batchRequest(
                roomId, date, date.getDayOfWeek().getValue(), "08:00", "10:00", 120));
        mockMvc.perform(post("/api/admin/slots/batch")
                        .header(HttpHeaders.AUTHORIZATION, bearer(adminToken))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(batchBody))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0))
                .andExpect(jsonPath("$.data.created").value(1))
                .andExpect(jsonPath("$.data.skipped").value(0));

        mockMvc.perform(post("/api/admin/slots/batch")
                        .header(HttpHeaders.AUTHORIZATION, bearer(adminToken))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(batchBody))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.created").value(0))
                .andExpect(jsonPath("$.data.skipped").value(1));

        String studentNo = "IT-STU-" + UUID.randomUUID().toString().replace("-", "").substring(0, 8);
        registerStudent(studentNo);
        String studentToken = login(studentNo, "Password@123");

        mockMvc.perform(get("/api/rooms/{id}/slots", roomId)
                        .param("date", date.toString())
                        .header(HttpHeaders.AUTHORIZATION, bearer(studentToken)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0))
                .andExpect(jsonPath("$.data.roomName").value(roomName))
                .andExpect(jsonPath("$.data.slots.length()").value(1))
                .andExpect(jsonPath("$.data.slots[0].capacity").value(5))
                .andExpect(jsonPath("$.data.slots[0].remaining").value(5))
                .andExpect(jsonPath("$.data.slots[0].status").value("BOOKABLE"))
                .andExpect(jsonPath("$.data.slots[0].bookable").value(true));

        mockMvc.perform(get("/api/rooms/{id}/slots", roomId)
                        .param("date", LocalDate.now(ZONE).plusDays(7).toString())
                        .header(HttpHeaders.AUTHORIZATION, bearer(studentToken)))
                .andExpect(status().isConflict())
                .andExpect(jsonPath("$.code").value(30003));

        MvcResult slotResult = mockMvc.perform(get("/api/admin/slots")
                        .param("roomId", String.valueOf(roomId))
                        .param("date", date.toString())
                        .header(HttpHeaders.AUTHORIZATION, bearer(adminToken)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.slots[0].remaining").value(5))
                .andReturn();
        JsonNode slotJson = json(slotResult);
        long slotId = slotJson.path("data").path("slots").path(0).path("slotId").asLong();
        assertThat(redisTemplate.opsForValue().get(SlotRemainCache.KEY_PREFIX + slotId)).isEqualTo("5");
        assertThat(slotRemainCache.getMisses()).isGreaterThanOrEqualTo(1);
        assertThat(slotRemainCache.getHits()).isGreaterThanOrEqualTo(1);

        mockMvc.perform(get("/api/admin/rooms").header(HttpHeaders.AUTHORIZATION, bearer(studentToken)))
                .andExpect(status().isForbidden())
                .andExpect(jsonPath("$.code").value(10004));

        String overlapBody = objectMapper.writeValueAsString(batchRequest(
                roomId, date, date.getDayOfWeek().getValue(), "08:30", "09:30", 60));
        mockMvc.perform(post("/api/admin/slots/batch")
                        .header(HttpHeaders.AUTHORIZATION, bearer(adminToken))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(overlapBody))
                .andExpect(status().isBadRequest())
                .andExpect(jsonPath("$.code").value(30014));

        mockMvc.perform(delete("/api/admin/rooms/{id}", roomId)
                        .header(HttpHeaders.AUTHORIZATION, bearer(adminToken)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0));

        mockMvc.perform(get("/api/rooms/{id}/slots", roomId)
                        .param("date", date.toString())
                        .header(HttpHeaders.AUTHORIZATION, bearer(studentToken)))
                .andExpect(status().isNotFound())
                .andExpect(jsonPath("$.code").value(30001));

        mockMvc.perform(get("/api/admin/slots")
                        .param("roomId", String.valueOf(roomId))
                        .param("date", date.toString())
                        .header(HttpHeaders.AUTHORIZATION, bearer(adminToken)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.slots[0].status").value("DISABLED"));
    }

    private long createRoom(String adminToken, String name) throws Exception {
        Map<String, Object> body = new LinkedHashMap<>();
        body.put("name", name);
        body.put("location", "IT 楼");
        body.put("openTime", "08:00");
        body.put("closeTime", "22:00");
        MvcResult result = mockMvc.perform(post("/api/admin/rooms")
                        .header(HttpHeaders.AUTHORIZATION, bearer(adminToken))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(objectMapper.writeValueAsString(body)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0))
                .andExpect(jsonPath("$.data.status").value(1))
                .andReturn();
        return json(result).path("data").path("id").asLong();
    }

    private Map<String, Object> batchRequest(long roomId, LocalDate start, int weekday,
                                             String startTime, String endTime, int duration) {
        Map<String, Object> body = new LinkedHashMap<>();
        body.put("roomId", roomId);
        body.put("startDate", start.toString());
        body.put("endDate", start.toString());
        body.put("weekdays", List.of(weekday));
        body.put("startTime", startTime);
        body.put("endTime", endTime);
        body.put("durationMinutes", duration);
        body.put("capacity", 5);
        return body;
    }

    private void registerStudent(String studentNo) throws Exception {
        Map<String, Object> body = new LinkedHashMap<>();
        body.put("studentNo", studentNo);
        body.put("password", "Password@123");
        body.put("nickname", "时段测试");
        mockMvc.perform(post("/api/auth/register")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(objectMapper.writeValueAsString(body)))
                .andExpect(status().isOk());
    }

    private String adminToken() throws Exception {
        MvcResult captchaResult = mockMvc.perform(get("/api/auth/captcha"))
                .andExpect(status().isOk())
                .andReturn();
        String captchaId = json(captchaResult).path("data").path("captchaId").asText();
        String captchaCode = redisTemplate.opsForValue().get(com.seatflow.auth.service.CaptchaService.KEY_PREFIX + captchaId);
        Map<String, Object> body = new LinkedHashMap<>();
        body.put("studentNo", adminStudentNo);
        body.put("password", adminPassword);
        body.put("captchaId", captchaId);
        body.put("captchaCode", captchaCode);
        MvcResult result = mockMvc.perform(post("/api/auth/admin/login")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(objectMapper.writeValueAsString(body)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0))
                .andReturn();
        return json(result).path("data").path("token").asText();
    }

    private String login(String studentNo, String password) throws Exception {
        Map<String, Object> body = new LinkedHashMap<>();
        body.put("studentNo", studentNo);
        body.put("password", password);
        MvcResult result = mockMvc.perform(post("/api/auth/login")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(objectMapper.writeValueAsString(body)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0))
                .andReturn();
        return json(result).path("data").path("token").asText();
    }

    private JsonNode json(MvcResult result) throws Exception {
        return objectMapper.readTree(result.getResponse().getContentAsString(StandardCharsets.UTF_8));
    }

    private String bearer(String token) {
        return "Bearer " + token;
    }
}
