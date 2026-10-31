package com.seatflow.room.controller;

import com.seatflow.common.api.Result;
import com.seatflow.room.dto.RoomSlotsResponse;
import com.seatflow.room.dto.SlotBatchCreateRequest;
import com.seatflow.room.dto.SlotBatchCreateResponse;
import com.seatflow.room.service.SlotService;
import jakarta.validation.Valid;
import lombok.RequiredArgsConstructor;
import org.springframework.format.annotation.DateTimeFormat;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

import java.time.LocalDate;

@RestController
@RequestMapping("/api/admin/slots")
@RequiredArgsConstructor
public class AdminSlotController {

    private final SlotService slotService;

    @PostMapping("/batch")
    public Result<SlotBatchCreateResponse> batchCreate(@Valid @RequestBody SlotBatchCreateRequest request) {
        return Result.success(slotService.batchCreate(request));
    }

    @GetMapping
    public Result<RoomSlotsResponse> list(
            @RequestParam Long roomId,
            @RequestParam @DateTimeFormat(iso = DateTimeFormat.ISO.DATE) LocalDate date) {
        return Result.success(slotService.query(roomId, date, true));
    }
}
