package com.seatflow.common.security;

import com.seatflow.common.exception.BusinessException;
import com.seatflow.common.exception.ErrorCode;

import java.util.Objects;

public final class UserContext {

    private static final ThreadLocal<CurrentUser> HOLDER = new ThreadLocal<>();

    private UserContext() {
    }

    public static void set(CurrentUser user) {
        HOLDER.set(Objects.requireNonNull(user, "current user must not be null"));
    }

    public static CurrentUser get() {
        CurrentUser user = HOLDER.get();
        if (user == null) {
            throw new BusinessException(ErrorCode.UNAUTHORIZED);
        }
        return user;
    }

    public static Long requireUserId() {
        return get().id();
    }

    public static void requireAdmin() {
        if (!get().isAdmin()) {
            throw new BusinessException(ErrorCode.FORBIDDEN);
        }
    }

    public static void clear() {
        HOLDER.remove();
    }
}
