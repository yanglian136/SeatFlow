package com.seatflow.admin.dto;

import com.seatflow.entity.User;

import java.time.LocalDateTime;

public record AdminUserResponse(
        Long id,
        String studentNo,
        String nickname,
        String phone,
        Integer role,
        Integer violationCount,
        LocalDateTime banUntil,
        boolean banned,
        LocalDateTime createdAt
) {

    public static AdminUserResponse from(User user, LocalDateTime now) {
        LocalDateTime banUntil = user.getBanUntil();
        boolean banned = banUntil != null && banUntil.isAfter(now);
        return new AdminUserResponse(
                user.getId(),
                user.getStudentNo(),
                user.getNickname(),
                user.getPhone(),
                user.getRole(),
                user.getViolationCount(),
                banUntil,
                banned,
                user.getCreatedAt()
        );
    }
}
