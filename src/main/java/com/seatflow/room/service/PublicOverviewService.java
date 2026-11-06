package com.seatflow.room.service;

import com.seatflow.common.cache.TimedSnapshot;
import com.seatflow.room.dto.PublicOverviewResponse;
import com.seatflow.room.dto.RoomResponse;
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
import java.util.Map;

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
        List<RoomResponse> enabledRooms = roomService.list(false, null);
        // One sweep, not one query pair per room: see SlotService.queryForBoard.
        Map<Long, List<SlotResponse>> slotsByRoom = slotService.queryForBoard(enabledRooms, today);
        List<PublicOverviewResponse.RoomOverview> rooms = new ArrayList<>();
        int bookableSlots = 0;
        int totalSlots = 0;
        int bookableSeats = 0;
        for (RoomResponse room : enabledRooms) {
            List<SlotResponse> slots = slotsByRoom.getOrDefault(room.id(), List.of());
            rooms.add(new PublicOverviewResponse.RoomOverview(
                    room.id(), room.name(), room.location(),
                    room.openTime(), room.closeTime(), slots));
            for (SlotResponse slot : slots) {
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
