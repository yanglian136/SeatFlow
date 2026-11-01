package com.seatflow.user.dto;

import com.seatflow.entity.User;

import java.time.LocalDateTime;

public record UserProfileResponse(
        Long id,
        String studentNo,
        String nickname,
        String phone,
        Integer role,
        Integer violationCount,
        LocalDateTime banUntil,
        boolean banned,
        boolean passwordChangeRequired
) {

    public static UserProfileResponse from(User user) {
        LocalDateTime banUntil = user.getBanUntil();
        boolean banned = banUntil != null && banUntil.isAfter(LocalDateTime.now());
        return new UserProfileResponse(
                user.getId(),
                user.getStudentNo(),
                user.getNickname(),
                user.getPhone(),
                user.getRole(),
                user.getViolationCount(),
                banUntil,
                banned,
                Integer.valueOf(1).equals(user.getPasswordChangeRequired())
        );
    }
}
