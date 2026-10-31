package com.seatflow.room.controller;

import com.seatflow.admin.service.OperationLogService;
import com.seatflow.common.api.Result;
import com.seatflow.room.dto.RoomCreateRequest;
import com.seatflow.room.dto.RoomResponse;
import com.seatflow.room.dto.RoomUpdateRequest;
import com.seatflow.room.service.RoomService;
import jakarta.validation.Valid;
import lombok.RequiredArgsConstructor;
import org.springframework.web.bind.annotation.DeleteMapping;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.PutMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

import java.util.List;

import static com.seatflow.admin.service.OperationLogCatalog.ACTION_ROOM_CREATE;
import static com.seatflow.admin.service.OperationLogCatalog.ACTION_ROOM_DISABLE;
import static com.seatflow.admin.service.OperationLogCatalog.ACTION_ROOM_UPDATE;
import static com.seatflow.admin.service.OperationLogCatalog.TARGET_ROOM;

@RestController
@RequestMapping("/api/admin/rooms")
@RequiredArgsConstructor
public class AdminRoomController {

    private final RoomService roomService;
    private final OperationLogService operationLogService;

    @GetMapping
    public Result<List<RoomResponse>> list(@RequestParam(required = false) String location) {
        return Result.success(roomService.list(true, location));
    }

    @PostMapping
    public Result<RoomResponse> create(@Valid @RequestBody RoomCreateRequest request) {
        return Result.success(operationLogService.executeCreated(
                ACTION_ROOM_CREATE,
                TARGET_ROOM,
                room -> String.valueOf(room.id()),
                "新增自习室",
                () -> roomService.create(request)));
    }

    @PutMapping("/{id}")
    public Result<RoomResponse> update(@PathVariable Long id, @Valid @RequestBody RoomUpdateRequest request) {
        return Result.success(operationLogService.execute(
                ACTION_ROOM_UPDATE,
                TARGET_ROOM,
                String.valueOf(id),
                "修改自习室信息",
                () -> roomService.update(id, request)));
    }

    @DeleteMapping("/{id}")
    public Result<Void> disable(@PathVariable Long id) {
        operationLogService.execute(
                ACTION_ROOM_DISABLE,
                TARGET_ROOM,
                String.valueOf(id),
                "停用自习室",
                () -> {
                    roomService.disable(id);
                    return null;
                });
        return Result.success();
    }
}
