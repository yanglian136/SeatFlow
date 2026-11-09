package com.seatflow.room.service;

import com.seatflow.common.cache.TimedSnapshot;
import com.seatflow.room.dto.PublicOverviewResponse;
import com.seatflow.room.dto.RoomResponse;
import com.seatflow.room.dto.SlotResponse;
import io.micrometer.core.instrument.FunctionCounter;
import io.micrometer.core.instrument.Gauge;
import io.micrometer.core.instrument.MeterRegistry;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Service;

import java.time.Clock;
import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.ZoneId;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;

@Service
public class PublicOverviewService {

    private final Clock clock;

    private final RoomService roomService;
    private final SlotService slotService;
    private final TimedSnapshot<PublicOverviewResponse> snapshot;

    public PublicOverviewService(RoomService roomService,
                                 SlotService slotService,
                                 MeterRegistry meterRegistry,
                                 Clock clock,
                                 @Value("${seatflow.overview.snapshot-seconds:35}") long snapshotSeconds) {
        this.roomService = roomService;
        this.slotService = slotService;
        this.clock = clock;
        this.snapshot = new TimedSnapshot<>(snapshotSeconds, clock);
        // FunctionCounter, not Gauge: these are monotonic counts and the snapshot script reads them
        // with increase(). A Gauge that resets to zero on restart is not a counter series: Prometheus
        // applies counter-reset correction and extrapolation to it anyway, so the window's "increase"
        // matches neither the raw delta nor the true number of builds (measured on the old gauge: raw
        // 3 since restart, increase(...[10m]) 4.08), and Prometheus warns "metric might not be a
        // counter". A real counter series resets are handled correctly instead.
        // (SlotRemainCache's hits/misses were already counters.)
        FunctionCounter.builder("seatflow.overview.snapshot.loads", snapshot, TimedSnapshot::loads)
                .description("Public board snapshots actually built from MySQL")
                .register(meterRegistry);
        FunctionCounter.builder("seatflow.overview.snapshot.hits", snapshot, TimedSnapshot::hits)
                .description("Public board requests answered from the shared snapshot")
                .register(meterRegistry);
        // Not loads/hits derived - the actual setting in force. scripts/check-board-sql.sh spaces its
        // sweeps past this number, because the file it could read instead only says what the image
        // ships: Compose passes OVERVIEW_SNAPSHOT_SECONDS through, so a deployment can run with a
        // different window than the one under review.
        Gauge.builder("seatflow.overview.snapshot.window.seconds", snapshot, TimedSnapshot::windowSeconds)
                .description("Shared board snapshot window currently in force, in seconds (0 = folding off)")
                .register(meterRegistry);
    }

    public PublicOverviewResponse today() {
        return snapshot.get(this::build);
    }

    private PublicOverviewResponse build() {
        LocalDate today = LocalDate.now(clock);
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
        return new PublicOverviewResponse(LocalDateTime.now(clock), today,
                bookableSlots, totalSlots, bookableSeats, rooms);
    }
}
