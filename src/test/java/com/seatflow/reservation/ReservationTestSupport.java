package com.seatflow.reservation;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.seatflow.auth.security.JwtService;
import com.seatflow.auth.service.CaptchaService;
import com.seatflow.room.service.SlotRemainCache;
import org.junit.jupiter.api.AfterEach;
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
import java.time.LocalTime;
import java.time.ZoneId;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.UUID;

import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

@SpringBootTest
@AutoConfigureMockMvc
@ActiveProfiles("integration")
public abstract class ReservationTestSupport {

    protected static final ZoneId ZONE = ZoneId.of("Asia/Shanghai");
    protected static final String ROOM_PREFIX = "IT-RSV-ROOM-";
    protected static final String USER_PREFIX = "IT-RSV-";
    protected static final String CONC_PREFIX = "IT-CONC-";

    @Autowired
    protected MockMvc mockMvc;

    @Autowired
    protected ObjectMapper objectMapper;

    @Autowired
    protected JdbcTemplate jdbcTemplate;

    @Autowired
    protected StringRedisTemplate redisTemplate;

    @Autowired
    protected JwtService jwtService;

    @Value("${seatflow.admin.student-no}")
    protected String adminStudentNo;

    @Value("${seatflow.admin.password}")
    protected String adminPassword;

    @AfterEach
    void cleanUpReservationData() {
        jdbcTemplate.update("""
                DELETE n FROM notification n
                JOIN `user` u ON n.user_id = u.id
                WHERE u.student_no LIKE 'IT-RSV-%' OR u.student_no LIKE 'IT-CONC-%'
                """);
        jdbcTemplate.update("""
                DELETE w FROM waitlist w
                JOIN time_slot s ON w.slot_id = s.id
                JOIN room rm ON s.room_id = rm.id
                WHERE rm.name LIKE 'IT-RSV-ROOM-%' OR rm.name LIKE 'IT-CONC-ROOM-%'
                """);
        jdbcTemplate.update("""
                DELETE ci FROM check_in ci
                JOIN reservation r ON ci.reservation_id = r.id
                JOIN time_slot s ON r.slot_id = s.id
                JOIN room rm ON s.room_id = rm.id
                WHERE rm.name LIKE 'IT-RSV-ROOM-%' OR rm.name LIKE 'IT-CONC-ROOM-%'
                """);
        jdbcTemplate.update("""
                DELETE v FROM violation v
                JOIN reservation r ON v.reservation_id = r.id
                JOIN time_slot s ON r.slot_id = s.id
                JOIN room rm ON s.room_id = rm.id
                WHERE rm.name LIKE 'IT-RSV-ROOM-%' OR rm.name LIKE 'IT-CONC-ROOM-%'
                """);
        jdbcTemplate.update("""
                DELETE r FROM reservation r
                JOIN time_slot s ON r.slot_id = s.id
                JOIN room rm ON s.room_id = rm.id
                WHERE rm.name LIKE 'IT-RSV-ROOM-%' OR rm.name LIKE 'IT-CONC-ROOM-%'
                """);
        jdbcTemplate.update("""
                DELETE FROM time_slot
                WHERE room_id IN (SELECT id FROM room WHERE name LIKE 'IT-RSV-ROOM-%' OR name LIKE 'IT-CONC-ROOM-%')
                """);
        jdbcTemplate.update("DELETE FROM room WHERE name LIKE 'IT-RSV-ROOM-%' OR name LIKE 'IT-CONC-ROOM-%'");
        jdbcTemplate.update("DELETE FROM `user` WHERE student_no LIKE 'IT-RSV-%' OR student_no LIKE 'IT-CONC-%'");
        Set<String> keys = redisTemplate.keys("seatflow:*");
        if (keys != null && !keys.isEmpty()) {
            redisTemplate.delete(keys);
        }
    }

