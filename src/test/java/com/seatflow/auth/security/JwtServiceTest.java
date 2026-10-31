package com.seatflow.auth.security;

import com.seatflow.common.exception.BusinessException;
import com.seatflow.config.JwtProperties;
import com.seatflow.entity.User;
import org.junit.jupiter.api.Test;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class JwtServiceTest {

    private static final String SECRET = "unit-test-secret-0123456789abcdef0123456789";

    private JwtService newService(long expireHours) {
        JwtProperties properties = new JwtProperties();
        properties.setSecret(SECRET);
        properties.setIssuer("seatflow-test");
        properties.setExpireHours(expireHours);
        return new JwtService(properties);
    }

    private User user() {
        User user = new User();
        user.setId(42L);
        user.setStudentNo("20260042");
        user.setRole(0);
        return user;
    }

    @Test
    void generatesAndParsesToken() {
        JwtService service = newService(2);
        String token = service.generateToken(user());

        JwtPayload payload = service.parseToken(token);

        assertThat(payload.user().id()).isEqualTo(42L);
        assertThat(payload.user().studentNo()).isEqualTo("20260042");
        assertThat(payload.user().role()).isZero();
        assertThat(payload.jti()).isNotBlank();
        assertThat(payload.expiresAt()).isAfter(java.time.Instant.now());
        assertThat(service.getExpiresInSeconds()).isEqualTo(7200);
    }

    @Test
    void rejectsTamperedToken() {
        JwtService service = newService(2);
        String token = service.generateToken(user());

        assertThatThrownBy(() -> service.parseToken(token + "tampered"))
                .isInstanceOfSatisfying(BusinessException.class,
                        exception -> assertThat(exception.getCode()).isEqualTo(10002));
    }

    @Test
    void reportsExpiredToken() {
        JwtService service = newService(-1);
        String token = service.generateToken(user());

        assertThatThrownBy(() -> service.parseToken(token))
                .isInstanceOfSatisfying(BusinessException.class,
                        exception -> assertThat(exception.getCode()).isEqualTo(10003));
    }

    @Test
    void rejectsTooShortSecret() {
        JwtProperties properties = new JwtProperties();
        properties.setSecret("too-short");

        assertThatThrownBy(() -> new JwtService(properties))
                .isInstanceOf(IllegalStateException.class);
    }

    @Test
    void rejectsMissingSecret() {
        JwtProperties properties = new JwtProperties();
        properties.setSecret("");

        assertThatThrownBy(() -> new JwtService(properties))
                .isInstanceOf(IllegalStateException.class);
    }
}
