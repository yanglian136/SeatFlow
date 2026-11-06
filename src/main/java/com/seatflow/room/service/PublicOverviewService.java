package com.seatflow.room.service;

import com.seatflow.room.dto.PublicOverviewResponse;
import com.seatflow.room.dto.RoomResponse;
import com.seatflow.room.dto.RoomSlotsResponse;
import com.seatflow.room.dto.SlotResponse;
import lombok.RequiredArgsConstructor;
import org.springframework.stereotype.Service;

import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.ZoneId;
import java.util.ArrayList;
import java.util.List;

@Service
@RequiredArgsConstructor
public class PublicOverviewService {

    private static final ZoneId ZONE = ZoneId.of("Asia/Shanghai");

    private final RoomService roomService;
    private final SlotService slotService;

    public PublicOverviewResponse today() {
        LocalDate today = LocalDate.now(ZONE);
        List<PublicOverviewResponse.RoomOverview> rooms = new ArrayList<>();
        int bookableSlots = 0;
        int totalSlots = 0;
        int bookableSeats = 0;
        for (RoomResponse room : roomService.list(false, null)) {
            // The board is a display, not an allocation read: remaining comes from the row, and the
            // Redis remain cache is left alone. See SlotService.query's useRemainCache.
            RoomSlotsResponse slots = slotService.query(room.id(), today, false, false);
            rooms.add(new PublicOverviewResponse.RoomOverview(
                    room.id(), room.name(), room.location(),
                    room.openTime(), room.closeTime(), slots.slots()));
            for (SlotResponse slot : slots.slots()) {
                totalSlots++;
                if (slot.bookable()) {
                    bookableSlots++;
                    bookableSeats += slot.remaining() == null ? 0 : slot.remaining();
                }
            }
        }
        return new PublicOverviewResponse(LocalDateTime.now(ZONE), today,
                bookableSlots, totalSlots, bookableSeats, rooms);
    }
}
