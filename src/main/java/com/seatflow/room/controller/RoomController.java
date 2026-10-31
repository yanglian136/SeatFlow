package com.seatflow.room.controller;

import com.seatflow.common.api.Result;
import com.seatflow.room.dto.RoomResponse;
import com.seatflow.room.dto.RoomSlotsResponse;
import com.seatflow.room.service.RoomService;
import com.seatflow.room.service.SlotService;
import lombok.RequiredArgsConstructor;
import org.springframework.format.annotation.DateTimeFormat;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

import java.time.LocalDate;
import java.util.List;

@RestController
@RequestMapping("/api/rooms")
@RequiredArgsConstructor
public class RoomController {

    private final RoomService roomService;
    private final SlotService slotService;

    @GetMapping
    public Result<List<RoomResponse>> list(@RequestParam(required = false) String location) {
        return Result.success(roomService.list(false, location));
    }

    @GetMapping("/{id}")
    public Result<RoomResponse> detail(@PathVariable Long id) {
        return Result.success(roomService.get(id, false));
    }

    @GetMapping("/{id}/slots")
    public Result<RoomSlotsResponse> slots(
            @PathVariable Long id,
            @RequestParam @DateTimeFormat(iso = DateTimeFormat.ISO.DATE) LocalDate date) {
        return Result.success(slotService.query(id, date, false));
    }
}
