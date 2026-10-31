package com.seatflow.reservation.service;

public final class ReservationStatusText {

    private ReservationStatusText() {
    }

    public static String of(Integer status) {
        if (status == null) {
            return "未知";
        }
        return switch (status) {
            case 0 -> "待签到";
            case 1 -> "已签到";
            case 2 -> "已取消";
            case 3 -> "超时取消";
            default -> "未知";
        };
    }
}
