package com.seatflow.auth.dto;

import com.seatflow.user.dto.UserProfileResponse;

public record LoginResponse(
        String token,
        String tokenType,
        long expiresIn,
        UserProfileResponse user
) {
}
