package com.seatflow.room.dto;

import java.time.LocalDate;
import java.util.List;

public record RoomSlotsResponse(
        Long roomId,
        String roomName,
        LocalDate date,
        List<SlotResponse> slots
) {
}
