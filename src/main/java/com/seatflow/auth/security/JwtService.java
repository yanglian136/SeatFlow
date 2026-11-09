package com.seatflow.auth.security;

import com.seatflow.common.exception.BusinessException;
import com.seatflow.common.exception.ErrorCode;
import com.seatflow.common.security.CurrentUser;
import com.seatflow.config.JwtProperties;
import com.seatflow.entity.User;
import io.jsonwebtoken.Claims;
import io.jsonwebtoken.ExpiredJwtException;
import io.jsonwebtoken.JwtException;
import io.jsonwebtoken.Jwts;
import io.jsonwebtoken.security.Keys;
import org.springframework.stereotype.Component;

import javax.crypto.SecretKey;
import java.nio.charset.StandardCharsets;
import java.time.Clock;
import java.time.Instant;
import java.time.temporal.ChronoUnit;
import java.util.Date;
import java.util.UUID;

@Component
public class JwtService {

    private static final int MIN_SECRET_BYTES = 32;

    private final JwtProperties properties;
    private final SecretKey secretKey;
    private final Clock clock;

    public JwtService(JwtProperties properties, Clock clock) {
        this.properties = properties;
        this.clock = clock;
        String secret = properties.getSecret();
        byte[] keyBytes = secret == null ? new byte[0] : secret.getBytes(StandardCharsets.UTF_8);
        if (keyBytes.length < MIN_SECRET_BYTES) {
            throw new IllegalStateException("seatflow.jwt.secret must be at least 32 bytes. Containers get it from"
                    + " configtree:/run/secrets/seatflow.jwt.secret; an IDE run needs the JWT_SECRET environment"
                    + " variable (bash scripts/idea-env.sh prints all four credentials to paste).");
        }
        this.secretKey = Keys.hmacShaKeyFor(keyBytes);
    }

    public String generateToken(User user) {
        if (user.getId() == null || user.getStudentNo() == null || user.getRole() == null) {
            throw new IllegalArgumentException("user id, studentNo and role are required");
        }
        Instant issuedAt = clock.instant();
        Instant expiresAt = issuedAt.plus(properties.getExpireHours(), ChronoUnit.HOURS);
        boolean passwordChangeRequired = Integer.valueOf(1).equals(user.getPasswordChangeRequired());
        int tokenVersion = user.getTokenVersion() == null ? 0 : user.getTokenVersion();
        return Jwts.builder()
                .issuer(properties.getIssuer())
                .subject(user.getId().toString())
                .id(UUID.randomUUID().toString())
                .claim("studentNo", user.getStudentNo())
                .claim("role", user.getRole())
                // Snapshot of the flag at login: changing the password does not un-restrict this
                // token, the client has to log in again and get a fresh one.
                .claim("pwd", passwordChangeRequired)
                // Bumped by password change / admin reset; the interceptor rejects older versions.
                .claim("tv", tokenVersion)
                .issuedAt(Date.from(issuedAt))
                .expiration(Date.from(expiresAt))
                .signWith(secretKey)
                .compact();
    }

    public JwtPayload parseToken(String token) {
        Claims claims;
        try {
            claims = Jwts.parser()
                    .verifyWith(secretKey)
                    .requireIssuer(properties.getIssuer())
                    // jjwt validates exp/nbf against its own system clock by default; with an
                    // injected (offset) issuance clock that would expire every token immediately.
                    .clock(() -> java.util.Date.from(clock.instant()))
                    .build()
                    .parseSignedClaims(token)
                    .getPayload();
        } catch (ExpiredJwtException exception) {
            throw new BusinessException(ErrorCode.TOKEN_EXPIRED);
        } catch (JwtException | IllegalArgumentException exception) {
            throw new BusinessException(ErrorCode.UNAUTHORIZED);
        }

        Long userId = parseUserId(claims.getSubject());
        Object roleClaim = claims.get("role");
        Object studentNoClaim = claims.get("studentNo");
        if (!(roleClaim instanceof Number roleNumber) || !(studentNoClaim instanceof String studentNo)) {
            throw new BusinessException(ErrorCode.UNAUTHORIZED);
        }
        CurrentUser user = new CurrentUser(userId, studentNo, roleNumber.intValue());
        boolean passwordChangeRequired = Boolean.TRUE.equals(claims.get("pwd"));
        return new JwtPayload(user, claims.getId(), claims.getExpiration().toInstant(),
                passwordChangeRequired, readTokenVersion(claims.get("tv")));
    }

    /** Tokens minted before the claim existed carry no version and stay valid until they expire. */
    private int readTokenVersion(Object claim) {
        if (claim instanceof Number number) {
            return number.intValue();
        }
        return 0;
    }

    public long getExpiresInSeconds() {
        return properties.getExpireHours() * 3600;
    }

    private Long parseUserId(String subject) {
        try {
            return Long.valueOf(subject);
        } catch (NumberFormatException | NullPointerException exception) {
            throw new BusinessException(ErrorCode.UNAUTHORIZED);
        }
    }
}
