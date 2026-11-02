package com.seatflow.auth.security;

import com.seatflow.common.security.CurrentUser;

import java.time.Instant;

public record JwtPayload(CurrentUser user, String jti, Instant expiresAt,
                         boolean passwordChangeRequired, int tokenVersion) {
}
