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
        int originalVersion = jdbcTemplate.queryForObject(
                "SELECT token_version FROM `user` WHERE student_no = ?", Integer.class, adminStudentNo);
        try {
            jdbcTemplate.update("UPDATE `user` SET password_change_required = 1 WHERE student_no = ?", adminStudentNo);

            String restricted = adminLogin(adminPassword, true);
            mockMvc.perform(get("/api/admin/rooms").header(HttpHeaders.AUTHORIZATION, bearer(restricted)))
                    .andExpect(status().isForbidden())
                    .andExpect(jsonPath("$.code").value(20006));
            mockMvc.perform(get("/api/users/me").header(HttpHeaders.AUTHORIZATION, bearer(restricted)))
                    .andExpect(status().isOk())
                    .andExpect(jsonPath("$.data.passwordChangeRequired").value(true));

            // A pending-change token must still be able to log itself out, and doing so must not
            // disturb the other pending session above.
            String secondRestricted = adminLogin(adminPassword, true);
            mockMvc.perform(post("/api/auth/logout").header(HttpHeaders.AUTHORIZATION, bearer(secondRestricted)))
                    .andExpect(status().isOk())
                    .andExpect(jsonPath("$.code").value(0));
            mockMvc.perform(get("/api/users/me").header(HttpHeaders.AUTHORIZATION, bearer(secondRestricted)))
                    .andExpect(status().isUnauthorized())
                    .andExpect(jsonPath("$.code").value(10002));
            mockMvc.perform(get("/api/users/me").header(HttpHeaders.AUTHORIZATION, bearer(restricted)))
                    .andExpect(status().isOk());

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

            // Changing the password bumps token_version, so the old token is now simply invalid -
            // stricter than the "still restricted" snapshot it used to be.
            mockMvc.perform(get("/api/admin/rooms").header(HttpHeaders.AUTHORIZATION, bearer(restricted)))
                    .andExpect(status().isUnauthorized())
                    .andExpect(jsonPath("$.code").value(10002));

            String fresh = adminLogin(REPLACEMENT, false);
            mockMvc.perform(get("/api/users/me").header(HttpHeaders.AUTHORIZATION, bearer(fresh)))
                    .andExpect(status().isOk())
                    .andExpect(jsonPath("$.data.passwordChangeRequired").value(false));
            mockMvc.perform(get("/api/admin/rooms").header(HttpHeaders.AUTHORIZATION, bearer(fresh)))
                    .andExpect(status().isOk());
        } finally {
            jdbcTemplate.update("UPDATE `user` SET password = ?, password_change_required = 0,"
                            + " token_version = ? WHERE student_no = ?",
                    originalHash, originalVersion, adminStudentNo);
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

    @Test
    void passwordChangeAndAdminResetKillEveryOtherSession() throws Exception {
        String studentNo = "IT-" + UUID.randomUUID().toString().replace("-", "").substring(0, 10);
        mockMvc.perform(post("/api/auth/register")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(json(Map.of("studentNo", studentNo, "password", "Password@123", "nickname", "踢线测试"))))
                .andExpect(status().isOk());
        Long userId = jdbcTemplate.queryForObject(
                "SELECT id FROM `user` WHERE student_no = ?", Long.class, studentNo);
        try {
            String deviceA = studentLogin(studentNo, "Password@123");
            String deviceB = studentLogin(studentNo, "Password@123");
            mockMvc.perform(get("/api/users/me").header(HttpHeaders.AUTHORIZATION, bearer(deviceB)))
                    .andExpect(status().isOk());

            mockMvc.perform(put("/api/users/me/password")
                            .header(HttpHeaders.AUTHORIZATION, bearer(deviceA))
                            .contentType(MediaType.APPLICATION_JSON)
                            .content(passwordJson("Password@123", "OwnChoice@123")))
                    .andExpect(status().isOk())
                    .andExpect(jsonPath("$.code").value(0));

            // Both sessions die, not only the one that submitted the change.
            mockMvc.perform(get("/api/users/me").header(HttpHeaders.AUTHORIZATION, bearer(deviceA)))
                    .andExpect(status().isUnauthorized())
                    .andExpect(jsonPath("$.code").value(10002));
            mockMvc.perform(get("/api/users/me").header(HttpHeaders.AUTHORIZATION, bearer(deviceB)))
                    .andExpect(status().isUnauthorized())
                    .andExpect(jsonPath("$.code").value(10002));
            assertThat(jdbcTemplate.queryForObject(
                    "SELECT token_version FROM `user` WHERE id = ?", Integer.class, userId)).isEqualTo(1);

            String relogin = studentLogin(studentNo, "OwnChoice@123");
            mockMvc.perform(get("/api/users/me").header(HttpHeaders.AUTHORIZATION, bearer(relogin)))
                    .andExpect(status().isOk());

            String adminToken = adminLogin(adminPassword, false);
            mockMvc.perform(put("/api/admin/users/" + userId + "/password")
                            .header(HttpHeaders.AUTHORIZATION, bearer(adminToken))
                            .contentType(MediaType.APPLICATION_JSON)
                            .content(json(Map.of("newPassword", "TempReset@123"))))
                    .andExpect(status().isOk())
                    .andExpect(jsonPath("$.code").value(0));
            mockMvc.perform(get("/api/users/me").header(HttpHeaders.AUTHORIZATION, bearer(relogin)))
                    .andExpect(status().isUnauthorized())
                    .andExpect(jsonPath("$.code").value(10002));
            assertThat(jdbcTemplate.queryForObject(
                    "SELECT token_version FROM `user` WHERE id = ?", Integer.class, userId)).isEqualTo(2);

            String afterReset = studentLogin(studentNo, "TempReset@123");
            mockMvc.perform(get("/api/users/me").header(HttpHeaders.AUTHORIZATION, bearer(afterReset)))
                    .andExpect(status().isOk())
                    .andExpect(jsonPath("$.data.passwordChangeRequired").value(true));
        } finally {
            jdbcTemplate.update("DELETE FROM `user` WHERE id = ?", userId);
        }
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
