package com.seatflow.auth.dto;

public record CaptchaResponse(
        String captchaId,
        String image,
        long expiresIn
) {
}
