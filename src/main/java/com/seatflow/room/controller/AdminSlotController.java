package com.seatflow.room.controller;

import com.seatflow.admin.service.OperationLogService;
import com.seatflow.common.api.Result;
import com.seatflow.room.dto.RoomSlotsResponse;
import com.seatflow.room.dto.SlotBatchCreateRequest;
import com.seatflow.room.dto.SlotBatchCreateResponse;
import com.seatflow.room.dto.SlotCapacityUpdateRequest;
import com.seatflow.room.dto.SlotResponse;
import com.seatflow.room.service.SlotService;
import jakarta.validation.Valid;
import lombok.RequiredArgsConstructor;
import org.springframework.format.annotation.DateTimeFormat;
import org.springframework.validation.annotation.Validated;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.PutMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

import java.time.LocalDate;

import static com.seatflow.admin.service.OperationLogCatalog.ACTION_SLOT_BATCH_CREATE;
import static com.seatflow.admin.service.OperationLogCatalog.ACTION_SLOT_CAPACITY_UPDATE;
import static com.seatflow.admin.service.OperationLogCatalog.TARGET_ROOM;
import static com.seatflow.admin.service.OperationLogCatalog.TARGET_SLOT;

@Validated
@RestController
@RequestMapping("/api/admin/slots")
@RequiredArgsConstructor
public class AdminSlotController {

    private final SlotService slotService;
    private final OperationLogService operationLogService;

    @PostMapping("/batch")
    public Result<SlotBatchCreateResponse> batchCreate(@Valid @RequestBody SlotBatchCreateRequest request) {
        return Result.success(operationLogService.execute(
                ACTION_SLOT_BATCH_CREATE,
                TARGET_ROOM,
                String.valueOf(request.roomId()),
                "批量生成时段",
                () -> slotService.batchCreate(request)));
    }

    @PutMapping("/{id}")
    public Result<SlotResponse> updateCapacity(@PathVariable Long id,
                                               @Valid @RequestBody SlotCapacityUpdateRequest request) {
        return Result.success(operationLogService.execute(
                ACTION_SLOT_CAPACITY_UPDATE,
                TARGET_SLOT,
                String.valueOf(id),
                "调整时段容量至 " + request.capacity(),
                () -> slotService.updateCapacity(id, request.capacity())));
    }

    @GetMapping
    public Result<RoomSlotsResponse> list(
            @RequestParam Long roomId,
            @RequestParam @DateTimeFormat(iso = DateTimeFormat.ISO.DATE) LocalDate date) {
        return Result.success(slotService.query(roomId, date, true));
    }
}
