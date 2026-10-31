package com.seatflow.auth;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.test.autoconfigure.web.servlet.AutoConfigureMockMvc;
import org.springframework.boot.test.context.SpringBootTest;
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
class AuthFlowIT {

    @Autowired
    private MockMvc mockMvc;

    @Autowired
    private ObjectMapper objectMapper;

    @Autowired
    private JdbcTemplate jdbcTemplate;

    @Value("${seatflow.admin.student-no}")
    private String adminStudentNo;

    @Value("${seatflow.admin.password}")
    private String adminPassword;

    @AfterEach
    void cleanUpTestUsers() {
        jdbcTemplate.update("""
                DELETE n FROM notification n
                JOIN `user` u ON n.user_id = u.id
                WHERE u.student_no LIKE 'IT-%'
                """);
        jdbcTemplate.update("DELETE FROM `user` WHERE student_no LIKE 'IT-%'");
    }

    @Test
    void registerLoginProfileAndViolationsFlow() throws Exception {
        String studentNo = uniqueStudentNo();
        register(studentNo, "Password@123", "集成测试");
        String storedPassword = jdbcTemplate.queryForObject(
                "SELECT password FROM `user` WHERE student_no = ?", String.class, studentNo);
        assertThat(storedPassword).startsWith("$2");

        String token = login(studentNo, "Password@123");
        mockMvc.perform(get("/api/users/me").header(HttpHeaders.AUTHORIZATION, bearer(token)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0))
                .andExpect(jsonPath("$.data.studentNo").value(studentNo))
                .andExpect(jsonPath("$.data.role").value(0))
                .andExpect(jsonPath("$.data.banned").value(false))
                .andExpect(jsonPath("$.data.password").doesNotExist());

        Map<String, Object> update = new LinkedHashMap<>();
        update.put("nickname", "更新昵称");
        update.put("phone", "13800000000");
        mockMvc.perform(put("/api/users/me")
                        .header(HttpHeaders.AUTHORIZATION, bearer(token))
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(objectMapper.writeValueAsString(update)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.nickname").value("更新昵称"))
                .andExpect(jsonPath("$.data.phone").value("13800000000"));

        mockMvc.perform(get("/api/users/me/violations").header(HttpHeaders.AUTHORIZATION, bearer(token)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.violationCount").value(0))
                .andExpect(jsonPath("$.data.banned").value(false))
                .andExpect(jsonPath("$.data.records.total").value(0))
                .andExpect(jsonPath("$.data.records.records").isEmpty());
    }

    @Test
    void rejectsDuplicateRegistrationAndInvalidCredentials() throws Exception {
        String studentNo = uniqueStudentNo();
        register(studentNo, "Password@123", "重复测试");

        mockMvc.perform(post("/api/auth/register")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(registerJson(studentNo, "Password@123", "重复测试")))
                .andExpect(status().isConflict())
                .andExpect(jsonPath("$.code").value(20001));

        mockMvc.perform(post("/api/auth/login")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(loginJson(studentNo, "wrong-password")))
                .andExpect(status().isUnauthorized())
                .andExpect(jsonPath("$.code").value(20002));

        mockMvc.perform(post("/api/auth/register")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(registerJson(uniqueStudentNo(), "short", "短密码")))
                .andExpect(status().isBadRequest())
                .andExpect(jsonPath("$.code").value(10001));
    }

    @Test
    void rejectsMissingOrInvalidToken() throws Exception {
        mockMvc.perform(get("/api/users/me"))
                .andExpect(status().isUnauthorized())
                .andExpect(jsonPath("$.code").value(10002));

        mockMvc.perform(get("/api/users/me").header(HttpHeaders.AUTHORIZATION, "Bearer invalid-token"))
                .andExpect(status().isUnauthorized())
                .andExpect(jsonPath("$.code").value(10002));
    }

    @Test
    void seededAdminCanLoginWithAdminRole() throws Exception {
        String token = login(adminStudentNo, adminPassword);

        mockMvc.perform(get("/api/users/me").header(HttpHeaders.AUTHORIZATION, bearer(token)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.data.studentNo").value(adminStudentNo))
                .andExpect(jsonPath("$.data.role").value(1));
    }

    private void register(String studentNo, String password, String nickname) throws Exception {
        mockMvc.perform(post("/api/auth/register")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(registerJson(studentNo, password, nickname)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0))
                .andExpect(jsonPath("$.data.studentNo").value(studentNo))
                .andExpect(jsonPath("$.data.role").value(0));
    }

    private String login(String studentNo, String password) throws Exception {
        MvcResult result = mockMvc.perform(post("/api/auth/login")
                        .contentType(MediaType.APPLICATION_JSON)
                        .content(loginJson(studentNo, password)))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.code").value(0))
                .andExpect(jsonPath("$.data.token").isNotEmpty())
                .andExpect(jsonPath("$.data.expiresIn").value(7200))
                .andReturn();
        JsonNode body = objectMapper.readTree(result.getResponse().getContentAsString(StandardCharsets.UTF_8));
        return body.path("data").path("token").asText();
    }

    private String registerJson(String studentNo, String password, String nickname) throws Exception {
        Map<String, Object> body = new LinkedHashMap<>();
        body.put("studentNo", studentNo);
        body.put("password", password);
        body.put("nickname", nickname);
        return objectMapper.writeValueAsString(body);
    }

    private String loginJson(String studentNo, String password) throws Exception {
        Map<String, Object> body = new LinkedHashMap<>();
        body.put("studentNo", studentNo);
        body.put("password", password);
        return objectMapper.writeValueAsString(body);
    }

    private String bearer(String token) {
        return "Bearer " + token;
    }

    private String uniqueStudentNo() {
        return "IT-" + UUID.randomUUID().toString().replace("-", "").substring(0, 10);
    }
}
