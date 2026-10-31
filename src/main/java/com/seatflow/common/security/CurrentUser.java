package com.seatflow.common.security;

public record CurrentUser(Long id, String studentNo, Integer role) {

    public boolean isAdmin() {
        return role != null && role == 1;
    }
}
