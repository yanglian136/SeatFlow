package com.seatflow.auth;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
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
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.UUID;

import static org.assertj.core.api.Assertions.assertThat;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.put;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

@SpringBootTest
@AutoConfigureMockMvc
@ActiveProfiles("integration")
class AdminPasswordChangeIT {

    private static final String REPLACEMENT = "Rotated@123456";

    @Autowired
    private MockMvc mockMvc;

    @Autowired
    private ObjectMapper objectMapper;

    @Autowired
    private JdbcTemplate jdbcTemplate;

    @Autowired
    private StringRedisTemplate redisTemplate;

    @Value("${seatflow.admin.student-no}")
    private String adminStudentNo;

    @Value("${seatflow.admin.password}")
    private String adminPassword;

    @Test
    void bootstrapPasswordMustBeReplacedBeforeAdminApisOpen() throws Exception {
        String originalHash = jdbcTemplate.queryForObject(
                "SELECT password FROM `user` WHERE student_no = ?", String.class, adminStudentNo);
        try {
            jdbcTemplate.update("UPDATE `user` SET password_change_required = 1 WHERE student_no = ?", adminStudentNo);

            String restricted = adminLogin(adminPassword, true);
            mockMvc.perform(get("/api/admin/rooms").header(HttpHeaders.AUTHORIZATION, bearer(restricted)))
                    .andExpect(status().isForbidden())
                    .andExpect(jsonPath("$.code").value(20006));
            mockMvc.perform(get("/api/users/me").header(HttpHeaders.AUTHORIZATION, bearer(restricted)))
                    .andExpect(status().isOk())
                    .andExpect(jsonPath("$.data.passwordChangeRequired").value(true));

            mockMvc.perform(put("/api/users/me/password")
                            .header(HttpHeaders.AUTHORIZATION, bearer(restricted))
                            .contentType(MediaType.APPLICATION_JSON)
                            .content(passwordJson("Definitely@Wrong1", REPLACEMENT)))
                    .andExpect(status().isBadRequest())
                    .andExpect(jsonPath("$.code").value(20007));
            mockMvc.perform(put("/api/users/me/password")
                            .header(HttpHeaders.AUTHORIZATION, bearer(restricted))
                            .contentType(MediaType.APPLICATION_JSON)
                            .content(passwordJson(adminPassword, REPLACEMENT)))
                    .andExpect(status().isOk())
                    .andExpect(jsonPath("$.code").value(0));

            // The restriction is a snapshot in the old token, so it stays closed until a new login.
            mockMvc.perform(get("/api/admin/rooms").header(HttpHeaders.AUTHORIZATION, bearer(restricted)))
                    .andExpect(status().isForbidden())
                    .andExpect(jsonPath("$.code").value(20006));

            String fresh = adminLogin(REPLACEMENT, false);
            mockMvc.perform(get("/api/users/me").header(HttpHeaders.AUTHORIZATION, bearer(fresh)))
                    .andExpect(status().isOk())
                    .andExpect(jsonPath("$.data.passwordChangeRequired").value(false));
            mockMvc.perform(get("/api/admin/rooms").header(HttpHeaders.AUTHORIZATION, bearer(fresh)))
                    .andExpect(status().isOk());
        } finally {
            jdbcTemplate.update("UPDATE `user` SET password = ?, password_change_required = 0 WHERE student_no = ?",
                    originalHash, adminStudentNo);
        }
    }

    @Test
    void adminResetPasswordForcesTheUserToChooseANewOne() throws Exception {
        String token = adminLogin(adminPassword, false);
        String studentNo = "IT-" + UUID.randomUUID().toString().replace("-", "").substring(0, 10);
        mockMvc.perform(post("/api/auth/register")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(json(Map.of("studentNo", studentNo, "password", "Password@123", "nickname", "改密测试"))))
                .andExpect(status().isOk());
        Long userId = jdbcTemplate.queryForObject(
                "SELECT id FROM `user` WHERE student_no = ?", Long.class, studentNo);

        mockMvc.perform(put("/api/admin/users/" + userId + "/password")
                        .header(HttpHeaders.AUTHORIZATION, bearer(token))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(json(Map.of("newPassword", "TempReset@123"))))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0));
        assertThat(jdbcTemplate.queryForObject(
                "SELECT password_change_required FROM `user` WHERE id = ?", Integer.class, userId)).isEqualTo(1);

        String resetToken = studentLogin(studentNo, "TempReset@123");
        mockMvc.perform(get("/api/users/me/violations").header(HttpHeaders.AUTHORIZATION, bearer(resetToken)))
                .andExpect(status().isForbidden())
                .andExpect(jsonPath("$.code").value(20006));
        mockMvc.perform(put("/api/users/me/password")
                        .header(HttpHeaders.AUTHORIZATION, bearer(resetToken))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(passwordJson("TempReset@123", "MyOwn@123456")))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0));

        String ownToken = studentLogin(studentNo, "MyOwn@123456");
        mockMvc.perform(get("/api/users/me/violations").header(HttpHeaders.AUTHORIZATION, bearer(ownToken)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0));

        jdbcTemplate.update("DELETE FROM `user` WHERE id = ?", userId);
    }

    private String adminLogin(String password, boolean expectChange) throws Exception {
        String captchaId = json(mockMvc.perform(get("/api/auth/captcha")).andExpect(status().isOk()).andReturn())
                .path("data").path("captchaId").asText();
        String code = redisTemplate.opsForValue().get("seatflow:captcha:" + captchaId);
        if (code == null || code.isBlank()) {
            throw new IllegalStateException("Captcha code not found in Redis");
        }
        MvcResult result = mockMvc.perform(post("/api/auth/admin/login")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(json(Map.of("studentNo", adminStudentNo, "password", password,
                                "captchaId", captchaId, "captchaCode", code))))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.user.passwordChangeRequired").value(expectChange))
                .andReturn();
        return json(result).path("data").path("token").asText();
    }

    private String studentLogin(String studentNo, String password) throws Exception {
        MvcResult result = mockMvc.perform(post("/api/auth/login")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(json(Map.of("studentNo", studentNo, "password", password))))
                .andExpect(status().isOk())
                .andReturn();
        return json(result).path("data").path("token").asText();
    }

    private String passwordJson(String oldPassword, String newPassword) throws Exception {
        Map<String, Object> body = new LinkedHashMap<>();
        body.put("oldPassword", oldPassword);
        body.put("newPassword", newPassword);
        return objectMapper.writeValueAsString(body);
    }

    private String json(Map<String, Object> body) throws Exception {
        return objectMapper.writeValueAsString(body);
    }

    private JsonNode json(MvcResult result) throws Exception {
        return objectMapper.readTree(result.getResponse().getContentAsString(StandardCharsets.UTF_8));
    }

    private String bearer(String token) {
        return "Bearer " + token;
    }
}