    protected String login(String studentNo, String password) throws Exception {
        MvcResult result = mockMvc.perform(post("/api/auth/login")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(objectMapper.writeValueAsString(Map.of(
                                "studentNo", studentNo,
                                "password", password))))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0))
                .andReturn();
        return json(result).path("data").path("token").asText();
    }

    protected String adminToken() throws Exception {
        MvcResult captchaResult = mockMvc.perform(get("/api/auth/captcha"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0))
                .andReturn();
        JsonNode captcha = json(captchaResult).path("data");
        String captchaId = captcha.path("captchaId").asText();
        String captchaCode = redisTemplate.opsForValue().get(CaptchaService.KEY_PREFIX + captchaId);
        if (captchaCode == null || captchaCode.isBlank()) {
            throw new IllegalStateException("Captcha code not found in Redis");
        }
        MvcResult result = mockMvc.perform(post("/api/auth/admin/login")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(objectMapper.writeValueAsString(Map.of(
                                "studentNo", adminStudentNo,
                                "password", adminPassword,
                                "captchaId", captchaId,
                                "captchaCode", captchaCode))))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0))
                .andReturn();
        return json(result).path("data").path("token").asText();
    }

    protected String registerAndLogin(String prefix) throws Exception {
        String studentNo = prefix + UUID.randomUUID().toString().replace("-", "").substring(0, 10);
        mockMvc.perform(post("/api/auth/register")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(objectMapper.writeValueAsString(Map.of(
                                "studentNo", studentNo,
                                "password", "Password@123",
                                "nickname", "预约测试"))))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0));
        return login(studentNo, "Password@123");
    }

    protected long createRoom(String adminToken, String name) throws Exception {
        Map<String, Object> body = new LinkedHashMap<>();
        body.put("name", name);
        body.put("location", "IT 测试楼");
        body.put("openTime", "00:00");
        body.put("closeTime", "23:59");
        MvcResult result = mockMvc.perform(post("/api/admin/rooms")
                        .header(HttpHeaders.AUTHORIZATION, bearer(adminToken))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(objectMapper.writeValueAsString(body)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0))
                .andReturn();
        return json(result).path("data").path("id").asLong();
    }

    protected void batchSlots(String adminToken, long roomId, LocalDate date, LocalTime start,
                              LocalTime end, int durationMinutes, int capacity) throws Exception {
        Map<String, Object> body = new LinkedHashMap<>();
        body.put("roomId", roomId);
        body.put("startDate", date.toString());
        body.put("endDate", date.toString());
        body.put("weekdays", List.of(date.getDayOfWeek().getValue()));
        body.put("startTime", start.toString());
        body.put("endTime", end.toString());
        body.put("durationMinutes", durationMinutes);
        body.put("capacity", capacity);
        mockMvc.perform(post("/api/admin/slots/batch")
                        .header(HttpHeaders.AUTHORIZATION, bearer(adminToken))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(objectMapper.writeValueAsString(body)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0));
    }

    protected List<Long> slotIds(long roomId, LocalDate date) {
        return jdbcTemplate.queryForList(
                "SELECT id FROM time_slot WHERE room_id = ? AND slot_date = ? ORDER BY start_time",
                Long.class, roomId, date);
    }

    protected JsonNode json(MvcResult result) throws Exception {
        return objectMapper.readTree(result.getResponse().getContentAsString(StandardCharsets.UTF_8));
    }

    protected String bearer(String token) {
        return "Bearer " + token;
    }

    protected Long userId(String token) {
        return jwtService.parseToken(token).user().id();
    }

    protected String reservationJson(long slotId) throws Exception {
        return objectMapper.writeValueAsString(Map.of("slotId", slotId));
    }

    protected String checkinJson(String code) throws Exception {
        return objectMapper.writeValueAsString(Map.of("checkinCode", code));
    }

    protected JsonNode createReservationSuccess(String token, long slotId) throws Exception {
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

    protected String uniqueRoomName(String prefix) {
        return prefix + UUID.randomUUID().toString().replace("-", "").substring(0, 8);
    }

    protected LocalTime nearStartTime() {
        LocalTime start = LocalTime.now(ZONE).plusMinutes(10).withSecond(0).withNano(0);
        if (!start.plusMinutes(30).isBefore(LocalTime.of(23, 59))) {
            throw new IllegalStateException("Test is too close to midnight for near-start slot");
        }
        return start;
    }

    protected String remainKey(long slotId) {
        return SlotRemainCache.KEY_PREFIX + slotId;
    }
}
