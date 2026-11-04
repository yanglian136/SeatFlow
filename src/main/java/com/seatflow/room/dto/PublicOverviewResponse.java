package com.seatflow.room.dto;

import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.LocalTime;
import java.util.List;

/**
 * 登录页公开概览：只有房间与今日时段的余量，不含任何个人数据。
 * 数字都由 slots 现算，而且只统计"现在能约"的余量——把已经结束的时段算进"空闲座位"
 * 会给出一个漂亮但错误的数字。
 */
public record PublicOverviewResponse(
        LocalDateTime serverTime,
        LocalDate date,
        int bookableSlots,
        int totalSlots,
        int bookableSeats,
        List<RoomOverview> rooms
) {

    public record RoomOverview(
            Long roomId,
            String name,
            String location,
            LocalTime openTime,
            LocalTime closeTime,
            List<SlotResponse> slots
    ) {
    }
}
