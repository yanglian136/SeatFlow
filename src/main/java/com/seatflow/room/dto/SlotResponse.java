package com.seatflow.room.dto;

import java.time.LocalTime;

public record SlotResponse(
        Long slotId,
        LocalTime startTime,
        LocalTime endTime,
        Integer capacity,
        Integer remaining,
        String status,
        boolean bookable
) {
}
