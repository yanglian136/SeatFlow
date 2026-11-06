package com.seatflow.room.service;

import com.seatflow.common.cache.TimedSnapshot;
import com.seatflow.room.dto.PublicOverviewResponse;
import com.seatflow.room.dto.RoomResponse;
import com.seatflow.room.dto.RoomSlotsResponse;
import com.seatflow.room.dto.SlotResponse;
import io.micrometer.core.instrument.Gauge;
import io.micrometer.core.instrument.MeterRegistry;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Service;

import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.ZoneId;
import java.util.ArrayList;
import java.util.List;

@Service
public class PublicOverviewService {

    private static final ZoneId ZONE = ZoneId.of("Asia/Shanghai");

    private final RoomService roomService;
    private final SlotService slotService;
    private final TimedSnapshot<PublicOverviewResponse> snapshot;

    public PublicOverviewService(RoomService roomService,
                                 SlotService slotService,
                                 MeterRegistry meterRegistry,
                                 @Value("${seatflow.overview.snapshot-seconds:35}") long snapshotSeconds) {
        this.roomService = roomService;
        this.slotService = slotService;
        this.snapshot = new TimedSnapshot<>(snapshotSeconds);
        Gauge.builder("seatflow.overview.snapshot.loads", snapshot, TimedSnapshot::loads)
                .description("Public board snapshots actually built from MySQL")
                .register(meterRegistry);
        Gauge.builder("seatflow.overview.snapshot.hits", snapshot, TimedSnapshot::hits)
                .description("Public board requests answered from the shared snapshot")
                .register(meterRegistry);
    }

    public PublicOverviewResponse today() {
        return snapshot.get(this::build);
    }

    private PublicOverviewResponse build() {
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
